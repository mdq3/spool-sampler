#include "Track.hpp"

#include "Params.hpp"

#include <algorithm>
#include <climits>
#include <cmath>

namespace sc {

// Touches arrive as a staircase (one position per touch event, 60-120 Hz, unevenly spaced), and
// chasing those positions makes the head speed jump at every step, which sounds grainy. Instead
// the head is a tracking loop: each update carries the finger's velocity too, the reference keeps
// moving at that speed between updates (for a while, in case the finger stopped and events dried
// up), and the head's speed is that velocity plus a gentle correction toward the reference,
// smoothed by two poles. Position errors turn into small, slow speed changes instead of jumps.
static constexpr double kScrubSmooth = 0.012;   // s, per pole of the speed smoothing
static constexpr double kScrubCorrect = 0.06;   // s, time to pull the head onto the finger
static constexpr double kScrubVelBlend = 0.35;  // weight of each new velocity estimate
static constexpr double kScrubCoast = 0.025;    // s, full-speed extrapolation after an update
static constexpr double kScrubCoastFade = 0.01; // s, then the extrapolated speed fades out
static constexpr double kScrubMaxSpeed = 16.0; // samples per sample
static constexpr float kScrubSilence = 25.0f;  // gain = |speed| * this: only fades right at standstill
// KEEP PITCH (Loop mode): below this |SPEED| the tape plays as it is (the correction would pass 8x, see the limits).
static constexpr float kKeepPitchMinSpeed = 0.125f;
static constexpr float kKeepPitchMinTranspose = 1.0f / 8.0f, kKeepPitchMaxTranspose = 8.0f;
// Tape frames the ghost's path may move (a SPEED set at once) before the stretcher restarts on the new one instead of
// following it; kGhostSlew: how much faster or slower than the head the ghost may move while it follows.
static constexpr float kGhostMaxStep = 512.0f, kGhostSlew = 0.5f;
static constexpr double kScrubRelease = 0.06;  // s, easing back to tape speed on release
static constexpr double kMaxTrailSweep = 16.0; // samples per sample: faster caliper moves jump the head

// Loop mode tape character. Wow and flutter move the read point around the head (so the tape
// clock, and everything locked to it, stays steady); their pitch swing at full depth is given
// as a fraction of the playback speed, and their rate follows the tape speed like a capstan.
static constexpr float kWowHz = 0.6f;
static constexpr float kWowDepth = 0.07f;       // ±7% pitch (about ±1.2 semitones): a warped tape
static constexpr float kFlutterHz = 9.0f;
static constexpr float kFlutterDepth = 0.025f;  // ±2.5% (about ±40 cents)
static constexpr float kHissTopHz = 18000.0f;   // tape tone at HISS 0 ...
static constexpr float kHissOctaves = 3.2f;     // ... and how far it falls at HISS 1 (about 2 kHz)
static constexpr float kHissLevel = 0.02f;      // hiss level at HISS 1 (about -34 dB)
static constexpr float kHissDropouts = 2.5f;    // dropouts per second at HISS 1
// Head 2 (see readHead2).
static constexpr double kH2Pull = 0.02;        // samples per sample: max pitch drift while catching up
static constexpr float kH2Snap = 0.01f;        // s: gap past which head 2 re-seats by crossfade
static constexpr float kH2Hold = 0.05f;        // s: at most one re-seat per this
static constexpr float kH2Xfade = 0.02f;       // s: re-seat crossfade

// ---------------------------------------------------------------- LFO

float LFO::advance(int shape, float rate, bool synced, int frames, float sr, double loopPosition, bool hasLoop) {
    bool wrapped = false;
    if (synced && hasLoop) {
        const double ph = fract(loopPosition * (double)modRateCycles(rate));
        if (std::fabs(ph - phase) > 0.5) wrapped = true; // wrapped forward or backward
        phase = ph;
    } else {
        phase += (double)modRateHz(rate) * frames / sr;
        if (phase >= 1.0) {
            phase -= std::floor(phase);
            wrapped = true;
        }
    }
    if (wrapped) {
        held = rng.bipolar();
        from = to;
        to = rng.bipolar();
    }
    const float p = (float)phase;
    switch (shape) {
    case 0: return std::sin(kTwoPi * p);
    case 1: return 1.0f - 4.0f * std::fabs(p - 0.5f);
    case 2: return 2.0f * p - 1.0f;
    case 3: return 1.0f - 2.0f * p;
    case 4: return p < 0.5f ? 1.0f : -1.0f;
    case 5: return held;
    case 6: {
        const float t = 0.5f - 0.5f * std::cos(kPi * p);
        return from + (to - from) * t;
    }
    case 7: return 2.0f * std::exp(-6.0f * p) - 1.0f;
    default: return 0.0f;
    }
}

// ---------------------------------------------------------------- lifecycle

Eq::Settings Track::eqSettings(const float *p) {
    return Eq::Settings{p[SC_P_EQ_HP_FREQ],
                        p[SC_P_EQ_LP_FREQ],
                        p[SC_P_EQ_HP_Q],
                        p[SC_P_EQ_LP_Q],
                        p[SC_P_EQ_HP_SLOPE],
                        p[SC_P_EQ_LP_SLOPE],
                        {p[SC_P_EQ_B1_FREQ], p[SC_P_EQ_B2_FREQ], p[SC_P_EQ_B3_FREQ]},
                        {p[SC_P_EQ_B1_GAIN], p[SC_P_EQ_B2_GAIN], p[SC_P_EQ_B3_GAIN]},
                        {p[SC_P_EQ_B1_Q], p[SC_P_EQ_B2_Q], p[SC_P_EQ_B3_Q]},
                        p[SC_P_EQ_B1_SHAPE] > 0.5f,
                        p[SC_P_EQ_B3_SHAPE] > 0.5f};
}

void Track::prepare(float sampleRate, size_t capacityFrames, uint32_t seed, bool resetParams) {
    sr_ = sampleRate;
    cap_ = capacityFrames;
    bufL_.assign(cap_, 0.0f);
    bufR_.assign(cap_, 0.0f);
    preL_.assign(kMaxLatency, 0.0f);
    preR_.assign(kMaxLatency, 0.0f);
    pubL_.store(bufL_.data(), std::memory_order_release);
    pubR_.store(bufR_.data(), std::memory_order_release);
    rng_ = Rng(seed);
    seed_ = seed;
    resetLfos();
    xfadeLen_ = std::max(16, (int)(0.004f * sr_));
    holdLen_ = (int)(0.05f * sr_);
    scrubCoeff_ = 1.0 - std::exp(-1.0 / (kScrubSmooth * (double)sr_));
    glideCoeff_ = 1.0 - std::exp(-1.0 / (kScrubRelease * (double)sr_));
    coastSamples_ = (int)(kScrubCoast * sr_);
    correctGain_ = 1.0 / (kScrubCorrect * (double)sr_);
    coastDecay_ = std::exp(-1.0 / (kScrubCoastFade * (double)sr_));
    dropCoef_ = 1.0f - std::exp(-1.0f / (0.004f * sr_));
    h2HoldLen_ = (int)(kH2Hold * sr_);
    h2XfadeLen_ = std::max(16, (int)(kH2Xfade * sr_));
    h2Snap_ = kH2Snap * sr_;
    stretch_.prepare(sr_);
    ghostPreL_.assign((size_t)stretch_.lookahead(), 0.0f);
    ghostPreR_.assign((size_t)stretch_.lookahead(), 0.0f);
    ghostRatio_.assign((size_t)(stretch_.inputLatency() / kBlock + 1), 1.0f);
    dubShift_.prepare(sr_);
    dubGainHist_.assign((size_t)dubShift_.lookahead(), 0.0f);
    posHist_.assign((size_t)(kMaxLatency + dubShift_.lookahead() + 1), 0.0);
    histN_ = 0;
    dubShifting_ = false;
    ghostRatioAt_ = 0;
    if (resetParams) {
        for (int p = 0; p < SC_TRACK_PARAM_COUNT; ++p) params[p].store(paramDef(p).defaultValue);
    }
    for (int p = 0; p < SC_TRACK_PARAM_COUNT; ++p) {
        base_[p] = eff_[p] = params[p].load();
        effectiveOut[p].store(eff_[p]);
    }
    bypassOffInserts();
    const size_t combLen = nextPow2((size_t)(sr_ / kCombLowHz) + 4);
    for (auto &c : comb_) c.assign(combLen, 0.0f);
    combMask_ = combLen - 1;
    filterType_ = (int)(base_[SC_P_FILTER_TYPE] + 0.5f);
    resetFilterState();
    crushPhase_ = 1;
    crushHeld_[0] = crushHeld_[1] = 0;
    ringPhase_ = 0;
    ringMix_.set(0);
    crushMix_.set(eff_[SC_P_CRUSH_MIX]);
    filterMix_.set(eff_[SC_P_FILTER_MIX]);
    orderCode_ = (int)base_[SC_P_FX_ORDER];
    decodeFxOrder(orderCode_, order_);
    duckGain_ = 1;
    duckHold_ = 0;
    phaser_.prepare(sr_);
    chorus_.prepare(sr_);
    comp_.prepare(sr_);
    compPrevQ_ = -1.0;
    compHitLeft_ = 0;
    blockPeak_ = 0;
    eq_.prepare(sr_);
    pitch_.prepare(sr_);
    gainL_.set(0);
    gainR_.set(0);
    sendDelay_.set(0);
    sendReverb_.set(0);
    muteGain_ = audible ? 1.0f : 0.0f;
    clear();
}

void Track::clear() {
    status_ = SC_TRACK_EMPTY;
    playing_ = false;
    rewindPending_ = false;
    paused_ = false;
    pausedOut.store(false, std::memory_order_relaxed);
    len_ = recIdx_ = 0;
    take_ = SCTake{};
    takeBeatFrames_ = 0;
    publishTake();
    recLat_ = 0;
    recTarget_ = 0;
    finishingOut.store(false, std::memory_order_relaxed);
    pos_ = prevRel_ = tapePhase_ = 0;
    loopCount_ = 0;
    resyncClock_ = true;
    snapWindow_ = true;
    trailing_ = false;
    jumpHold_ = 0;
    tail_ = Tail{};
    stretchRestart_ = true;
    stretchOn_ = false;
    stretchMix_ = 0;
    stretch_.reset();
    h2Tail_ = Tail{};
    h2Last_ = -1;
    h2Vel_ = 0;
    h2Hold_ = 0;
    h2Sign_ = 1;
    h2Level_.set(0);
    head2PlayheadOut.store(-1);
    dir_ = 1;
    wobble_.set(0);
    toneLp_[0] = toneLp_[1] = toneLp2_[0] = toneLp2_[1] = 0;
    dropGain_ = dropTarget_ = 1;
    dropRemaining_ = 0;
    scrubbing_ = false;
    scrubVel_ = 0;
    gliding_ = false;
    scrubGain_ = 1;
    chopTape_ = false;
    transport_ = outGate_ = 0;
    dubGain_ = 0;
    lastWrite_ = -1;
    lastTrigger_ = INT64_MIN;
    for (auto &v : voices_) v = ChopVoice{};
    for (auto &g : grains_) g = Grain{};
    grainAccum_ = 0;
    lengthOut.store(0);
    statusOut.store(status_);
}

void Track::resetLfos() {
    for (int m = 0; m < SC_NUM_MODS; ++m) {
        LFO &l = lfos_[m];
        l.phase = 0;
        l.held = l.from = l.to = 0;
        l.rng = Rng(seed_ * 31u + (uint32_t)m * 7919u + 1u);
        modAmount_[m] = 0;
        modOut[m].store(0);
        envs_[m] = Envelope{};
    }
    envLevel_ = 0;
    envSlice_ = envLoop_ = INT64_MIN;
    sliceFired_ = false;
}

void Track::finishRecording() {
    // The take was shifted back by recLat_: its first frames, kept apart, are its end.
    const size_t lat = std::min((size_t)recLat_, recIdx_);
    if (lat > 0) {
        std::copy(preL_.begin(), preL_.begin() + (long)lat, bufL_.begin() + (long)(recIdx_ - lat));
        std::copy(preR_.begin(), preR_.begin() + (long)lat, bufR_.begin() + (long)(recIdx_ - lat));
    }
    recLat_ = 0;
    recTarget_ = 0;
    finishingOut.store(false, std::memory_order_relaxed);
    len_ = recIdx_;
    if (len_ < (size_t)(0.05f * sr_)) { // too short to be a loop
        clear();
        return;
    }
    // On the grid: whole bars long, so whole beats.
    take_.beats = takeBeatFrames_ > 0 ? (int32_t)std::llround((double)len_ / (double)takeBeatFrames_) : 0;
    if (take_.beats <= 0) take_ = SCTake{};
    takeBeatFrames_ = 0;
    publishTake();
    // Short fades at the seam to avoid a click at the loop point.
    const size_t fade = std::min(len_ / 4, (size_t)(0.003f * sr_));
    for (size_t i = 0; i < fade; ++i) {
        const float g = (float)i / (float)fade;
        bufL_[i] *= g;
        bufR_[i] *= g;
        bufL_[len_ - 1 - i] *= g;
        bufR_[len_ - 1 - i] *= g;
    }
    loopCount_ = 0;
    resyncClock_ = true;
    snapWindow_ = true;
    trailing_ = false;
    jumpHold_ = 0;
    dir_ = 1;
    status_ = SC_TRACK_PLAYING;
    playing_ = true;
    transport_ = 1;
    lastWrite_ = -1;
    lastTrigger_ = INT64_MIN;
    stretchRestart_ = true;
    updateWindow(1);
    seatHead(0); // at the loop start: the calipers may have been set before the take
    lengthOut.store(len_);
}

void Track::publishTake() {
    takeBpmOut.store(take_.bpm, std::memory_order_relaxed);
    takeMeterOut.store(take_.meter, std::memory_order_relaxed);
    takeBeatsOut.store(take_.beats, std::memory_order_relaxed);
}

int64_t Track::takeBarFrames() const {
    return status_ == SC_TRACK_RECORDING && takeBeatFrames_ > 0 ? takeBeatFrames_ * meterBeats((float)take_.meter) : 0;
}

void Track::swapIn(std::vector<float> &l, std::vector<float> &r, size_t len, const SCTake &take) {
    if (l.size() != cap_ || r.size() != cap_) return;
    clear();
    bufL_.swap(l);
    bufR_.swap(r);
    pubL_.store(bufL_.data(), std::memory_order_release);
    pubR_.store(bufR_.data(), std::memory_order_release);
    len_ = std::min(len, cap_);
    if (len_ < 64) { // too short to loop
        clear();
        return;
    }
    if (take.bpm > 0 && take.beats > 0) {
        take_ = take;
        publishTake();
    }
    // finishRecording's setup (no seam fades: the tape is taken as it is), then park the head.
    updateWindow(1);
    // The calipers may have been set just before this (restoring a project), so eff_ can still
    // hold last block's values: snap the window to the params on the next control block, and
    // park the head at the loop start once it has (rewind runs at the end of that render).
    snapWindow_ = true;
    rewindPending_ = true;
    paused_ = false;
    status_ = SC_TRACK_STOPPED;
    playing_ = false;
    transport_ = 0;
    lengthOut.store(len_, std::memory_order_release);
    statusOut.store(status_);
}

/// Jump the tape head to the loop start (the end when running in reverse), crossfaded.
void Track::rewind() {
    rewindPending_ = false;
    paused_ = false;
    if (len_ == 0) return;
    // At a standstill lastSpd_ is 0: take the direction from the speed knob.
    const float spd = lastSpd_ != 0.0f ? lastSpd_ : base_[SC_P_SPEED];
    startTail(pos_, lastSpd_ * dir_);
    dir_ = 1;
    const double rel = spd >= 0 ? 0.0 : std::max(0.0, winLen_ - 1.0);
    pos_ = wrapd(winStart_ + rel, (double)len_);
    prevRel_ = rel;
    tapePhase_ = phaseOf(rel);
    resyncClock_ = true;
    trailing_ = wasInside_ = false;
    jumpHold_ = 0;
    lastTrigger_ = INT64_MIN;
    stretchRestart_ = true;
}

void Track::launch(int cmd, int offset, double grid) {
    if (len_ == 0) return;
    double rel = 0; // where in the window the head is on the boundary
    if (cmd == SC_CMD_PLAY) {
        if (status_ != SC_TRACK_STOPPED) return;
        if (rewindPending_) rewind(); // STOP (still braking): from the start; it rewound already once braked
        else if (grid > 0) rel = std::floor(wrapd(pos_ - winStart_, (double)len_) / grid) * grid; // paused
        status_ = SC_TRACK_PLAYING;
        playing_ = true;
    } else if (cmd == SC_CMD_RETRIGGER) {
        if (status_ != SC_TRACK_PLAYING && status_ != SC_TRACK_OVERDUBBING) return;
        rewind();
    } else {
        return;
    }
    transport_ = 1; // at full speed at once: spinning up would put it behind
    // On the boundary, `offset` frames into the block: so the block starts that far before.
    const double spd = (double)base_[SC_P_SPEED];
    const double win = std::max(1.0, winLen_);
    rel = wrapd(rel - (double)offset * spd, win);
    pos_ = wrapd(winStart_ + rel, (double)len_);
    prevRel_ = rel;
    tapePhase_ = phaseOf(rel);
    resyncClock_ = true;
    lastTrigger_ = INT64_MIN;
    stretchRestart_ = true;
    statusOut.store(status_);
}

void Track::seatHead(double rel) {
    rel = wrapd(rel, std::max(1.0, winLen_));
    pos_ = wrapd(winStart_ + rel, (double)len_);
    prevRel_ = rel;
    tapePhase_ = phaseOf(rel);
}

void Track::finishTake(size_t length, bool stop) {
    if (status_ != SC_TRACK_RECORDING) return;
    const size_t taken = recIdx_;
    length = std::clamp(length, (size_t)1, taken);
    // Shifted back by recLat_, frame k of the take sits at k - recLat_ (its first frames kept apart): trimmed, the
    // frames kept apart still end the loop.
    if (length < taken && recLat_ > 0 && (size_t)recLat_ > length) recLat_ = (int)length;
    recIdx_ = length;
    finishRecording();
    if (status_ != SC_TRACK_PLAYING) return; // too short: cleared
    if (stop) {
        status_ = SC_TRACK_STOPPED;
        playing_ = false;
        transport_ = 0;
    } else if (taken > length) {
        seatHead((double)((taken - length) % length));
    }
    statusOut.store(status_);
}

void Track::startRecording(int offset, size_t target, float bpm, int meter, int64_t beatFrames) {
    if (status_ != SC_TRACK_EMPTY) return;
    status_ = SC_TRACK_RECORDING;
    take_ = bpm > 0 && beatFrames > 0 ? SCTake{bpm, meter, 0} : SCTake{};
    takeBeatFrames_ = bpm > 0 ? beatFrames : 0;
    paused_ = false;
    recIdx_ = len_ = 0;
    recLat_ = inLatency_;
    recTarget_ = std::min(target, cap_);
    recStopAfter_ = false;
    recSkip_ = offset;
    lengthOut.store(0);
    statusOut.store(status_);
}

void Track::handleCommand(SCCommand cmd) {
    switch (cmd) {
    case SC_CMD_RECORD:
        switch (status_) {
        case SC_TRACK_EMPTY: startRecording(0); break;
        case SC_TRACK_RECORDING: finishRecording(); break;
        case SC_TRACK_PLAYING: status_ = SC_TRACK_OVERDUBBING; break;
        case SC_TRACK_OVERDUBBING: status_ = SC_TRACK_PLAYING; break;
        case SC_TRACK_STOPPED:
            if (rewindPending_) rewind();
            status_ = SC_TRACK_OVERDUBBING;
            playing_ = true;
            // At full speed at once: a tape spinning up (BRAKE) would keep only a sample of the input per position
            // it passes, squeezing the start of the overdub into a burst played back many times faster.
            transport_ = 1.0f;
            break;
        }
        break;
    case SC_CMD_PLAY:
        // Restarting before a STOP has finished braking: go from the loop start now.
        if (rewindPending_ && status_ == SC_TRACK_STOPPED) rewind();
        switch (status_) {
        case SC_TRACK_RECORDING: finishRecording(); break;
        case SC_TRACK_PLAYING:
        case SC_TRACK_OVERDUBBING:
            status_ = SC_TRACK_STOPPED;
            playing_ = false;
            paused_ = true;
            break;
        case SC_TRACK_STOPPED:
            status_ = SC_TRACK_PLAYING;
            playing_ = true;
            break;
        default: break;
        }
        break;
    case SC_CMD_CLEAR: clear(); break;
    case SC_CMD_RESET_LFOS: resetLfos(); break;
    case SC_CMD_RETRIGGER:
        if (len_ > 0) rewind();
        break;
    case SC_CMD_STOP:
        if (status_ == SC_TRACK_RECORDING) {
            finishRecording(); // the head is already at the loop start
            if (status_ == SC_TRACK_EMPTY) break;
            status_ = SC_TRACK_STOPPED;
            playing_ = false;
            transport_ = 0;
            break;
        }
        if (status_ == SC_TRACK_EMPTY) break;
        status_ = SC_TRACK_STOPPED;
        playing_ = false;
        paused_ = false;
        if (transport_ <= 0.0f) rewind();
        else rewindPending_ = true; // let the brake run out first
        break;
    }
    statusOut.store(status_);
    pausedOut.store(paused_ && status_ == SC_TRACK_STOPPED, std::memory_order_relaxed);
}

// ---------------------------------------------------------------- control rate

void Track::updateWindow(int n) {
    if (len_ == 0) return;
    const double len = (double)len_;
    const double minWin = std::min(len, std::max(64.0, 0.005 * sr_));
    // Calipers: the window is [start, end]. Base values may be crossed, so order them, then keep
    // a minimum width inside the recording.
    const double a = std::clamp((double)eff_[SC_P_START], 0.0, 1.0) * len;
    const double b = std::clamp((double)eff_[SC_P_END], 0.0, 1.0) * len;
    const double wl = std::clamp(std::fabs(b - a), minWin, len);
    const double ws = std::clamp(std::min(a, b), 0.0, len - wl);
    if (snapWindow_) {
        winStartTarget_ = ws;
        winLenTarget_ = wl;
        snapWindow_ = false;
    }
    // Glide from last block's target to this one over the block (see stepWindow), unless an edge
    // moves faster than kMaxTrailSweep: an instant change (caliper set, square LFO) is applied at
    // once, and the head jumps in rather than trailing a caliper it can never catch.
    const double startStep = (ws - winStartTarget_) / n;
    const double endStep = (ws + wl - winStartTarget_ - winLenTarget_) / n;
    fastMove_ = std::max(std::fabs(startStep), std::fabs(endStep)) > kMaxTrailSweep;
    winStart_ = fastMove_ ? ws : winStartTarget_;
    winLen_ = fastMove_ ? wl : winLenTarget_;
    winStartStep_ = fastMove_ ? 0.0 : startStep;
    winLenStep_ = fastMove_ ? 0.0 : (wl - winLen_) / n;
    winStartTarget_ = ws;
    winLenTarget_ = wl;
}

void Track::stepWindow() {
    winStart_ += winStartStep_;
    winLen_ += winLenStep_;
}

// Range a modulated param sweeps: START moves between the recording's edge and the END caliper
// (and END between START and the other edge), so modulation never pushes one past the other.
static void modRange(int p, const float *base, float &lo, float &hi) {
    lo = 0;
    hi = 1;
    if (p != SC_P_START && p != SC_P_END) return;
    const float s = base[SC_P_START], e = base[SC_P_END];
    const float other = p == SC_P_START ? e : s;
    const bool leftSide = (p == SC_P_START) == (s <= e);
    if (leftSide) hi = other;
    else lo = other;
}

void Track::updateParams(int n) {
    for (int p = 0; p < SC_TRACK_PARAM_COUNT; ++p) {
        base_[p] = params[p].load(std::memory_order_relaxed);
        eff_[p] = base_[p];
    }
    const double loopPosition = (double)loopCount_ + tapePhase_;
    // A synced LFO on SPEED runs on the nominal clock: base speed x brake, not the modulated
    // speed. It follows the tape everywhere else (and is re-locked to it when not in use).
    // The same goes for START/END: they reshape the window the tape phase is measured in.
    auto onTapeClock = [](int p) { return p == SC_P_SPEED || p == SC_P_START || p == SC_P_END; };
    bool nominalUsed = false;
    for (int m = 0; m < SC_NUM_MODS; ++m)
        nominalUsed |= base_[modParam(m, SC_MOD_ON)] > 0.5f && base_[modParam(m, SC_MOD_TYPE)] < 0.5f &&
                       base_[modParam(m, SC_MOD_SYNC)] > 0.5f &&
                       base_[modParam(m, SC_MOD_DEPTH)] != 0.0f &&
                       onTapeClock(modDestParam((int)base_[modParam(m, SC_MOD_DEST)]));
    const double baseWin = std::max(std::fabs((double)base_[SC_P_END] - base_[SC_P_START]) * (double)len_,
                                    std::max(64.0, 0.005 * sr_));
    if (!nominalUsed || resyncClock_ || scrubbing_ || len_ == 0) {
        nominalLoopPos_ = loopPosition;
        resyncClock_ = false;
    } else {
        nominalLoopPos_ += (double)base_[SC_P_SPEED] * transport_ * n / baseWin;
    }
    auto applyMod = [&](int p, float amount) {
        // DENSITY's LFO moves the note value too (whichever is in use: SC_P_GRAIN_SYNC), a note at a time.
        if (p == SC_P_GRAIN_DENSITY)
            eff_[SC_P_GRAIN_NOTE] = fromNorm(SC_P_GRAIN_NOTE, toNorm(SC_P_GRAIN_NOTE, eff_[SC_P_GRAIN_NOTE]) + amount);
        float lo, hi;
        modRange(p, base_, lo, hi);
        if (lo == 0 && hi == 1) {
            eff_[p] = fromNorm(p, toNorm(p, eff_[p]) + amount);
        } else { // START/END (plain 0..1) sweep within [lo, hi] instead
            const float span = hi - lo;
            const float n0 = span > 0 ? (eff_[p] - lo) / span : 0.0f;
            eff_[p] = lo + clampf(n0 + amount, 0.0f, 1.0f) * span;
        }
    };
    // LFOs aimed at an LFO's RATE or DEPTH (another's or their own) apply last block's output, so
    // slot order doesn't matter and two LFOs can drive each other: the loop has one block (32
    // frames) of delay and every value stays clamped to its range, so it can't run away.
    for (int m = 0; m < SC_NUM_MODS; ++m) {
        const int p = modDestParam((int)base_[modParam(m, SC_MOD_DEST)]);
        if (isModParam(p) && modAmount_[m] != 0.0f) applyMod(p, modAmount_[m]);
    }
    // What fires envelopes this block: the head crossing into a new slice or loop, the clock crossing a note.
    const bool headRuns = len_ > 0 && playing_ && !scrubbing_ && transport_ > 0.05f;
    const int slices = std::max(1, (int)eff_[SC_P_SLICES]);
    const int64_t sliceNow = loopCount_ * slices + (int64_t)std::floor(tapePhase_ * slices);
    bool sliceCrossed = (int)base_[SC_P_MODE] == SC_MODE_CHOP ? sliceFired_ : headRuns && sliceNow != envSlice_;
    if (envSlice_ == INT64_MIN && (int)base_[SC_P_MODE] != SC_MODE_CHOP) sliceCrossed = false; // nothing to cross yet
    const bool loopCrossed = headRuns && envLoop_ != INT64_MIN && loopCount_ != envLoop_;
    sliceFired_ = false;
    envSlice_ = headRuns ? sliceNow : INT64_MIN;
    envLoop_ = headRuns ? loopCount_ : INT64_MIN;
    const double clockEnd = clockQ_ + clockQpf_ * (n - 1);
    for (int m = 0; m < SC_NUM_MODS; ++m) {
        const int dest = (int)base_[modParam(m, SC_MOD_DEST)];
        const int p = modDestParam(dest);
        float value, depth;
        if (base_[modParam(m, SC_MOD_TYPE)] > 0.5f) {
            Envelope &env = envs_[m];
            bool fire = false;
            switch ((int)base_[modParam(m, SC_MOD_TRIGGER)]) {
            case SC_ENV_LEVEL: {
                const float thresh = std::pow(10.0f, base_[modParam(m, SC_MOD_THRESH)] / 20.0f);
                if (env.armed && envLevel_ >= thresh) {
                    fire = true;
                    env.armed = false;
                } else if (!env.armed && envLevel_ < thresh * 0.5f) {
                    env.armed = true;
                }
                break;
            }
            case SC_ENV_SLICE: fire = sliceCrossed; break;
            case SC_ENV_CLOCK: {
                const double q = (double)noteQuarters(modParam(m, SC_MOD_NOTE), base_[modParam(m, SC_MOD_NOTE)]);
                fire = clockRunning_ && q > 0 && std::floor(clockEnd / q) != std::floor(envPrevQ_ / q);
                break;
            }
            case SC_ENV_LOOP: fire = loopCrossed; break;
            default: break;
            }
            if (fire) env.trigger();
            value = env.advance(base_[modParam(m, SC_MOD_ATTACK)], base_[modParam(m, SC_MOD_DECAY)], n, sr_);
            depth = eff_[modParam(m, SC_MOD_ENV_DEPTH)];
            // The LFO keeps its phase while the slot is an envelope, so it comes back in step.
            lfos_[m].advance((int)base_[modParam(m, SC_MOD_SHAPE)], eff_[modParam(m, SC_MOD_RATE)],
                             base_[modParam(m, SC_MOD_SYNC)] > 0.5f, n, sr_, loopPosition, len_ > 0 && playing_);
        } else {
            const int shape = (int)base_[modParam(m, SC_MOD_SHAPE)];
            const float rate = eff_[modParam(m, SC_MOD_RATE)];
            const bool synced = base_[modParam(m, SC_MOD_SYNC)] > 0.5f;
            const double clock = onTapeClock(p) ? nominalLoopPos_ : loopPosition;
            value = lfos_[m].advance(shape, rate, synced, n, sr_, clock, len_ > 0 && playing_);
            depth = eff_[modParam(m, SC_MOD_DEPTH)];
            // Out of use, the envelope rests (and re-arms), so it starts from 0 when the slot becomes one.
            envs_[m] = Envelope{};
        }
        modOut[m].store(value, std::memory_order_relaxed);
        // An LFO that is off keeps running (so it is in phase when switched back on) but moves nothing.
        const bool on = base_[modParam(m, SC_MOD_ON)] > 0.5f;
        modAmount_[m] = p < 0 || !on ? 0.0f : depth * value;
        if (p < 0 || !on || depth == 0.0f || isModParam(p)) continue;
        applyMod(p, depth * value);
    }
    if (clockRunning_) envPrevQ_ = clockEnd;
    // fromNorm already rounds discrete params.
    for (int p = 0; p < SC_TRACK_PARAM_COUNT; ++p) effectiveOut[p].store(eff_[p], std::memory_order_relaxed);
    // After the telemetry, so the UI still shows the MIX a switched-off effect would have.
    bypassOffInserts();
    updateWindow(n);
}

// An insert whose ON switch is off runs at MIX 0: each effect ramps its mix, so switching is click-free.
void Track::bypassOffInserts() {
    static constexpr int kSwitches[][2] = {
        {SC_P_CRUSH_ON, SC_P_CRUSH_MIX},   {SC_P_RING_ON, SC_P_RING_MIX},     {SC_P_PITCH_ON, SC_P_PITCH_MIX},
        {SC_P_PHASER_ON, SC_P_PHASER_MIX}, {SC_P_CHORUS_ON, SC_P_CHORUS_MIX}, {SC_P_FILTER_ON, SC_P_FILTER_MIX},
        {SC_P_COMP_ON, SC_P_COMP_MIX},
    };
    for (const auto &sw : kSwitches)
        if (base_[sw[0]] < 0.5f) eff_[sw[1]] = 0.0f;
}

// ---------------------------------------------------------------- tape head

void Track::startTail(double fromPos, float spd) {
    tail_ = Tail{fromPos, spd, xfadeLen_};
}

void Track::advanceHead(float spd) {
    const double len = (double)len_;
    double newPos = pos_ + spd;
    double rel = wrapd(newPos - winStart_, len);
    // A caliper swept over the head (dragged or modulated) on the side the head is heading toward
    // the window from: the head plays on at tape speed until it is back inside. Looping it instead
    // repeats on every sample while the caliper outruns the tape (the head then reads at the
    // caliper's speed: a high chirp), and dragging it along chirps too. A fast, instant move
    // (caliper set, square LFO) jumps the head in, crossfaded, but at most once per hold time.
    if (jumpHold_ > 0) --jumpHold_;
    const bool inside = rel < winLen_;
    const double ahead = spd >= 0 ? winStart_ - newPos : newPos - (winStart_ + winLen_);
    if (inside) {
        trailing_ = false;
    } else if (ahead > 0 && (trailing_ || wasInside_)) {
        if (trailing_ || !fastMove_ || jumpHold_ > 0) {
            trailing_ = true;
            rel = spd >= 0 ? 0.0 : std::max(0.0, winLen_ - 1.0); // phase holds at the edge it will enter
            pos_ = newPos;
            prevRel_ = rel;
            tapePhase_ = phaseOf(rel);
            wasInside_ = false;
            return;
        }
        jumpHold_ = holdLen_;
        stretchRestart_ = true; // the head jumps in: so does the ghost's path
    }
    wasInside_ = true;
    const bool wrapFwd = spd > 0 && rel < prevRel_ - 0.5 * winLen_;
    const bool wrapBack = spd < 0 && rel > prevRel_ + 0.5 * winLen_;
    if ((bounce_ || dir_ < 0) && (rel >= winLen_ || wrapFwd || wrapBack)) {
        // BOUNCE: turn around at the edge the head ran into (no jump). A head still running
        // backwards when BOUNCE is switched off turns forward once more at its next edge.
        // Each pass counts as one loop, so the tape phase keeps moving the same way.
        const bool fwd = spd >= 0;
        loopCount_ += (dir_ > 0) == fwd ? 1 : -1;
        dir_ = -dir_;
        rel = fwd ? std::max(0.0, winLen_ - 1.0) : 0.0;
        newPos = winStart_ + rel;
    } else if (rel >= winLen_) { // left the loop window: jump to the other edge, crossfaded
        startTail(newPos, spd);
        if (spd >= 0) {
            rel = 0;
            ++loopCount_;
        } else {
            rel = std::max(0.0, winLen_ - 1.0);
            --loopCount_;
        }
        newPos = winStart_ + rel;
    } else if (wrapFwd) {
        ++loopCount_; // natural wrap of a full-length window
    } else if (wrapBack) {
        --loopCount_;
    }
    prevRel_ = rel;
    pos_ = wrapd(newPos, len);
    tapePhase_ = phaseOf(rel);
}

// ---------------------------------------------------------------- KEEP PITCH (Loop mode)

// Tape frames the head will cover over the next `frames` frames at `speed` (signed), its transport ramping toward
// where PLAY / PAUSE / STOP sent it (BRAKE) a block at a time, as process() moves it; `transportThen`: its transport
// after them.
double Track::plannedTravel(int frames, float speed, float *transportThen) const {
    const float target = playing_ ? 1.0f : 0.0f;
    const float brake = base_[SC_P_BRAKE];
    const float step = brake < 0.01f ? 1.0f : (float)kBlock / (brake * sr_); // per block
    double sum = 0;
    float t = transport_; // this block's (already stepped)
    for (int done = 0; done < frames; done += kBlock) {
        sum += (double)t * std::min(kBlock, frames - done);
        t = target > t ? std::min(target, t + step) : std::max(target, t - step);
    }
    if (transportThen) *transportThen = t;
    return sum * (double)speed;
}

// Reads the tape where the head will be after `travel` more tape frames along its path (the window's wraps, BOUNCE's
// turns), `offset` behind it like readTape. A new pass of a part-window jumps, crossfaded like the head's own jumps
// (the ghost moving at `vel` frames a frame). Head 2 is read the same distance on from where it is.
void Track::readGhost(float &l, float &r, double travel, double offset, double vel) {
    const double len = (double)len_, w = winLen_;
    double at;
    int64_t lap = ghost_.lap;
    if (trailing_) {
        at = pos_ + travel;
    } else if (bounce_ || dir_ < 0) {
        // Unfolded over two passes (forward then back), as readHead2 does.
        const double u = (dir_ > 0 ? prevRel_ : 2.0 * w - prevRel_) + travel;
        const double u2 = wrapd(u, 2.0 * w);
        at = winStart_ + (u2 < w ? u2 : 2.0 * w - u2);
    } else {
        const double x = prevRel_ + travel;
        lap = (int64_t)std::floor(x / w);
        at = winStart_ + (x - (double)lap * w);
    }
    at = wrapd(at, len);
    if (lap != ghost_.lap && ghost_.last >= 0 && w < len - 1.0)
        ghost_.tail = Tail{ghost_.last + vel, (float)vel, xfadeLen_};
    ghost_.lap = lap;
    ghost_.last = at;
    l = readHermite(bufL_.data(), len_, at - offset);
    r = readHermite(bufR_.data(), len_, at - offset);
    if (ghost_.tail.remaining > 0) {
        const float g = (float)ghost_.tail.remaining / (float)xfadeLen_;
        l = l * (1.0f - g) + readHermite(bufL_.data(), len_, ghost_.tail.pos - offset) * g;
        r = r * (1.0f - g) + readHermite(bufR_.data(), len_, ghost_.tail.pos - offset) * g;
        ghost_.tail.pos += ghost_.tail.spd;
        --ghost_.tail.remaining;
    }
    if (h2Level_.cur > 0.0f && h2Last_ >= 0) {
        const double rel2 = wrapd(h2Last_ - winStart_, len);
        const double at2 = rel2 < w ? winStart_ + wrapd(rel2 + travel, w) : h2Last_ + travel;
        l += readHermite(bufL_.data(), len_, at2 - offset) * h2Level_.cur;
        r += readHermite(bufR_.data(), len_, at2 - offset) * h2Level_.cur;
    }
}

// Primes the stretcher from the head's path over the lookahead (`travel` frames of tape on, at `speed`): its next
// output is then what the head is about to play.
void Track::restartStretch(float speed, double travel, float transpose) {
    const int L = stretch_.lookahead();
    ghost_ = Ghost{};
    const float target = playing_ ? 1.0f : 0.0f;
    const float brake = base_[SC_P_BRAKE];
    const float step = brake < 0.01f ? 1.0f : (float)kBlock / (brake * sr_);
    float t = transport_;
    double d = 0;
    for (int k = 0; k < L; ++k) {
        readGhost(ghostPreL_[(size_t)k], ghostPreR_[(size_t)k], d, 0.0, (double)speed * t);
        d += (double)speed * t;
        if ((k + 1) % kBlock == 0) t = target > t ? std::min(target, t + step) : std::max(target, t - step);
    }
    for (auto &x : ghostRatio_) x = transpose;
    stretch_.restart(ghostPreL_.data(), ghostPreR_.data(), transpose);
    ghostTravel_ = travel;
    stretchRestart_ = false;
}

// Scrub: the head glides after the (extrapolated) finger anywhere in the recording, past the
// calipers too. Inside the loop window the tape phase follows it, so synced LFOs move with the hand.
void Track::scrubHead() {
    const double len = (double)len_;
    if (scrubSinceUpdate_ < coastSamples_) ++scrubSinceUpdate_;
    else scrubGoalVel_ *= coastDecay_;
    scrubGoal_ = std::clamp(scrubGoal_ + scrubGoalVel_, 0.0, len - 1.0);
    const double target = scrubGoalVel_ + (scrubGoal_ - pos_) * correctGain_;
    scrubMid_ += (target - scrubMid_) * scrubCoeff_;
    scrubVel_ += (scrubMid_ - scrubVel_) * scrubCoeff_;
    scrubVel_ = std::clamp(scrubVel_, -kScrubMaxSpeed, kScrubMaxSpeed);
    pos_ = std::clamp(pos_ + scrubVel_, 0.0, len - 1.0);
    const double rel = pos_ - winStart_;
    trailing_ = false;
    wasInside_ = rel >= 0.0 && rel < winLen_; // released outside the window: loop back in as before
    if (wasInside_) {
        prevRel_ = rel;
        tapePhase_ = phaseOf(rel);
    }
}

// Reads the tape at `at` (crossfading the tail of the last jump), `offset` samples behind it.
void Track::readTape(float &l, float &r, double at, double offset) {
    l = readHermite(bufL_.data(), len_, at - offset);
    r = readHermite(bufR_.data(), len_, at - offset);
    if (tail_.remaining > 0) {
        const float g = (float)tail_.remaining / (float)xfadeLen_;
        const float tl = readHermite(bufL_.data(), len_, tail_.pos - offset);
        const float tr = readHermite(bufR_.data(), len_, tail_.pos - offset);
        l = l * (1.0f - g) + tl * g;
        r = r * (1.0f - g) + tr * g;
        tail_.pos += tail_.spd;
        --tail_.remaining;
    }
}

// The second head trails the main one by OFFSET of the window along the path the main head
// travelled: it is where the main head was OFFSET of tape ago. Normally that wraps inside the
// window; with BOUNCE the path folds at the edges, so after the main head turns around, head 2
// runs on into the edge, crosses it and turns too, then follows it back. "Behind" is set by the
// way the tape last moved (`tapeVel`, not flipped by BOUNCE), so it doesn't swap sides when the
// tape stops.
//
// Like a real playback head it runs at tape speed. Moving the calipers (by hand or LFO) moves
// that target spot, and following it directly bends head 2's pitch with every move: a scratch.
// Instead it is nudged toward the target by at most kH2Pull (a slight pitch drift), and a bigger
// gap (window wrap, an OFFSET or caliper change) re-seats it with a crossfade, at most once per
// hold time.
void Track::readHead2(float &l, float &r, double offset, double tapeVel) {
    h2Off_ += h2Step_;
    if (std::fabs(tapeVel) > 1e-9) h2Sign_ = tapeVel > 0 ? 1 : -1;
    const double w = winLen_;
    const double back = h2Sign_ * h2Off_;
    double rel, dir = 1.0;
    if (bounce_ || dir_ < 0) {
        // Unfolded path over two passes: forward in [0, w), back in [w, 2w).
        const double u = dir_ > 0 ? prevRel_ : 2.0 * w - prevRel_;
        const double u2 = wrapd(u - back, 2.0 * w);
        rel = u2 < w ? u2 : 2.0 * w - u2;
        if (u2 >= w) dir = -1.0;
    } else {
        rel = wrapd(prevRel_ - back, w);
    }
    const double target = winStart_ + rel;
    const double len = (double)len_;
    const double vel = tapeVel * dir;
    double at = target;
    if (h2Last_ >= 0) {
        at = h2Last_ + vel;
        double err = target - at;
        if (err > 0.5 * len) err -= len;
        else if (err < -0.5 * len) err += len;
        if (h2Hold_ > 0) --h2Hold_;
        if (std::fabs(err) <= h2Snap_) {
            at += std::clamp(err, -kH2Pull, kH2Pull);
        } else if (h2Hold_ == 0) {
            h2Tail_ = Tail{at, (float)vel, h2XfadeLen_};
            at = target;
            h2Hold_ = h2HoldLen_;
        }
    }
    at = wrapd(at, len);
    h2Last_ = at;
    h2Vel_ = vel;
    float hl = readHermite(bufL_.data(), len_, at - offset);
    float hr = readHermite(bufR_.data(), len_, at - offset);
    if (h2Tail_.remaining > 0) {
        const float g = (float)h2Tail_.remaining / (float)h2XfadeLen_;
        hl = hl * (1.0f - g) + readHermite(bufL_.data(), len_, h2Tail_.pos - offset) * g;
        hr = hr * (1.0f - g) + readHermite(bufR_.data(), len_, h2Tail_.pos - offset) * g;
        h2Tail_.pos += h2Tail_.spd;
        --h2Tail_.remaining;
    }
    const float g = h2Level_.cur;
    l += hl * g;
    r += hr * g;
}

// Per block, Loop mode: BOUNCE, wow & flutter, HISS and head 2 settings. Called after
// the scrub state is settled for the block.
void Track::updateLoopBlock(int mode, float spd, int frames) {
    const bool loop = mode == SC_MODE_LOOP;
    bounce_ = loop && base_[SC_P_BOUNCE] > 0.5f;
    if (!loop) dir_ = 1;
    const float n = (float)frames;
    const float capstan = std::min(3.0f, std::fabs(spd)); // wow/flutter/hiss follow the tape speed
    const float moving = std::min(1.0f, capstan);

    // Wow: a slow sine with a wandering rate. Flutter: a faster sine plus band-limited noise.
    wowDrift_ += 0.002f * (rng_.bipolar() - wowDrift_);
    wowPhase_ = fract(wowPhase_ + (double)(kWowHz * (1.0f + 0.3f * wowDrift_) * capstan * n / sr_));
    flutterPhase_ = fract(flutterPhase_ + (double)(kFlutterHz * capstan * n / sr_));
    flutterNoise_ += 0.15f * moving * (rng_.bipolar() - flutterNoise_);
    const float wowAmp = eff_[SC_P_WOW] * kWowDepth * sr_ / (kTwoPi * kWowHz);
    const float flAmp = eff_[SC_P_FLUTTER] * kFlutterDepth * sr_ / (kTwoPi * kFlutterHz);
    const float wobble = wowAmp * std::sin(kTwoPi * (float)wowPhase_) +
                         flAmp * (0.7f * std::sin(kTwoPi * (float)flutterPhase_) + flutterNoise_);
    wobble_.target(loop ? wobble : 0.0f, frames);

    // Hiss: worn tape (hiss, dull top, dropouts).
    const float hiss = loop ? eff_[SC_P_HISS] : 0.0f;
    toneCoef_ = hiss > 0.0f ? 1.0f - std::exp(-kTwoPi * kHissTopHz * std::exp2(-kHissOctaves * hiss) / sr_) : 1.0f;
    hiss_ = hiss * hiss * kHissLevel * moving;
    if (dropRemaining_ > 0) {
        dropRemaining_ -= frames;
    } else {
        dropTarget_ = 1.0f;
        if (rng_.uniform() < hiss * hiss * hiss * kHissDropouts * moving * n / sr_) {
            dropRemaining_ = (int)((0.02f + 0.13f * rng_.uniform()) * sr_);
            dropTarget_ = 1.0f - hiss * (0.5f + 0.5f * rng_.uniform());
        }
    }

    // Head 2: OFFSET glides across the block unless it moves too fast to follow (then it jumps).
    const bool h2On = loop && len_ > 0 && base_[SC_P_HEAD2] > 0.5f;
    h2Level_.target(h2On ? eff_[SC_P_HEAD2_LEVEL] : 0.0f, frames);
    const double offTarget = (double)eff_[SC_P_HEAD2_OFFSET] * winLen_;
    h2Step_ = (offTarget - h2Off_) / n;
    if (std::fabs(h2Step_) > kMaxTrailSweep || h2Last_ < 0) {
        h2Off_ = offTarget;
        h2Step_ = 0;
    }
}

void Track::applyHiss(float &l, float &r) {
    if (toneCoef_ >= 1.0f && hiss_ == 0.0f && dropGain_ == 1.0f && dropTarget_ == 1.0f) { // off: exact bypass
        toneLp_[0] = toneLp2_[0] = l;
        toneLp_[1] = toneLp2_[1] = r;
        return;
    }
    // Two one-pole lowpasses (12 dB/octave): the worn tape's dull top.
    toneLp_[0] += (l - toneLp_[0]) * toneCoef_;
    toneLp_[1] += (r - toneLp_[1]) * toneCoef_;
    toneLp2_[0] += (toneLp_[0] - toneLp2_[0]) * toneCoef_;
    toneLp2_[1] += (toneLp_[1] - toneLp2_[1]) * toneCoef_;
    dropGain_ += (dropTarget_ - dropGain_) * dropCoef_;
    if (std::fabs(dropTarget_ - dropGain_) < 1e-5f) dropGain_ = dropTarget_;
    l = toneLp2_[0] * dropGain_;
    r = toneLp2_[1] * dropGain_;
    if (hiss_ > 0.0f) {
        l += hiss_ * rng_.bipolar();
        r += hiss_ * rng_.bipolar();
    }
}

void Track::writeOverdub(float inL, float inR, float feedback) {
    // Where the head was when what is coming in now was played (the input's round trip behind it).
    double at = pos_;
    if (inLatency_ > 0) at -= (double)inLatency_ * (double)lastSpd_ * (double)dir_;
    writeTape(at, inL * dubGain_, inR * dubGain_, 1.0f - dubGain_ * (1.0f - feedback));
}

// Adds `il`/`ir` to the tape at `at`, what is there kept by `f`; filling the cells skipped since the last write.
void Track::writeTape(double at, float il, float ir, float f) {
    const int64_t L = (int64_t)len_;
    int64_t idx = (int64_t)std::floor(at);
    idx = ((idx % L) + L) % L;
    auto write = [&](int64_t k) {
        k = ((k % L) + L) % L;
        bufL_[(size_t)k] = bufL_[(size_t)k] * f + il;
        bufR_[(size_t)k] = bufR_[(size_t)k] * f + ir;
    };
    if (lastWrite_ < 0) {
        write(idx);
    } else if (idx != lastWrite_) {
        int64_t d = idx - lastWrite_;
        if (d > L / 2) d -= L;
        else if (d < -L / 2) d += L;
        const int64_t ad = d < 0 ? -d : d;
        if (ad > 0 && ad <= 16) { // fill skipped cells when running faster than 1x
            const int64_t step = d > 0 ? 1 : -1;
            for (int64_t k = 1; k <= ad; ++k) write(lastWrite_ + k * step);
        } else {
            write(idx);
        }
    }
    lastWrite_ = idx;
}

// ---------------------------------------------------------------- chop

static constexpr float kChopAttack = 0.0015f;  // s
static constexpr float kChopRelease = 0.004f;  // s, end of gate
static constexpr double kChopAttackMaxSlices = 1.5; // fade-in length at full ATTACK

// A trigger fires each time the tape head crosses into a new slice, so the rhythm follows
// the tape speed and the slice count.
void Track::checkSliceTrigger(float spd) {
    const int N = std::max(1, (int)eff_[SC_P_SLICES]);
    // Nearly stopped (spinning up or braking through BRAKE): leave the slice untriggered, so it
    // fires, from the head's offset in it, once the tape gets going.
    if (transport_ <= 0.05f) return;
    const int64_t idx = loopCount_ * N + (int64_t)std::floor(tapePhase_ * N);
    if (idx != lastTrigger_) {
        lastTrigger_ = idx;
        if (rng_.uniform() < eff_[SC_P_CHANCE]) {
            triggerSlice(N, spd);
            sliceFired_ = true; // fires SC_ENV_SLICE envelopes at the next block
        }
    }
}

void Track::triggerSlice(int N, float spd) {
    const int order = (int)base_[SC_P_ORDER];

    // The slice sequence follows the tape head: find the slice the head is in and how far into
    // it it is (non-zero after the slice count changes mid-slice). Fwd then plays exactly what
    // the tape plays; the other orders remap which slice is heard at the same offset.
    const double sliceLen = winLen_ / N;
    const double rel = tapePhase_ * winLen_;
    const int headSlice = std::clamp((int)std::floor(rel / sliceLen), 0, N - 1);
    const double offset = rel - headSlice * sliceLen;
    const int64_t k = loopCount_ * N + headSlice;
    const int64_t km = headSlice;
    int s = 0;
    switch (order) {
    case 0: s = (int)km; break;
    case 1: s = N - 1 - (int)km; break;
    case 2: s = (int)(rng_.next() % (uint32_t)N); break;
    case 3:
        if (N > 1) {
            const int64_t P = 2 * N - 2;
            const int64_t m = ((k % P) + P) % P;
            s = (int)(m < N ? m : P - m);
        }
        break;
    default: break;
    }

    // Start at the head's offset within the chosen slice; the sample sounding this frame is
    // one step behind the head.
    double start = winStart_ + s * sliceLen + offset - (double)spd;
    const double aspd = std::max(0.05, std::fabs((double)spd));
    const double sliceFrames = sliceLen / aspd;
    // KEEP PITCH: the slice plays at its own pitch (renderChop), as far into it as the head has been in its slice
    // for, and stops at its end: cut short by the next slice when faster, a gap before it when slower.
    double left = 0;
    if (base_[SC_P_KEEP_PITCH] > 0.5f) {
        const bool fwd = spd >= 0.0f;
        const double into = std::min(sliceLen, (fwd ? offset : sliceLen - offset) / aspd); // tape frames, at 1x
        start = winStart_ + s * sliceLen + (fwd ? into : sliceLen - into);
        left = sliceLen - into;
    }
    // Full gate holds the slice until the next trigger, so contiguous slices (Fwd order at
    // defaults) play back exactly like loop mode.
    const float gate = eff_[SC_P_GATE];
    const int gateFrames = gate >= 0.999f ? INT_MAX
                                          : (int)std::clamp((double)gate * sliceFrames, 64.0, 10.0 * sr_);

    // ATTACK: fade-in relative to the slice (follows the tape speed via sliceFrames), never
    // shorter than the click-free minimum. Full ATTACK spans 1.5 slices, so slices swell in
    // without ever quite peaking.
    const float attackFrames = std::max(kChopAttack * sr_, (float)(eff_[SC_P_ATTACK] * kChopAttackMaxSlices * sliceFrames));
    const float attackInc = 1.0f / attackFrames;

    // The previous slice hands over with the click-free minimum: at the default ATTACK that is
    // a linear crossfade matching the new voice's fade-in, so contiguous audio sums to unity
    // (no bump at slice boundaries). Longer attacks then swell in audibly instead of being
    // masked by the outgoing slice.
    ChopVoice &old = voices_[voiceIdx_];
    if (old.active && !old.releasing) {
        old.releasing = true;
        old.releaseInc = old.env / (kChopAttack * sr_);
    }
    // Take a free voice, else steal the quietest.
    int next = -1;
    float quietest = 2.0f;
    for (int i = 1; i <= kChopVoices; ++i) {
        const int c = (voiceIdx_ + i) % kChopVoices;
        if (!voices_[c].active) {
            next = c;
            break;
        }
        if (c != voiceIdx_ && voices_[c].env < quietest) {
            quietest = voices_[c].env;
            next = c;
        }
    }
    voiceIdx_ = next;
    ChopVoice &v = voices_[voiceIdx_];
    v.active = true;
    v.releasing = false;
    v.env = 0;
    v.attackInc = attackInc;
    v.pos = wrapd(start, (double)len_);
    v.remaining = gateFrames;
    v.releaseInc = 1.0f / (kChopRelease * sr_);
    v.left = left;
    sliceOut.store(s, std::memory_order_relaxed);
}

// `rate`: tape frames a frame the voices read at (the tape speed, or with KEEP PITCH just its direction and BRAKE's
// transport, so slices keep their pitch and stop at their slice's end, fading out to be silent there).
void Track::renderChop(float &l, float &r, float rate, bool keepPitch) {
    const double len = (double)len_;
    const float releaseFrames = kChopRelease * sr_;
    for (auto &v : voices_) {
        if (!v.active) continue;
        if (keepPitch) {
            if (v.left <= 0.0) {
                v.active = false;
                continue;
            }
            const double framesLeft = v.left / std::max(1e-3, std::fabs((double)rate));
            if (!v.releasing && framesLeft <= releaseFrames) {
                v.releasing = true;
                v.releaseInc = v.env / (float)std::max(1.0, framesLeft);
            }
            v.left -= std::fabs((double)rate);
        }
        if (!v.releasing) {
            v.env = std::min(1.0f, v.env + v.attackInc);
            if (--v.remaining <= 0) v.releasing = true;
        } else {
            v.env -= v.releaseInc;
            if (v.env <= 0) {
                v.active = false;
                continue;
            }
        }
        l += readHermite(bufL_.data(), len_, v.pos) * v.env;
        r += readHermite(bufR_.data(), len_, v.pos) * v.env;
        v.pos += rate;
        if (v.pos >= len) v.pos -= len;
        else if (v.pos < 0) v.pos += len;
    }
}

// ---------------------------------------------------------------- grain

void Track::spawnGrain(bool atHead) {
    Grain *g = nullptr;
    for (auto &c : grains_)
        if (!c.active) {
            g = &c;
            break;
        }
    if (!g) return;
    const double center = (double)eff_[SC_P_GRAIN_POS] * winLen_;
    const double offset = (double)rng_.bipolar() * 0.5 * eff_[SC_P_GRAIN_SPRAY] * winLen_;
    g->active = true;
    // Scrubbing: grains spawn around the finger (the tape head), wherever it is.
    g->pos = atHead ? wrapd(pos_ + offset, (double)len_) : wrapd(winStart_ + wrapd(center + offset, winLen_), (double)len_);
    // Pitch is relative to the tape: renderGrains multiplies by the live tape speed, so speed,
    // direction and brake all reach grains that are already sounding.
    g->ratio = std::exp2(eff_[SC_P_GRAIN_PITCH] / 12.0f);
    g->length = std::max(16, (int)(eff_[SC_P_GRAIN_SIZE] * 0.001f * sr_));
    g->age = 0;
    const float pan = rng_.bipolar() * eff_[SC_P_GRAIN_SPREAD];
    const float angle = (pan + 1.0f) * kPi * 0.25f;
    g->gainL = std::cos(angle) * 1.41421356f;
    g->gainR = std::sin(angle) * 1.41421356f;
    const uint32_t k = grainSpawns.load(std::memory_order_relaxed);
    spawnPosOut[k % SC_GRAIN_HISTORY].store((float)(g->pos / (double)len_), std::memory_order_relaxed);
    spawnSecondsOut[k % SC_GRAIN_HISTORY].store((float)g->length / sr_, std::memory_order_relaxed);
    grainSpawns.store(k + 1, std::memory_order_release);
}

void Track::renderGrains(float &l, float &r, float norm, float spd) {
    const double len = (double)len_;
    for (auto &g : grains_) {
        if (!g.active) continue;
        const float w = hann((float)g.age / (float)g.length) * norm;
        l += readHermite(bufL_.data(), len_, g.pos) * w * g.gainL;
        r += readHermite(bufR_.data(), len_, g.pos) * w * g.gainR;
        g.pos += g.ratio * spd;
        if (g.pos >= len) g.pos -= len;
        else if (g.pos < 0) g.pos += len;
        if (++g.age >= g.length) g.active = false;
    }
}

// ---------------------------------------------------------------- process

void Track::runInserts(float *sigL, float *sigR, int n) {
    // A new order can't crossfade (each effect has one state, so it can't run in both orders at
    // once): the chain's output ducks to silence over a few ms, the order swaps, the effects run a
    // moment in silence to flush the old order's audio out of their delay lines, and it fades back in.
    // A new filter type swaps the same way, starting the filter afresh.
    const int want = (int)base_[SC_P_FX_ORDER];
    const int wantType = (int)(base_[SC_P_FILTER_TYPE] + 0.5f);
    float duckTarget = want == orderCode_ && wantType == filterType_ ? 1.0f : 0.0f;
    if (duckTarget == 0.0f && duckGain_ <= 0.0f) {
        orderCode_ = want;
        decodeFxOrder(orderCode_, order_);
        if (wantType != filterType_) {
            filterType_ = wantType;
            resetFilterState();
        }
        duckTarget = 1.0f;
        duckHold_ = (int)(kOrderHoldSeconds * sr_);
    }
    for (int k = 0; k < SC_NUM_INSERTS; ++k) {
        switch (order_[k]) {
        case SC_FX_CRUSH: fxCrush(sigL, sigR, n); break;
        case SC_FX_RING: fxRing(sigL, sigR, n); break;
        case SC_FX_PITCH:
            pitch_.process(sigL, sigR, n, eff_[SC_P_PITCH_SHIFT], eff_[SC_P_PITCH_INTERVAL],
                           (int)base_[SC_P_PITCH_DIRECTION], eff_[SC_P_PITCH_DOUBLE], eff_[SC_P_PITCH_MIX]);
            break;
        case SC_FX_PHASER:
            phaser_.process(sigL, sigR, n, eff_[SC_P_PHASER_RATE], eff_[SC_P_PHASER_DEPTH],
                            eff_[SC_P_PHASER_FEEDBACK], eff_[SC_P_PHASER_MIX]);
            break;
        case SC_FX_CHORUS:
            chorus_.process(sigL, sigR, n, eff_[SC_P_CHORUS_RATE], eff_[SC_P_CHORUS_DEPTH], eff_[SC_P_CHORUS_MIX]);
            break;
        case SC_FX_FILTER: fxFilter(sigL, sigR, n); break;
        case SC_FX_COMP: fxComp(sigL, sigR, n); break;
        default: break;
        }
    }
    if (duckGain_ < 1.0f || duckTarget < 1.0f) {
        const float step = 1.0f / (kOrderDuckSeconds * sr_);
        for (int i = 0; i < n; ++i) {
            if (duckHold_ > 0)
                --duckHold_;
            else
                duckGain_ = duckTarget > duckGain_ ? std::min(duckTarget, duckGain_ + step) : std::max(duckTarget, duckGain_ - step);
            sigL[i] *= duckGain_;
            sigR[i] *= duckGain_;
        }
    }
}

void Track::fxComp(float *sigL, float *sigR, int n) {
    Compressor::Settings s;
    s.threshDb = eff_[SC_P_COMP_THRESH];
    s.ratio = eff_[SC_P_COMP_RATIO];
    s.attackMs = eff_[SC_P_COMP_ATTACK];
    s.releaseMs = eff_[SC_P_COMP_RELEASE];
    s.makeupDb = eff_[SC_P_COMP_MAKEUP];
    s.mix = eff_[SC_P_COMP_MIX];
    const int keyType = (int)base_[SC_P_COMP_KEY];
    float key[kBlock];
    const float *keyPtr = nullptr;
    // The clock's hits are followed whatever the key, so switching to it lands in step.
    const double q = (double)noteQuarters(SC_P_COMP_NOTE, base_[SC_P_COMP_NOTE]);
    const bool clockKey = keyType == SC_COMP_KEY_CLOCK;
    if (clockKey) {
        const int maxHit = clockRunning_ && clockQpf_ > 0 ? (int)(0.5 * q / clockQpf_) : 0;
        const int hitLen = std::min(maxHit, std::max((int)(0.005f * sr_), (int)(3.0f * s.attackMs * 0.001f * sr_)));
        for (int i = 0; i < n; ++i) {
            if (clockRunning_ && q > 0) {
                const double now = clockQ_ + clockQpf_ * i;
                if (std::floor(now / q) != std::floor(compPrevQ_ / q)) compHitLeft_ = hitLen;
                compPrevQ_ = now;
            }
            key[i] = compHitLeft_ > 0 ? 1.0f : 0.0f;
            if (compHitLeft_ > 0) --compHitLeft_;
        }
        keyPtr = key;
    } else if (keyType >= SC_COMP_KEY_TRACK1) {
        const int k = keyType - SC_COMP_KEY_TRACK1;
        const float level = keyLevels_ && k != self_ && k < SC_NUM_TRACKS ? keyLevels_[k] : 0.0f;
        for (int i = 0; i < n; ++i) key[i] = level;
        keyPtr = key;
    }
    if (!clockKey) {
        compHitLeft_ = 0;
        if (clockRunning_) compPrevQ_ = clockQ_ + clockQpf_ * (n - 1);
    }
    if (!clockRunning_) compPrevQ_ = -1.0;
    comp_.process(sigL, sigR, n, keyPtr, s);
    compReductionOut.store(comp_.reductionDb(), std::memory_order_relaxed);
}

void Track::fxCrush(float *sigL, float *sigR, int n) {
    // Bit depth + sample-and-hold, crossfaded with the dry signal by MIX.
    const float bits = eff_[SC_P_CRUSH_BITS];
    const bool quantize = bits < 15.95f;
    const float levels = std::exp2(bits - 1.0f); // steps per unit amplitude (1 bit = -1, 0, +1)
    const float invLevels = 1.0f / levels;
    const float holdInc = eff_[SC_P_CRUSH_RATE] / sr_;
    const bool hold = holdInc < 1.0f;
    const float mixTarget = eff_[SC_P_CRUSH_MIX];
    const bool silent = mixTarget <= 0.0f && crushMix_.cur <= 0.0f;
    if ((!quantize && !hold) || silent) {
        crushPhase_ = 1; // next hold starts on a fresh sample
        crushMix_.set(mixTarget);
        return;
    }
    crushMix_.target(mixTarget, n);
    for (int i = 0; i < n; ++i) {
        float x[2] = {sigL[i], sigR[i]};
        if (hold) {
            crushPhase_ += holdInc;
            if (crushPhase_ >= 1.0f) {
                crushPhase_ -= 1.0f;
                crushHeld_[0] = x[0];
                crushHeld_[1] = x[1];
            }
            x[0] = crushHeld_[0];
            x[1] = crushHeld_[1];
        }
        if (quantize) {
            for (float &v : x) v = std::round(clampf(v, -1.0f, 1.0f) * levels) * invLevels;
        }
        const float m = crushMix_.next();
        if (m >= 1.0f) {
            sigL[i] = x[0];
            sigR[i] = x[1];
        } else {
            sigL[i] += (x[0] - sigL[i]) * m;
            sigR[i] += (x[1] - sigR[i]) * m;
        }
    }
    if (mixTarget <= 0.0f && crushMix_.cur < 1e-6f) crushMix_.set(0); // ramp rounding: really off
}

void Track::fxRing(float *sigL, float *sigR, int n) {
    const float mixTarget = eff_[SC_P_RING_MIX];
    ringMix_.target(mixTarget, n);
    if (mixTarget <= 0.0f && ringMix_.cur <= 0.0f) {
        ringMix_.set(0);
        return;
    }
    const double inc = (double)eff_[SC_P_RING_FREQ] / (double)sr_;
    for (int i = 0; i < n; ++i) {
        const float mix = ringMix_.next();
        ringPhase_ += inc;
        if (ringPhase_ >= 1.0) ringPhase_ -= 1.0;
        const float carrier = std::sin(kTwoPi * (float)ringPhase_);
        const float g = 1.0f - mix + mix * carrier;
        sigL[i] *= g;
        sigR[i] *= g;
    }
    if (mixTarget <= 0.0f && ringMix_.cur < 1e-6f) ringMix_.set(0); // ramp rounding: really off
}

void Track::resetFilterState() {
    for (auto &f : lp_) f.reset();
    for (auto &f : hp_) f.reset();
    for (auto &c : comb_) std::fill(c.begin(), c.end(), 0.0f);
    combW_ = 0;
    combDelay_ = sr_ / combDelayHz(eff_[SC_P_FILTER]);
    combG_ = 0;
}

void Track::fxComb(float *sigL, float *sigR, int n) {
    // Feedback comb: y = x + g·y[n - D]. Peaks at multiples of sr/D for g > 0; for g < 0 at the odd
    // multiples of sr/2D (hollow, an octave down). FILTER's distance from centre sets D, its sign g's
    // (KEY snaps the pitch to a scale on ROOT); RESONANCE sets |g|. The wet signal is scaled by sqrt(1 - g²), which keeps broadband material at
    // about its own loudness while the peaks ring above it; a soft clip in the loop bounds the ringing.
    const float f = combSnap(eff_[SC_P_FILTER], (int)(base_[SC_P_FILTER_KEY] + 0.5f), (int)(base_[SC_P_FILTER_ROOT] + 0.5f));
    const float r = 1.0f - eff_[SC_P_RESONANCE];
    const float gTarget = (f < 0 ? -0.97f : 0.97f) * (1.0f - r * r);
    const float dMax = (float)combMask_ - 2.0f;
    const float dTarget = clampf(sr_ / combDelayHz(f), 2.0f, dMax);
    const float dStep = (dTarget - combDelay_) / (float)n;
    const float gStep = (gTarget - combG_) / (float)n;
    filterMix_.target(eff_[SC_P_FILTER_MIX], n);
    float *sig[2] = {sigL, sigR};
    for (int i = 0; i < n; ++i) {
        const float m = filterMix_.next();
        combDelay_ += dStep;
        combG_ += gStep;
        const float norm = std::sqrt(1.0f - combG_ * combG_);
        const float rp = (float)combW_ - combDelay_ + (float)(combMask_ + 1);
        const size_t i0 = (size_t)rp;
        const float fr = rp - (float)i0;
        for (int c = 0; c < 2; ++c) {
            const float *buf = comb_[c].data();
            const float a = buf[i0 & combMask_], b = buf[(i0 + 1) & combMask_];
            const float y = 2.0f * softSat(0.5f * (sig[c][i] + combG_ * (a + (b - a) * fr)));
            comb_[c][combW_] = y;
            const float wet = y * norm;
            sig[c][i] = m >= 1.0f ? wet : sig[c][i] + (wet - sig[c][i]) * m;
        }
        combW_ = (combW_ + 1) & combMask_;
    }
    combDelay_ = dTarget;
    combG_ = gTarget;
}

void Track::fxFilter(float *sigL, float *sigR, int n) {
    if (filterType_ == 1) {
        fxComb(sigL, sigR, n);
        return;
    }
    // DJ filter: LP below centre, HP above. Always runs, so its state is warm when MIX comes up.
    const float f = eff_[SC_P_FILTER];
    const float reso = eff_[SC_P_RESONANCE];
    const float q = 0.707f + reso * reso * 12.0f;
    const float lpHz = f < 0 ? 20000.0f * std::exp2(9.5f * f) : 20000.0f;
    const float hpHz = f > 0 ? 20.0f * std::exp2(9.0f * f) : 20.0f;
    for (int c = 0; c < 2; ++c) {
        lp_[c].set(lpHz, f < 0 ? q : 0.707f, sr_);
        hp_[c].set(hpHz, f > 0 ? q : 0.707f, sr_);
    }
    filterMix_.target(eff_[SC_P_FILTER_MIX], n);
    float *sig[2] = {sigL, sigR};
    for (int i = 0; i < n; ++i) {
        const float m = filterMix_.next();
        for (int c = 0; c < 2; ++c) {
            float lpo, hpo, tmp;
            lp_[c].process(sig[c][i], lpo, tmp);
            hp_[c].process(lpo, tmp, hpo);
            sig[c][i] = m >= 1.0f ? hpo : sig[c][i] + (hpo - sig[c][i]) * m;
        }
    }
}

void Track::process(const float *inL, const float *inR, const float *rsL, const float *rsR, const BusSet &bus, int n) {
    updateParams(n);
    const int mode = (int)base_[SC_P_MODE];
    const bool resample = base_[SC_P_REC_SOURCE] > 0.5f;
    const float *srcL = resample ? rsL : inL;
    const float *srcR = resample ? rsR : inR;

    float sigL[kBlock] = {}, sigR[kBlock] = {};

    if (status_ == SC_TRACK_RECORDING) {
        const int from = std::min(recSkip_, n);
        recSkip_ = 0;
        const size_t lat = (size_t)recLat_;
        const size_t end = recTarget_ > 0 ? recTarget_ : cap_;
        int i = from;
        for (; i < n && recIdx_ < end; ++i, ++recIdx_) {
            if (recIdx_ < lat) {
                preL_[recIdx_] = srcL[i];
                preR_[recIdx_] = srcR[i];
            } else {
                bufL_[recIdx_ - lat] = srcL[i];
                bufR_[recIdx_ - lat] = srcR[i];
            }
        }
        lengthOut.store(recIdx_, std::memory_order_relaxed);
        if (recIdx_ >= end) {
            // On its exact frame: the loop starts there, so it is n - i frames in when the next block starts.
            const bool stop = recTarget_ > 0 && recStopAfter_;
            finishTake(recIdx_, stop);
            if (!stop && status_ == SC_TRACK_PLAYING && len_ > 0) {
                seatHead((double)((size_t)(n - i) % len_));
                stretchRestart_ = true;
            }
        }
    } else if (len_ > 0) {
        // Transport (tape start/stop with brake time).
        const float target = playing_ ? 1.0f : 0.0f;
        const float brake = base_[SC_P_BRAKE];
        if (brake < 0.01f) {
            transport_ = target;
        } else {
            const float step = (float)n / (brake * sr_);
            transport_ = target > transport_ ? std::min(target, transport_ + step) : std::max(target, transport_ - step);
        }

        const float spd = eff_[SC_P_SPEED] * transport_;
        lastSpd_ = spd;

        // Scrub: the head jumps to the finger on touch, then follows it.
        const uint32_t seq = scrubSeq.load(std::memory_order_acquire);
        if (seq != scrubSeen_) { // new touch update
            scrubSeen_ = seq;
            scrubGoal_ = (double)scrubTarget.load(std::memory_order_relaxed) * ((double)len_ - 1.0);
            // The gesture's velocity estimate is noisy from event to event: average it, and let
            // the position loop take care of the lag that adds.
            const double vel = (double)scrubVelocity.load(std::memory_order_relaxed) * (double)len_ / sr_;
            scrubGoalVel_ = scrubbing_ ? scrubGoalVel_ + kScrubVelBlend * (vel - scrubGoalVel_) : vel;
            scrubSinceUpdate_ = 0;
        }
        const bool scrub = base_[SC_P_SCRUB] > 0.5f && scrubActive.load(std::memory_order_relaxed);
        if (scrub && !scrubbing_) {
            startTail(pos_, spd * dir_);
            dir_ = 1;
            pos_ = scrubGoal_;
            scrubMid_ = scrubVel_ = 0;
            gliding_ = false;
            lastTrigger_ = INT64_MIN;
            if (mode != SC_MODE_LOOP) scrubGain_ = 0; // the tape wasn't audible: don't pop it in
            chopTape_ = mode == SC_MODE_CHOP;
            for (auto &v : voices_) v.releasing = true; // Chop: hand over to the tape
        }
        if (!scrub && scrubbing_) { // released: the reel carries the hand's speed, then eases to tape speed
            gliding_ = true;
            glideVel_ = scrubVel_;
        }
        scrubbing_ = scrub;
        // Grains keep their own pitch and density while scrubbing, even on a stopped tape. KEEP PITCH: SPEED moves
        // only where they start, not their pitch (its direction still plays them backwards; BRAKE still bends them).
        const float grainSpd = base_[SC_P_KEEP_PITCH] > 0.5f
                                   ? (eff_[SC_P_SPEED] < 0.0f ? -1.0f : 1.0f) * (scrubbing_ ? 1.0f : transport_)
                                   : scrubbing_ ? eff_[SC_P_SPEED] : spd;
        const float grainRun = scrubbing_ ? 1.0f : transport_;
        const float scrubStep = 1.0f / (0.01f * sr_);

        const float gateTarget = scrubbing_ ? 1.0f : clampf(transport_ * 4.0f, 0.0f, 1.0f);
        const float gateStep = 1.0f / (0.005f * sr_);
        const float dubTarget = status_ == SC_TRACK_OVERDUBBING ? 1.0f : 0.0f;
        const float dubStep = 1.0f / (0.01f * sr_);
        const float feedback = base_[SC_P_DUB_FEEDBACK];

        // KEEP PITCH overdubs (see dubShifting_): decided as an overdub fades in. The fade is applied to the input
        // here, ahead of the shift; what comes out of it is written lookahead() frames (plus the input's round trip)
        // behind the head, where the head was when it was played.
        const int dubLag = dubShift_.lookahead();
        if (!dubShifting_ && dubTarget > 0.0f && dubGain_ <= 0.0f && base_[SC_P_KEEP_PITCH] > 0.5f) {
            dubShift_.startCold(1.0f);
            std::fill(dubGainHist_.begin(), dubGainHist_.end(), 0.0f);
            dubShifting_ = true;
            dubDrain_ = dubLag;
            lastWrite_ = -1;
        }
        float dubL[kBlock], dubR[kBlock], dubWas[kBlock];
        if (dubShifting_) {
            float gainedL[kBlock], gainedR[kBlock];
            for (int i = 0; i < n; ++i) {
                dubGain_ = dubTarget > dubGain_ ? std::min(dubTarget, dubGain_ + dubStep)
                                                : std::max(dubTarget, dubGain_ - dubStep);
                gainedL[i] = srcL[i] * dubGain_;
                gainedR[i] = srcR[i] * dubGain_;
                // The gain the frame now coming out of the shift was faded by (for the feedback).
                float &slot = dubGainHist_[(size_t)((histN_ + i) % dubLag)];
                dubWas[i] = slot;
                slot = dubGain_;
            }
            // Pitched up by |SPEED|: written at SPEED, it is then the tape's own pitch (BRAKE's slowing is left).
            const float up = std::clamp(std::fabs(eff_[SC_P_SPEED]), kKeepPitchMinTranspose, kKeepPitchMaxTranspose);
            dubShift_.process(gainedL, gainedR, dubL, dubR, n, up);
        }

        // Tempo sync: a grain every note value (grains a second as that comes to, for the grain level).
        const bool grainSync = base_[SC_P_GRAIN_SYNC] > 0.5f;
        const double noteQ = (double)noteQuarters(SC_P_GRAIN_NOTE, eff_[SC_P_GRAIN_NOTE]);
        const double noteSec = noteQ * 60.0 / std::max(1.0f, bpm_);
        const float density = grainSync ? (float)(1.0 / noteSec) : eff_[SC_P_GRAIN_DENSITY];
        const float grainNorm = 1.0f / std::sqrt(std::max(1.0f, density * eff_[SC_P_GRAIN_SIZE] * 0.001f));
        updateLoopBlock(mode, spd, n);
        // Head 2 reads while switched on (even at level 0, so the waveform can show it) and while fading out.
        const bool head2 = (mode == SC_MODE_LOOP && base_[SC_P_HEAD2] > 0.5f) || h2Level_.cur > 0.0f || h2Level_.step > 0.0f;
        if (!head2) h2Last_ = -1; // nothing to crossfade from when it comes back

        // KEEP PITCH (Loop mode): heard while the tape runs under its own power (not scrubbed or gliding back from
        // it) and SPEED isn't next to standstill; restarted whenever the head's path ahead changed all at once.
        const float speed = eff_[SC_P_SPEED];
        const bool stretchWanted = mode == SC_MODE_LOOP && base_[SC_P_KEEP_PITCH] > 0.5f && !scrubbing_ && !gliding_ &&
                                   std::fabs(speed) >= kKeepPitchMinSpeed && (playing_ || transport_ > 0.0f);
        if (playing_ != lastPlaying_ || bounce_ != lastBounce_) stretchRestart_ = true; // PLAY / PAUSE / STOP, BOUNCE
        lastPlaying_ = playing_;
        lastBounce_ = bounce_;
        const int lookahead = stretch_.lookahead();
        double travel = 0;
        float transportThen = transport_;
        if (stretchWanted || stretchMix_ > 0.0f) {
            // The ghost's path is projected at SPEED, slewed so that it never moves more than kGhostSlew faster or
            // slower than the head (an LFO on SPEED would otherwise race it back and forth over the lookahead). A
            // change too sudden to follow that way (a knob set at once) restarts the stretcher on the new path.
            if (stretchRestart_ || !stretchOn_ || std::fabs(speed - ghostSpeed_) * (float)lookahead > kGhostMaxStep) {
                ghostSpeed_ = speed;
                stretchRestart_ = true;
            } else {
                const float slew = kGhostSlew * std::fabs(ghostSpeed_) * (float)n / (float)lookahead;
                ghostSpeed_ += std::clamp(speed - ghostSpeed_, -slew, slew);
            }
            travel = plannedTravel(lookahead, ghostSpeed_, &transportThen);
        }
        // The tape at SPEED sounds SPEED times higher: transposed back by as much.
        const float transpose = std::clamp(1.0f / std::max(std::fabs(ghostSpeed_), 1e-3f), kKeepPitchMinTranspose,
                                           kKeepPitchMaxTranspose);
        if (stretchWanted && (stretchRestart_ || !stretchOn_) && (!stretchBudget_ || *stretchBudget_ > 0)) {
            if (stretchBudget_) --*stretchBudget_;
            restartStretch(speed, travel, transpose);
            if (!stretchOn_ && outGate_ <= 0.0f) stretchMix_ = 1.0f; // nothing heard yet: no fade from the plain read
            stretchOn_ = true;
        }
        if (!stretchWanted && stretchMix_ <= 0.0f) {
            stretchOn_ = false;
            stretchRestart_ = true; // its input stops here: it starts over when next heard
        }
        const bool stretching = stretchOn_ && mode == SC_MODE_LOOP;
        const double travelFrom = ghostTravel_;
        // KEEP PITCH in Chop: slices at their own pitch (renderChop); not while scrubbing, which plays the tape.
        const bool chopKeepPitch = mode == SC_MODE_CHOP && base_[SC_P_KEEP_PITCH] > 0.5f && !scrubbing_;
        float dryL[kBlock], dryR[kBlock], aheadL[kBlock], aheadR[kBlock], gainAt[kBlock];

        for (int i = 0; i < n; ++i) {
            float l = 0, r = 0;
            const double wobble = (double)wobble_.next();
            h2Level_.next(); // readHead2 reads .cur
            // Head velocity this sample (BOUNCE flips it; scrub and the release glide set their own).
            const double v = scrubbing_ ? scrubVel_ : gliding_ ? glideVel_ : (double)spd * dir_;
            const double tapeVel = scrubbing_ || gliding_ ? v : (double)spd; // (dir_ is 1 then)
            // Loop plays the tape; Chop does too while scrubbing (and while that fades out).
            if (mode == SC_MODE_LOOP || (mode == SC_MODE_CHOP && chopTape_)) {
                readTape(l, r, pos_, wobble);
                if (head2) readHead2(l, r, wobble, tapeVel);
                const float gt = scrubbing_ ? std::min(1.0f, (float)std::fabs(scrubVel_) * kScrubSilence)
                                            : mode == SC_MODE_LOOP ? 1.0f : 0.0f;
                scrubGain_ = gt > scrubGain_ ? std::min(gt, scrubGain_ + scrubStep) : std::max(gt, scrubGain_ - scrubStep);
                if (stretching) {
                    // Mixed with the stretched read after this loop (then hiss, scrub gain and gate, as below).
                    dryL[i] = l;
                    dryR[i] = r;
                    const double d = travelFrom + (travel - travelFrom) * (double)(i + 1) / (double)n;
                    readGhost(aheadL[i], aheadR[i], d, wobble, v);
                    l = r = 0;
                } else {
                    if (mode == SC_MODE_LOOP) applyHiss(l, r);
                    l *= scrubGain_;
                    r *= scrubGain_;
                }
                if (!scrubbing_ && scrubGain_ <= 0.0f) chopTape_ = false;
            }

            posHist_[(size_t)(histN_ % (int64_t)posHist_.size())] = pos_;
            if (dubShifting_) {
                if (dubWas[i] > 0.0f) {
                    const int64_t back = std::min<int64_t>(histN_, (int64_t)inLatency_ + dubLag);
                    writeTape(posHist_[(size_t)((histN_ - back) % (int64_t)posHist_.size())], dubL[i], dubR[i],
                              1.0f - dubWas[i] * (1.0f - feedback));
                } else {
                    lastWrite_ = -1;
                }
                // Done once the fade out has come all the way through the shift.
                if (dubGain_ <= 0.0f && dubWas[i] <= 0.0f && --dubDrain_ <= 0) dubShifting_ = false;
                else if (dubGain_ > 0.0f) dubDrain_ = dubLag;
            } else {
                dubGain_ = dubTarget > dubGain_ ? std::min(dubTarget, dubGain_ + dubStep)
                                                : std::max(dubTarget, dubGain_ - dubStep);
                if (dubGain_ > 0.0f) writeOverdub(srcL[i], srcR[i], feedback);
                else lastWrite_ = -1;
            }
            ++histN_;

            stepWindow();
            if (scrubbing_) {
                scrubHead();
            } else if (gliding_) {
                glideVel_ += ((double)spd - glideVel_) * glideCoeff_;
                if (std::fabs(glideVel_ - (double)spd) < 1e-4) gliding_ = false;
                advanceHead((float)glideVel_);
            } else {
                advanceHead((float)v);
            }

            if (mode == SC_MODE_CHOP) {
                if (!scrubbing_) checkSliceTrigger(spd);
                if (chopKeepPitch) renderChop(l, r, (eff_[SC_P_SPEED] < 0.0f ? -1.0f : 1.0f) * transport_, true);
                else renderChop(l, r, spd, false);
            } else if (mode == SC_MODE_GRAIN) {
                if (grainSync && clockRunning_) {
                    // On the grid: a grain as the clock crosses each note (while the tape moves, or is scrubbed).
                    const double q = clockQ_ + clockQpf_ * i;
                    if (std::floor(q / noteQ) != std::floor(grainPrevQ_ / noteQ) && grainRun > 0.05f)
                        spawnGrain(scrubbing_);
                    grainPrevQ_ = q;
                } else {
                    grainAccum_ += (double)density * grainRun / sr_;
                    while (grainAccum_ >= 1.0) {
                        grainAccum_ -= 1.0;
                        spawnGrain(scrubbing_);
                    }
                }
                renderGrains(l, r, grainNorm, grainSpd);
            }

            outGate_ = gateTarget > outGate_ ? std::min(gateTarget, outGate_ + gateStep) : std::max(gateTarget, outGate_ - gateStep);
            sigL[i] = l * outGate_;
            sigR[i] = r * outGate_;
            gainAt[i] = scrubGain_ * outGate_;
        }
        if (stretching) {
            // The ghost's read, pitch-corrected (BRAKE's ramp, wow and flutter were read into it and stay).
            float wetL[kBlock], wetR[kBlock];
            // This block's read moved at the head's speed plus the change in how far ahead the ghost is; it is heard
            // as the head plays it, at transportThen. Read in now, it is transposed as the stretcher takes it in.
            const double vel = (double)spd + (travel - travelFrom) / (double)n;
            const float ratio = std::fabs(vel) > 1e-3 ? transportThen / (float)std::fabs(vel) : transpose;
            ghostRatio_[(size_t)ghostRatioAt_] = std::clamp(ratio, kKeepPitchMinTranspose, kKeepPitchMaxTranspose);
            ghostRatioAt_ = (ghostRatioAt_ + 1) % (int)ghostRatio_.size(); // now the oldest: read input-latency ago
            stretch_.process(aheadL, aheadR, wetL, wetR, n, ghostRatio_[(size_t)ghostRatioAt_]);
            ghostTravel_ = travel;
            const float mixTarget = stretchWanted ? 1.0f : 0.0f;
            const float mixStep = 1.0f / (float)TapeStretch::kFade;
            for (int i = 0; i < n; ++i) {
                stretchMix_ = mixTarget > stretchMix_ ? std::min(mixTarget, stretchMix_ + mixStep)
                                                      : std::max(mixTarget, stretchMix_ - mixStep);
                float l = dryL[i] + (wetL[i] - dryL[i]) * stretchMix_;
                float r = dryR[i] + (wetR[i] - dryR[i]) * stretchMix_;
                applyHiss(l, r);
                sigL[i] = l * gainAt[i];
                sigR[i] = r * gainAt[i];
            }
        } else {
            stretchMix_ = 0;
        }
        if (clockRunning_) grainPrevQ_ = clockQ_ + clockQpf_ * (n - 1); // (in any mode: switching to sync lands on the grid)
        if (scrubbing_) lastSpd_ = (float)scrubVel_;
        if (!playing_ && transport_ <= 0.0f && status_ != SC_TRACK_STOPPED) status_ = SC_TRACK_STOPPED;
        if (scrubbing_) rewindPending_ = false; // the hand has the tape now
        if (rewindPending_ && transport_ <= 0.0f) rewind();
    }

    // ---- the level SC_ENV_LEVEL envelopes listen to: a peak follower on the source (before the inserts, so an
    // envelope on an effect or the level doesn't change what it hears), released over ~50 ms so a low note's cycles
    // don't read as separate hits.
    {
        float peak = 0;
        for (int i = 0; i < n; ++i) peak = std::max(peak, std::max(std::fabs(sigL[i]), std::fabs(sigR[i])));
        const float release = std::exp(-(float)n / (0.05f * sr_));
        envLevel_ = std::max(peak, envLevel_ * release);
    }

    // ---- insert fx, in the track's chosen order (SC_P_FX_ORDER)
    runInserts(sigL, sigR, n);

    // ---- drive → EQ → level/pan → buses
    const float drive = eff_[SC_P_DRIVE];
    if (drive > 0.001f) {
        const float driveGain = 1.0f + drive * drive * 24.0f;
        const float driveNorm = 1.0f / std::tanh(driveGain);
        for (int i = 0; i < n; ++i) {
            sigL[i] = std::tanh(sigL[i] * driveGain) * driveNorm;
            sigR[i] = std::tanh(sigR[i] * driveGain) * driveNorm;
        }
    }
    const uint32_t eqW = eqScopeWrite.load(std::memory_order_relaxed);
    for (int i = 0; i < n; ++i)
        eqPre[(eqW + (uint32_t)i) % SC_SCOPE_SAMPLES].store(0.5f * (sigL[i] + sigR[i]), std::memory_order_relaxed);
    eq_.process(sigL, sigR, n, eqSettings(eff_), base_[SC_P_EQ_ON] > 0.5f);
    for (int i = 0; i < n; ++i)
        eqPost[(eqW + (uint32_t)i) % SC_SCOPE_SAMPLES].store(0.5f * (sigL[i] + sigR[i]), std::memory_order_relaxed);
    eqScopeWrite.store(eqW + (uint32_t)n, std::memory_order_release);
    const float level = eff_[SC_P_LEVEL];
    const float amp = level * level;
    const float pan = eff_[SC_P_PAN];
    gainL_.target(amp * std::min(1.0f, 1.0f - pan), n);
    gainR_.target(amp * std::min(1.0f, 1.0f + pan), n);
    sendDelay_.target(eff_[SC_P_SEND_DELAY], n);
    sendReverb_.target(eff_[SC_P_SEND_REVERB], n);
    const float muteTarget = audible ? 1.0f : 0.0f;
    const float muteStep = 1.0f / (0.005f * sr_);

    float blockPeak = 0;
    const uint32_t scopeW = scopeWrite.load(std::memory_order_relaxed);
    for (int i = 0; i < n; ++i) {
        const float x[2] = {sigL[i], sigR[i]};
        muteGain_ = muteTarget > muteGain_ ? std::min(muteTarget, muteGain_ + muteStep)
                                           : std::max(muteTarget, muteGain_ - muteStep);
        const float l = x[0] * gainL_.next() * muteGain_;
        const float r = x[1] * gainR_.next() * muteGain_;
        const float sd = sendDelay_.next(), sv = sendReverb_.next();
        bus.dryL[i] += l;
        bus.dryR[i] += r;
        bus.delayL[i] += l * sd;
        bus.delayR[i] += r * sd;
        bus.reverbL[i] += l * sv;
        bus.reverbR[i] += r * sv;
        blockPeak = std::max(blockPeak, std::max(std::fabs(l), std::fabs(r)));
        scope[(scopeW + (uint32_t)i) % SC_SCOPE_SAMPLES].store(0.5f * (l + r), std::memory_order_relaxed);
    }
    scopeWrite.store(scopeW + (uint32_t)n, std::memory_order_release);

    // ---- telemetry
    blockPeak_ = blockPeak;
    peakHold_ = std::max(blockPeak, peakHold_ * std::exp(-(float)n / (0.3f * sr_)));
    peakOut.store(peakHold_, std::memory_order_relaxed);
    statusOut.store(status_, std::memory_order_relaxed);
    pausedOut.store(paused_ && status_ == SC_TRACK_STOPPED, std::memory_order_relaxed);
    modeOut.store(mode, std::memory_order_relaxed);
    numSlicesOut.store(std::max(1, (int)eff_[SC_P_SLICES]), std::memory_order_relaxed);
    if (len_ > 0) {
        const double len = (double)len_;
        playheadOut.store((float)(pos_ / len), std::memory_order_relaxed);
        const ChopVoice &cv = voices_[voiceIdx_];
        chopPlayheadOut.store(mode == SC_MODE_CHOP && cv.active ? (float)(cv.pos / len) : -1.0f,
                              std::memory_order_relaxed);
        const bool h2Shown = mode == SC_MODE_LOOP && base_[SC_P_HEAD2] > 0.5f && h2Last_ >= 0;
        head2PlayheadOut.store(h2Shown ? (float)(wrapd(h2Last_, len) / len) : -1.0f, std::memory_order_relaxed);
        const double center = scrubbing_ ? pos_ : winStart_ + (double)eff_[SC_P_GRAIN_POS] * winLen_;
        grainCenterOut.store((float)(wrapd(center, len) / len), std::memory_order_relaxed);
        loopStartOut.store((float)(winStart_ / len), std::memory_order_relaxed);
        loopLengthOut.store((float)(winLen_ / len), std::memory_order_relaxed);
    }
    int gc = 0;
    if (mode == SC_MODE_GRAIN && len_ > 0) {
        for (auto &g : grains_)
            if (g.active) grainPosOut[gc++].store((float)(g.pos / (double)len_), std::memory_order_relaxed);
    }
    grainCountOut.store(gc, std::memory_order_relaxed);
}

} // namespace sc
