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

void InsertChain::fxFilter(float *sigL, float *sigR, int n) {
    if (filterType_ == SC_FILTER_COMB) {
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

} // namespace sc
