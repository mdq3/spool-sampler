#include "InsertChain.hpp"

#include "Params.hpp"

#include <algorithm>
#include <cmath>

namespace sc {

void InsertChain::prepare(float sr, const float *base, const float *eff) {
    sr_ = sr;
    base_ = base;
    eff_ = eff;
    for (auto &c : comb_) c.prepare((size_t)(sr_ / kCombLowHz) + 4);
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
    dist_.prepare(sr_);
    compPrevQ_ = -1.0;
    compHitLeft_ = 0;
    pitch_.prepare(sr_);
}

void InsertChain::process(float *sigL, float *sigR, int n, const float *base, const float *eff, const Clock &clock) {
    base_ = base;
    eff_ = eff;
    clockRunning_ = clock.running;
    clockQ_ = clock.quarters;
    clockQpf_ = clock.quartersPerFrame;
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
        case SC_FX_DIST:
            dist_.process(sigL, sigR, n,
                          Distortion::Settings{(int)(base_[SC_P_DIST_TYPE] + 0.5f), eff_[SC_P_DIST_DRIVE],
                                               eff_[SC_P_DIST_BIAS], eff_[SC_P_DIST_MIX]});
            break;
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

void InsertChain::fxComp(float *sigL, float *sigR, int n) {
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
}

void InsertChain::fxCrush(float *sigL, float *sigR, int n) {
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

void InsertChain::fxRing(float *sigL, float *sigR, int n) {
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

void InsertChain::resetFilterState() {
    for (auto &f : lp_) f.reset();
    for (auto &f : hp_) f.reset();
    for (auto &c : comb_) c.clear();
    for (auto &ch : formant_)
        for (auto &f : ch) f.reset();
    for (float &g : formantGain_) g = 0;
    combDelay_ = sr_ / combDelayHz(eff_[SC_P_FILTER]);
    combG_ = 0;
}

void InsertChain::fxComb(float *sigL, float *sigR, int n) {
    // Feedback comb: y = x + g·y[n - D]. Peaks at multiples of sr/D for g > 0; for g < 0 at the odd
    // multiples of sr/2D (hollow, an octave down). FILTER's distance from centre sets D, its sign g's
    // (KEY snaps the pitch to a scale on ROOT); RESONANCE sets |g|. The wet signal is scaled by sqrt(1 - g²), which keeps broadband material at
    // about its own loudness while the peaks ring above it; a soft clip in the loop bounds the ringing.
    const float f = combSnap(eff_[SC_P_FILTER], (int)(base_[SC_P_FILTER_KEY] + 0.5f), (int)(base_[SC_P_FILTER_ROOT] + 0.5f));
    const float r = 1.0f - eff_[SC_P_RESONANCE];
    const float gTarget = (f < 0 ? -0.97f : 0.97f) * (1.0f - r * r);
    const float dMax = (float)comb_[0].size() - 3.0f;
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
        for (int c = 0; c < 2; ++c) {
            const float y = 2.0f * softSat(0.5f * (sig[c][i] + combG_ * comb_[c].read(combDelay_)));
            comb_[c].write(y);
            comb_[c].advance();
            const float wet = y * norm;
            sig[c][i] = m >= 1.0f ? wet : sig[c][i] + (wet - sig[c][i]) * m;
        }
    }
    combDelay_ = dTarget;
    combG_ = gTarget;
}

namespace {
/// A vowel's first three formants (a tenor's): centre frequencies (Hz), levels (dB) and bandwidths (Hz).
struct Vowel {
    float hz[3], db[3], bw[3];
};
/// In FILTER's order, -1 … 1: U, O, A (centre), E, I.
constexpr Vowel kVowels[] = {
    {{350, 600, 2700}, {0, -20, -17}, {40, 60, 100}},  // U
    {{400, 800, 2600}, {0, -10, -12}, {40, 80, 100}},  // O
    {{650, 1080, 2650}, {0, -6, -7}, {80, 90, 120}},   // A
    {{400, 1700, 2600}, {0, -14, -12}, {70, 80, 100}}, // E
    {{290, 1870, 2800}, {0, -15, -18}, {40, 90, 100}}, // I
};
constexpr int kVowelCount = sizeof(kVowels) / sizeof(kVowels[0]);
} // namespace

void InsertChain::fxFormant(float *sigL, float *sigR, int n) {
    // Three band passes in parallel, at a blend of the two vowels either side of FILTER's position. SIZE moves them all
    // together (bandwidths too, so their shapes hold); RESONANCE narrows them, from 2.8x a voice's bandwidths to a
    // third of them. The sum is made up towards the input's loudness: a band pass of Q passes about 1/Q of a broad
    // spectrum, so the gain is kFormantLoudness/sqrt(sum of each formant's g²/Q), capped at
    // kFormantMaxMakeup (+20 dB: a lone tone right on a sharp formant still rings out, as on the DJ filter's resonance).
    const float pos = (clampf(eff_[SC_P_FILTER], -1.0f, 1.0f) + 1.0f) * 0.5f * (float)(kVowelCount - 1);
    const int v0 = std::min((int)pos, kVowelCount - 2);
    const float t = pos - (float)v0;
    const Vowel &a = kVowels[v0], &b = kVowels[v0 + 1];
    const float size = std::exp2(-0.75f * clampf(eff_[SC_P_FILTER_SIZE], -1.0f, 1.0f));
    const float narrow = std::exp2((0.5f - eff_[SC_P_RESONANCE]) * 3.0f);
    float gain[kFormants], power = 0;
    for (int k = 0; k < kFormants; ++k) {
        const float hz = std::exp(std::log(a.hz[k]) + (std::log(b.hz[k]) - std::log(a.hz[k])) * t) * size;
        const float bw = (a.bw[k] + (b.bw[k] - a.bw[k]) * t) * size * narrow;
        const float q = clampf(hz / bw, 0.5f, 40.0f);
        for (auto &ch : formant_) ch[k].set(hz, q, sr_);
        gain[k] = std::pow(10.0f, (a.db[k] + (b.db[k] - a.db[k]) * t) / 20.0f);
        power += gain[k] * gain[k] / q;
    }
    const float makeup = std::min(kFormantMaxMakeup, kFormantLoudness / std::sqrt(power));
    float step[kFormants];
    for (int k = 0; k < kFormants; ++k) {
        gain[k] *= makeup;
        step[k] = (gain[k] - formantGain_[k]) / (float)n;
    }
    filterMix_.target(eff_[SC_P_FILTER_MIX], n);
    float *sig[2] = {sigL, sigR};
    for (int i = 0; i < n; ++i) {
        const float m = filterMix_.next();
        for (int k = 0; k < kFormants; ++k) formantGain_[k] += step[k];
        for (int c = 0; c < 2; ++c) {
            float wet = 0;
            for (int k = 0; k < kFormants; ++k) wet += formantGain_[k] * formant_[c][k].band(sig[c][i]);
            sig[c][i] = m >= 1.0f ? wet : sig[c][i] + (wet - sig[c][i]) * m;
        }
    }
    for (int k = 0; k < kFormants; ++k) formantGain_[k] = gain[k];
}

void InsertChain::fxFilter(float *sigL, float *sigR, int n) {
    if (filterType_ == SC_FILTER_COMB) {
        fxComb(sigL, sigR, n);
        return;
    }
    if (filterType_ == SC_FILTER_FORMANT) {
        fxFormant(sigL, sigR, n);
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

} // namespace sc
