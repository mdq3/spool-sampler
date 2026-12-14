#include "Engine.hpp"

#include "Params.hpp"

#include <algorithm>
#include <cmath>
#include <cstring>

namespace sc {

// ---------------------------------------------------------------- input ring

void InputRing::write(const float *l, const float *r, int n) {
    if (!l || n <= 0) return;
    const uint64_t w = write_.load(std::memory_order_relaxed);
    const uint64_t rd = read_.load(std::memory_order_acquire);
    const uint64_t space = kSize - (w - rd);
    const uint64_t count = std::min<uint64_t>(space, (uint64_t)n);
    for (uint64_t i = 0; i < count; ++i) {
        l_[(w + i) & kMask] = l[i];
        r_[(w + i) & kMask] = r ? r[i] : l[i];
    }
    write_.store(w + count, std::memory_order_release);
}

void InputRing::read(float *l, float *r, int n) {
    uint64_t rd = read_.load(std::memory_order_relaxed);
    const uint64_t w = write_.load(std::memory_order_acquire);
    uint64_t avail = w - rd;
    if (avail > (uint64_t)n + 2048) { // drifted behind: drop stale input to keep latency low
        rd = w - (uint64_t)n;
        avail = (uint64_t)n;
    }
    const int take = (int)std::min<uint64_t>(avail, (uint64_t)n);
    for (int i = 0; i < take; ++i) {
        l[i] = l_[(rd + i) & kMask];
        r[i] = r_[(rd + i) & kMask];
    }
    for (int i = take; i < n; ++i) l[i] = r[i] = 0.0f;
    read_.store(rd + take, std::memory_order_release);
}

// ---------------------------------------------------------------- engine

Engine::Engine(double sampleRate, double maxSeconds) : sr_(sampleRate), maxSeconds_(maxSeconds) {
    (void)hannTable(); // build static tables off the audio thread
    (void)paramDef(0);
    for (int i = 0; i < kGlobalCount; ++i) globals_[i].store(paramDef(SC_TRACK_PARAM_COUNT + i).defaultValue);
    prepare(true);
}

void Engine::setSampleRate(double sampleRate) {
    sr_ = sampleRate;
    prepare(false);
}

void Engine::prepare(bool resetParams) {
    const float sr = (float)sr_;
    const size_t cap = (size_t)(maxSeconds_ * sr_);
    for (int t = 0; t < SC_NUM_TRACKS; ++t) tracks_[t].prepare(sr, cap, 0x1234u + 977u * (uint32_t)t, resetParams);
    stageL_.assign(cap, 0.0f);
    stageR_.assign(cap, 0.0f);
    stageLen_ = 0;
    pasteBusy_.store(false, std::memory_order_release);
    delay_.prepare(sr);
    reverb_.prepare(sr);
    masterGain_.set(0);
    std::memset(resL_, 0, sizeof(resL_));
    std::memset(resR_, 0, sizeof(resR_));
    std::memset(ownL_, 0, sizeof(ownL_));
    std::memset(ownR_, 0, sizeof(ownR_));
    resWrite_ = 0;
}

bool Engine::pasteSample(int track, const float *l, const float *r, size_t frames) {
    if (track < 0 || track >= SC_NUM_TRACKS || !l) return false;
    if (pasteBusy_.load(std::memory_order_acquire)) return false;
    const size_t n = std::min(frames, stageL_.size());
    std::memcpy(stageL_.data(), l, sizeof(float) * n);
    std::memcpy(stageR_.data(), r ? r : l, sizeof(float) * n);
    stageLen_ = n;
    pasteBusy_.store(true, std::memory_order_release);
    if (!commands_.push(Command{track, kCmdPaste})) {
        pasteBusy_.store(false, std::memory_order_release);
        return false;
    }
    return true;
}

float Engine::setParam(int track, int id, float value) {
    if (!isValidParam(id)) return 0;
    const float v = clampParam(id, value);
    if (id >= SC_TRACK_PARAM_COUNT) {
        globals_[id - SC_TRACK_PARAM_COUNT].store(v, std::memory_order_relaxed);
    } else if (track >= 0 && track < SC_NUM_TRACKS) {
        tracks_[track].params[id].store(v, std::memory_order_relaxed);
    }
    return v;
}

float Engine::getParam(int track, int id) const {
    if (!isValidParam(id)) return 0;
    if (id >= SC_TRACK_PARAM_COUNT) return global(id);
    if (track < 0 || track >= SC_NUM_TRACKS) return 0;
    return tracks_[track].params[id].load(std::memory_order_relaxed);
}

void Engine::render(float *outL, float *outR, int frames) {
    if (!outL || frames <= 0) return;
    Command c;
    while (commands_.pop(c)) {
        if (c.track < 0 || c.track >= SC_NUM_TRACKS) continue;
        if (c.cmd == kCmdPaste) {
            tracks_[c.track].swapIn(stageL_, stageR_, stageLen_);
            pasteBusy_.store(false, std::memory_order_release);
        } else {
            tracks_[c.track].handleCommand((SCCommand)c.cmd);
        }
    }

    float inL[kBlock], inR[kBlock], scratchR[kBlock];
    int done = 0;
    while (done < frames) {
        const int n = std::min(kBlock, frames - done);
        input_.read(inL, inR, n);
        // On the speaker, take the playback out of the mic (the canceller learns from what was sent out before).
        const bool cancel = muteOnMicDub_.load(std::memory_order_relaxed) && global(SC_G_REC_ECHO_CANCEL) > 0.5f;
        aec_.process(inL, inR, n, cancel);
        float *dstR = outR ? outR + done : scratchR;
        processBlock(inL, inR, outL + done, dstR, n);
        // While cancelling, play mono: the phone's two speakers sit in different places, so the difference between
        // left and right (stereo reverb, delay, panning) reaches the mic by two paths that one filter can't model.
        if (cancel)
            for (int i = 0; i < n; ++i) outL[done + i] = dstR[i] = 0.5f * (outL[done + i] + dstR[i]);
        aec_.pushReference(outL + done, dstR, n);
        if (!outR)
            for (int i = 0; i < n; ++i) outL[done + i] = 0.5f * (outL[done + i] + scratchR[i]);
        done += n;
    }
}

void Engine::processBlock(const float *inL, const float *inR, float *outL, float *outR, int n) {
    float dryL[kBlock] = {}, dryR[kBlock] = {};
    float dlyL[kBlock] = {}, dlyR[kBlock] = {};
    float revL[kBlock] = {}, revR[kBlock] = {};
    const BusSet bus{dryL, dryR, dlyL, dlyR, revL, revR};
    // Resampling taps the mix before the master volume, and makes up the default track level, so a
    // resampled loop played back at the default level is as loud as what it was recorded from.
    const float defLevel = paramDef(SC_P_LEVEL).defaultValue;
    const float resGain = 1.0f / (defLevel * defLevel);

    bool anySolo = false;
    for (const auto &t : tracks_) anySolo |= t.params[SC_P_SOLO].load(std::memory_order_relaxed) > 0.5f;
    for (auto &t : tracks_)
        t.audible = t.params[SC_P_MUTE].load(std::memory_order_relaxed) < 0.5f &&
                    (!anySolo || t.params[SC_P_SOLO].load(std::memory_order_relaxed) > 0.5f);

    for (int t = 0; t < SC_NUM_TRACKS; ++t) {
        // What this track resamples: the mix one block ago, without its own dry output.
        float rsL[kBlock], rsR[kBlock];
        for (int i = 0; i < n; ++i) {
            const uint32_t k = (resWrite_ - (uint32_t)kBlock + (uint32_t)i) & kResMask;
            rsL[i] = softLimit((resL_[k] - ownL_[t][k]) * resGain);
            rsR[i] = softLimit((resR_[k] - ownR_[t][k]) * resGain);
        }
        float beforeL[kBlock], beforeR[kBlock];
        std::memcpy(beforeL, dryL, sizeof(float) * (size_t)n);
        std::memcpy(beforeR, dryR, sizeof(float) * (size_t)n);
        tracks_[t].process(inL, inR, rsL, rsR, bus, n);
        for (int i = 0; i < n; ++i) {
            const uint32_t k = (resWrite_ + (uint32_t)i) & kResMask;
            ownL_[t][k] = dryL[i] - beforeL[i];
            ownR_[t][k] = dryR[i] - beforeR[i];
        }
    }

    float dOutL[kBlock], dOutR[kBlock];
    delay_.process(dlyL, dlyR, dOutL, dOutR, n, global(SC_G_DELAY_TIME), global(SC_G_DELAY_FEEDBACK),
                   global(SC_G_DELAY_TONE), global(SC_G_DELAY_REVERSE) > 0.5f, global(SC_G_DELAY_WIDTH));

    float rOutL[kBlock], rOutR[kBlock];
    reverb_.process(revL, revR, rOutL, rOutR, n, global(SC_G_REVERB_DECAY), global(SC_G_REVERB_DAMP),
                    global(SC_G_SHIMMER));

    const float dl = global(SC_G_DELAY_LEVEL), rl = global(SC_G_REVERB_LEVEL);
    const float mon = global(SC_G_MONITOR);
    const float monitor = mon * mon;
    const float master = global(SC_G_MASTER);
    masterGain_.target(master * master, n);

    // Duck (fast) while any track records or overdubs from the mic, so the speaker is recorded along with it only at
    // the duck level (and an overdub feeds the loop back into the mic that much quieter). Come back up more slowly:
    // an overdub fades out over 10 ms.
    bool micDub = false;
    if (muteOnMicDub_.load(std::memory_order_relaxed) && global(SC_G_REC_DUCK_ON) > 0.5f)
        for (const auto &t : tracks_) {
            const int s = t.statusOut.load(std::memory_order_relaxed);
            micDub |= (s == SC_TRACK_RECORDING || s == SC_TRACK_OVERDUBBING) &&
                      t.params[SC_P_REC_SOURCE].load(std::memory_order_relaxed) < 0.5f;
        }
    outputMuted_.store(micDub, std::memory_order_relaxed);
    const float muteTarget = micDub ? std::pow(10.0f, global(SC_G_REC_DUCK) / 20.0f) : 1.0f;
    const float muteStep = 1.0f / ((micDub ? 0.005f : 0.03f) * (float)sr_);

    float blockPeak = 0;
    for (int i = 0; i < n; ++i) {
        dubMute_ = muteTarget > dubMute_ ? std::min(muteTarget, dubMute_ + muteStep) : std::max(muteTarget, dubMute_ - muteStep);
        const float g = masterGain_.next() * dubMute_;
        float l = dryL[i] + dOutL[i] * dl + rOutL[i] * rl + inL[i] * monitor;
        float r = dryR[i] + dOutR[i] * dl + rOutR[i] * rl + inR[i] * monitor;
        if (!std::isfinite(l)) l = 0;
        if (!std::isfinite(r)) r = 0;
        const uint32_t k = (resWrite_ + (uint32_t)i) & kResMask;
        resL_[k] = l;
        resR_[k] = r;
        l = softLimit(l * g);
        r = softLimit(r * g);
        outL[i] = l;
        outR[i] = r;
        blockPeak = std::max(blockPeak, std::max(std::fabs(l), std::fabs(r)));
    }
    resWrite_ = (resWrite_ + (uint32_t)n) & kResMask;
    peakHold_ = std::max(blockPeak, peakHold_ * std::exp(-(float)n / (0.3f * (float)sr_)));
    masterPeak_.store(peakHold_, std::memory_order_relaxed);
}

} // namespace sc
