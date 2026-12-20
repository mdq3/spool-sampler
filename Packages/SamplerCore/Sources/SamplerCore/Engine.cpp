#include "Engine.hpp"

#include "Params.hpp"

#include <algorithm>
#include <chrono>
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
    if (sampleRate <= 0) return;
    // Keep the loops: copy each finished tape out, then resample it into the new buffers (the calipers are fractions
    // of the tape and the take's grid is in beats, so both still hold). A track playing before plays on from its loop
    // start; one mid-recording has no loop yet and is lost.
    struct Kept {
        std::vector<float> l, r;
        SCTake take{};
        bool playing = false;
    };
    std::array<Kept, SC_NUM_TRACKS> kept;
    for (int t = 0; t < SC_NUM_TRACKS; ++t) {
        const Track &tr = tracks_[t];
        const size_t len = tr.lengthOut.load(std::memory_order_acquire);
        if (len == 0 || tr.status() == SC_TRACK_RECORDING) continue;
        kept[t].l.assign(tr.dataL(), tr.dataL() + len);
        kept[t].r.assign(tr.dataR(), tr.dataR() + len);
        kept[t].take = tr.take();
        kept[t].playing = tr.status() == SC_TRACK_PLAYING || tr.status() == SC_TRACK_OVERDUBBING;
    }
    const double ratio = sampleRate / sr_;
    sr_ = sampleRate;
    prepare(false);
    const size_t cap = (size_t)(maxSeconds_ * sr_);
    for (int t = 0; t < SC_NUM_TRACKS; ++t) {
        Kept &k = kept[t];
        if (k.l.empty()) continue;
        const size_t n = std::min(cap, (size_t)std::llround((double)k.l.size() * ratio));
        std::vector<float> l(cap, 0.0f), r(cap, 0.0f);
        for (size_t i = 0; i < n; ++i) {
            const double p = (double)i / ratio;
            l[i] = readHermite(k.l.data(), k.l.size(), p);
            r[i] = readHermite(k.r.data(), k.r.size(), p);
        }
        tracks_[t].swapIn(l, r, n, k.take);
        if (k.playing) tracks_[t].handleCommand(SC_CMD_PLAY);
    }
}

void Engine::prepare(bool resetParams) {
    nextSampleTime_ = -1;
    const float sr = (float)sr_;
    const size_t cap = (size_t)(maxSeconds_ * sr_);
    for (int t = 0; t < SC_NUM_TRACKS; ++t) {
        tracks_[t].prepare(sr, cap, 0x1234u + 977u * (uint32_t)t, resetParams);
        tracks_[t].setStretchBudget(&stretchBudget_);
        tracks_[t].setKeyLevels(keyLevels_, t);
    }
    stageL_.assign(cap, 0.0f);
    stageR_.assign(cap, 0.0f);
    stageLen_ = 0;
    pasteBusy_.store(false, std::memory_order_release);
    delay_.prepare(sr);
    reverb_.prepare(sr);
    masterGain_.set(0);
    clock_.prepare(sr);
    clickCancel_.prepare(sr, clock_);
    for (int t = 0; t < SC_NUM_TRACKS; ++t) {
        armLeft_[t] = 0;
        countInOut_[t].store(0, std::memory_order_relaxed);
        cued_[t] = -1;
        cuedOut_[t].store(false, std::memory_order_relaxed);
    }
    now_ = 0;
    std::memset(resL_, 0, sizeof(resL_));
    std::memset(resR_, 0, sizeof(resR_));
    std::memset(ownL_, 0, sizeof(ownL_));
    std::memset(ownR_, 0, sizeof(ownR_));
    resWrite_ = 0;
}

bool Engine::pasteSample(int track, const float *l, const float *r, size_t frames, const SCTake *take) {
    if (track < 0 || track >= SC_NUM_TRACKS || !l) return false;
    if (pasteBusy_.load(std::memory_order_acquire)) return false;
    const size_t n = std::min(frames, stageL_.size());
    std::memcpy(stageL_.data(), l, sizeof(float) * n);
    std::memcpy(stageR_.data(), r ? r : l, sizeof(float) * n);
    stageLen_ = n;
    stageTake_ = take ? *take : SCTake{};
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
    const auto t0 = std::chrono::steady_clock::now();
    renderFrames(outL, outR, frames);
    const double spent = std::chrono::duration<double>(std::chrono::steady_clock::now() - t0).count();
    const double lasts = frames / sr_;
    const float load = (float)(spent / lasts);
    // Smoothed over about 300 ms; the peak holds the worst buffer until the UI reads it.
    loadAvg_ += (float)(1.0 - std::exp(-lasts / 0.3)) * (load - loadAvg_);
    loadOut_.store(loadAvg_, std::memory_order_relaxed);
    float peak = loadPeak_.load(std::memory_order_relaxed);
    while (load > peak && !loadPeak_.compare_exchange_weak(peak, load, std::memory_order_relaxed)) {}
}

void Engine::noteRenderTime(double sampleTime, int frames) {
    // A buffer that starts later than the last one ended means the system skipped audio. A jump back, or of more
    // than a second, is the audio restarting (a new graph, an interruption), not a dropout.
    const double gap = sampleTime - nextSampleTime_;
    if (nextSampleTime_ >= 0 && gap >= 1 && gap <= sr_) dropouts_.fetch_add(1, std::memory_order_relaxed);
    nextSampleTime_ = sampleTime + frames;
}

SCCpuLoad Engine::cpuLoad() {
    return SCCpuLoad{loadOut_.load(std::memory_order_relaxed), loadPeak_.exchange(0, std::memory_order_relaxed),
                     dropouts_.load(std::memory_order_relaxed)};
}

void Engine::renderFrames(float *outL, float *outR, int frames) {
    // The input's round trip, for tracks recording from it (see sc_set_io_latency); the echo canceller adds a block.
    // Set before the commands, which may start a recording.
    {
        const bool cancelling = muteOnMicDub_.load(std::memory_order_relaxed) && global(SC_G_REC_ECHO_CANCEL) > 0.5f;
        const int liveLatency = ioLatency_.load(std::memory_order_relaxed) + (cancelling ? EchoCanceller::kB : 0);
        for (auto &tr : tracks_)
            tr.setInputLatency((int)tr.params[SC_P_REC_SOURCE].load(std::memory_order_relaxed) == SC_REC_INPUT ? liveLatency : 0);
    }
    Command c;
    while (commands_.pop(c)) {
        if (c.track < 0 || c.track >= SC_NUM_TRACKS) continue;
        if (c.cmd == kCmdPaste) {
            tracks_[c.track].swapIn(stageL_, stageR_, stageLen_, stageTake_);
            pasteBusy_.store(false, std::memory_order_release);
        } else {
            trackCommand(c.track, c.cmd);
        }
    }

    stretchBudget_ = kStretchRestarts;
    float inL[kBlock], inR[kBlock], scratchR[kBlock];
    int done = 0;
    while (done < frames) {
        const int n = std::min(kBlock, frames - done);
        input_.read(inL, inR, n);
        // On the speaker, take the playback out of the mic (the cancellers learn from what was sent out before): first
        // the click, whose every sample is known, then the loops (the echo canceller). The click canceller learns from
        // what is left after both.
        const bool cancel = muteOnMicDub_.load(std::memory_order_relaxed) && global(SC_G_REC_ECHO_CANCEL) > 0.5f;
        clickCancel_.subtract(inL, inR, n, now_, cancel);
        aec_.process(inL, inR, n, cancel, clickCancel_.echoing(now_, n));
        clickCancel_.observe(inL, inR, n, now_);
        float *dstR = outR ? outR + done : scratchR;
        processBlock(inL, inR, outL + done, dstR, n);
        // While cancelling, play mono: the phone's two speakers sit in different places, so the difference between
        // left and right (stereo reverb, delay, panning) reaches the mic by two paths that one filter can't model.
        if (cancel)
            for (int i = 0; i < n; ++i) outL[done + i] = dstR[i] = 0.5f * (outL[done + i] + dstR[i]);
        // The echo canceller's reference leaves the click out: it is out of the mic already.
        float refL[kBlock], refR[kBlock];
        for (int i = 0; i < n; ++i) {
            refL[i] = outL[done + i] - clickOut_[i];
            refR[i] = dstR[i] - clickOut_[i];
        }
        aec_.pushReference(refL, refR, n);
        now_ += n;
        if (!outR)
            for (int i = 0; i < n; ++i) outL[done + i] = 0.5f * (outL[done + i] + scratchR[i]);
        done += n;
    }
}

float Engine::delayTimeMs() const {
    if (global(SC_G_DELAY_SYNC) < 0.5f) return global(SC_G_DELAY_TIME);
    // A note value at the tempo; halved (still on the beat) until the delay holds it.
    float ms = noteQuarters(SC_G_DELAY_NOTE, global(SC_G_DELAY_NOTE)) * 60000.0f / std::max(1.0f, global(SC_G_TEMPO));
    while (ms > PingPongDelay::kMaxTimeMs) ms *= 0.5f;
    return ms;
}

int64_t Engine::barFrames() const {
    return Clock::beatFrames(sr_, global(SC_G_TEMPO), meterEighths(global(SC_G_METER))) *
           meterBeats(global(SC_G_METER));
}

void Engine::stopRecording(int t, int cmd) {
    Track &tr = tracks_[t];
    if ((int)trackParam(t, SC_P_REC_BARS) == 0) { // Free: as long as it was recorded
        tr.handleCommand((SCCommand)cmd);
        return;
    }
    // Whole bars, the nearest (at least one, and what the tape holds): trimmed back to that bar line, or recorded on
    // to it. It began on a downbeat, so either way it loops in step with the clock. Bars as long as when it began (the
    // take's grid), even if the tempo or meter moved since.
    const int64_t bar = tr.takeBarFrames() > 0 ? tr.takeBarFrames() : barFrames();
    const int64_t taken = (int64_t)tr.recorded();
    const int64_t fits = std::max<int64_t>(1, (int64_t)tr.capacity() / bar);
    const int64_t bars = std::clamp<int64_t>((taken + bar / 2) / bar, 1, fits);
    const size_t length = (size_t)(bars * bar);
    if ((int64_t)length <= taken) tr.finishTake(length, cmd == SC_CMD_STOP);
    else tr.recordUntil(length, cmd == SC_CMD_STOP);
}

void Engine::trackCommand(int t, int cmd) {
    int &arm = armLeft_[t];
    // Launch quantize: PLAY on a stopped loop and RETRIGGER wait for the next beat or bar, while the clock runs (with
    // it stopped there is nothing to be in step with: they go now, and the clock starts with them).
    int &cue = cued_[t];
    if (cue >= 0) { // anything said to a cued track calls the launch off (PLAY again: just that)
        cue = -1;
        cuedOut_[t].store(false, std::memory_order_relaxed);
        if (cmd == SC_CMD_PLAY || cmd == SC_CMD_RETRIGGER) return;
    }
    if ((int)trackParam(t, SC_P_LAUNCH) != SC_LAUNCH_OFF && clock_.running() && tracks_[t].status() != SC_TRACK_EMPTY &&
        ((cmd == SC_CMD_PLAY && tracks_[t].status() == SC_TRACK_STOPPED) ||
         (cmd == SC_CMD_RETRIGGER &&
          (tracks_[t].status() == SC_TRACK_PLAYING || tracks_[t].status() == SC_TRACK_OVERDUBBING)))) {
        cue = cmd;
        cuedOut_[t].store(true, std::memory_order_relaxed);
        return;
    }
    if (tracks_[t].status() == SC_TRACK_RECORDING &&
        (cmd == SC_CMD_RECORD || cmd == SC_CMD_PLAY || cmd == SC_CMD_STOP)) {
        stopRecording(t, cmd);
        return;
    }
    // RECORD to start writing (a new recording, or an overdub of a playing or stopped loop) is counted in.
    const int s = tracks_[t].status();
    if (cmd == SC_CMD_RECORD && arm == 0 &&
        (s == SC_TRACK_EMPTY || s == SC_TRACK_PLAYING || s == SC_TRACK_STOPPED)) {
        const int bars = (int)global(SC_G_CLICK) != SC_CLICK_OFF ? 1 : 0; // with the click on, a bar of count-in
        // In whole bars, a new recording starts on a downbeat: after the count-in, or else on the next one (with the
        // clock stopped, it starts on this block, on its first frame).
        if (bars == 0 && s == SC_TRACK_EMPTY && (int)trackParam(t, SC_P_REC_BARS) > 0) {
            arm = 1;
            return;
        }
        if (bars > 0) {
            // The next downbeat starts the count-in (with the clock stopped, it starts on this block): whole bars of
            // it then, after the rest of the current bar.
            arm = bars + 1;
            return;
        }
    }
    if (arm > 0) { // anything else said to an armed track disarms it (RECORD again: cancel)
        arm = 0;
        countInOut_[t].store(0, std::memory_order_relaxed);
        if (cmd == SC_CMD_RECORD) return;
    }
    tracks_[t].handleCommand((SCCommand)cmd);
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

    // The clock runs while any track's tape moves or records (or always, with the click always on), so it starts with
    // the first recording or play, on that block's first frame.
    bool anyRunning = false, anyWriting = false, anyArmed = false;
    for (int a : armLeft_) anyArmed |= a > 0;
    for (int c : cued_) anyArmed |= c >= 0; // a cued launch keeps the clock going too (its beat is the clock's)
    for (const auto &t : tracks_) {
        const int s = t.status();
        anyRunning |= s == SC_TRACK_PLAYING || s == SC_TRACK_RECORDING || s == SC_TRACK_OVERDUBBING;
        anyWriting |= s == SC_TRACK_RECORDING || s == SC_TRACK_OVERDUBBING;
    }
    // Duck (fast) while any track records or overdubs from the mic, so the speaker is recorded along with it only at
    // the duck level (and an overdub feeds the loop back into the mic that much quieter). Come back up more slowly:
    // an overdub fades out over 10 ms. The click is ducked too, each click at the duck's level as it starts.
    bool micDub = false;
    // A track armed to record from the mic ducks already: its count-in is heard as the take will be.
    if (muteOnMicDub_.load(std::memory_order_relaxed) && global(SC_G_REC_DUCK_ON) > 0.5f)
        for (int k = 0; k < SC_NUM_TRACKS; ++k) {
            const auto &t = tracks_[k];
            const int s = t.status();
            micDub |= (s == SC_TRACK_RECORDING || s == SC_TRACK_OVERDUBBING || armLeft_[k] > 0) &&
                      (int)t.params[SC_P_REC_SOURCE].load(std::memory_order_relaxed) == SC_REC_INPUT;
        }
    outputMuted_.store(micDub, std::memory_order_relaxed);
    const float muteTarget = micDub ? std::pow(10.0f, global(SC_G_REC_DUCK) / 20.0f) : 1.0f;

    const int clickMode = (int)global(SC_G_CLICK);
    // A new click pitch (once the click ringing is done): the click canceller learns it over again.
    if (clock_.setPitch((int)std::lround(global(SC_G_CLICK_PITCH))))
        clickCancel_.retune(clock_);
    float click[kBlock] = {};
    const int beatsPerBar = meterBeats(global(SC_G_METER));
    clock_.process(click, n, anyRunning || anyArmed || clickMode == SC_CLICK_ON,
                   clickMode == SC_CLICK_ON || (clickMode == SC_CLICK_REC && (anyWriting || anyArmed)), global(SC_G_TEMPO), beatsPerBar,
                   meterEighths(global(SC_G_METER)), global(SC_G_CLICK_LEVEL), muteTarget);
    // Cued launches: on the beat or bar, each track's own (SC_P_LAUNCH).
    {
        const double beat = (double)Clock::beatFrames(sr_, global(SC_G_TEMPO), meterEighths(global(SC_G_METER)));
        for (int k = 0; k < SC_NUM_TRACKS; ++k) {
            if (cued_[k] < 0) continue;
            const int launch = (int)trackParam(k, SC_P_LAUNCH);
            const int boundary = launch == SC_LAUNCH_BAR ? clock_.downbeat() : clock_.beatStart();
            if (boundary < 0) continue;
            tracks_[k].launch(cued_[k], boundary, launch == SC_LAUNCH_BAR ? beat * beatsPerBar : beat);
            cued_[k] = -1;
            cuedOut_[k].store(false, std::memory_order_relaxed);
        }
    }
    // Armed tracks: count the downbeats; the last starts the recording on its frame.
    const int downbeat = clock_.downbeat();
    for (int k = 0; k < SC_NUM_TRACKS; ++k) {
        int &arm = armLeft_[k];
        if (arm == 0) continue;
        if (downbeat >= 0 && --arm == 0) {
            // A new recording starts on the downbeat's frame; an overdub on this block (under a millisecond early).
            if (tracks_[k].status() == SC_TRACK_EMPTY) {
                // A fixed length stops by itself, on the downbeat that many bars on.
                const int fixed = recBarsCount((int)trackParam(k, SC_P_REC_BARS));
                const int64_t bar = barFrames();
                const int64_t fits = std::max<int64_t>(1, (int64_t)tracks_[k].capacity() / bar);
                const float meter = global(SC_G_METER);
                // In whole bars (else it is Free, recorded after a count-in): the take is on the grid.
                const bool grid = (int)trackParam(k, SC_P_REC_BARS) > 0;
                tracks_[k].startRecording(downbeat, fixed > 0 ? (size_t)(std::min<int64_t>(fixed, fits) * bar) : 0,
                                          grid ? global(SC_G_TEMPO) : 0.0f, (int)meter,
                                          grid ? bar / meterBeats(meter) : 0);
            }
            else tracks_[k].handleCommand(SC_CMD_RECORD);
            countInOut_[k].store(0, std::memory_order_relaxed);
            continue;
        }
        const int beatsLeft = clock_.running() ? (arm - 1) * beatsPerBar + (beatsPerBar - clock_.beat())
                                               : (arm - 1) * beatsPerBar;
        countInOut_[k].store(beatsLeft, std::memory_order_relaxed);
    }
    for (int k = 0; k < clock_.onsetCount(); ++k) {
        const auto &o = clock_.onset(k);
        clickCancel_.addClick(now_ + o.offset, o.accent, o.amp);
    }
    std::memcpy(clickOut_, click, sizeof(float) * (size_t)n);

    for (auto &t : tracks_)
        t.setClock(clock_.running(), clock_.blockQuarters(), clock_.quartersPerFrame(), global(SC_G_TEMPO));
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
        keyLevels_[t] = tracks_[t].blockPeak();
        const int st = tracks_[t].status();
        const bool sounding = (st == SC_TRACK_PLAYING || st == SC_TRACK_OVERDUBBING) && tracks_[t].audible;
        if (sounding && !sounding_[t]) clickCancel_.playbackStarted(now_);
        sounding_[t] = sounding;
        for (int i = 0; i < n; ++i) {
            const uint32_t k = (resWrite_ + (uint32_t)i) & kResMask;
            ownL_[t][k] = dryL[i] - beforeL[i];
            ownR_[t][k] = dryR[i] - beforeR[i];
        }
    }

    float dOutL[kBlock], dOutR[kBlock];
    delay_.process(dlyL, dlyR, dOutL, dOutR, n, delayTimeMs(), global(SC_G_DELAY_FEEDBACK),
                   global(SC_G_DELAY_TONE), global(SC_G_DELAY_REVERSE) > 0.5f, global(SC_G_DELAY_WIDTH));

    float rOutL[kBlock], rOutR[kBlock];
    Reverb::ShimmerSettings shimmer;
    shimmer.amount = global(SC_G_SHIMMER);
    shimmer.tone = global(SC_G_SHIMMER_TONE);
    shimmer.detune = global(SC_G_SHIMMER_DETUNE);
    shimmer.interval = (int)std::lround(global(SC_G_SHIMMER_INTERVAL));
    reverb_.process(revL, revR, rOutL, rOutR, n, global(SC_G_REVERB_DECAY), global(SC_G_REVERB_DAMP), shimmer,
                    global(SC_G_REVERB_SIZE));

    const float dl = global(SC_G_DELAY_LEVEL), rl = global(SC_G_REVERB_LEVEL);
    const float mon = global(SC_G_MONITOR);
    const float monitor = mon * mon;
    const float master = global(SC_G_MASTER);
    masterGain_.target(master * master, n);

    const float muteStep = 1.0f / ((micDub ? 0.005f : 0.03f) * (float)sr_);

    const uint32_t revW = reverbScopeWrite_.load(std::memory_order_relaxed);
    for (int i = 0; i < n; ++i)
        reverbScope_[(revW + (uint32_t)i) % SC_SCOPE_SAMPLES].store(0.5f * (rOutL[i] + rOutR[i]) * rl,
                                                                    std::memory_order_relaxed);
    reverbScopeWrite_.store(revW + (uint32_t)n, std::memory_order_release);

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
        // The click goes on after the resample tap, the master volume and the duck (it is ducked by the clock).
        l = softLimit(l * g + click[i]);
        r = softLimit(r * g + click[i]);
        outL[i] = l;
        outR[i] = r;
        blockPeak = std::max(blockPeak, std::max(std::fabs(l), std::fabs(r)));
    }
    resWrite_ = (resWrite_ + (uint32_t)n) & kResMask;
    peakHold_ = std::max(blockPeak, peakHold_ * std::exp(-(float)n / (0.3f * (float)sr_)));
    masterPeak_.store(peakHold_, std::memory_order_relaxed);
}

int32_t Engine::reverbScope(float *out, int32_t count) const {
    const int32_t n = std::min<int32_t>(count, SC_SCOPE_SAMPLES);
    const uint32_t w = reverbScopeWrite_.load(std::memory_order_acquire);
    for (int32_t i = 0; i < n; ++i)
        out[i] = reverbScope_[(w - (uint32_t)n + (uint32_t)i) % SC_SCOPE_SAMPLES].load(std::memory_order_relaxed);
    return n;
}

} // namespace sc
