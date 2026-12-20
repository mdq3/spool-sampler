#pragma once

#include "DSP.hpp"
#include "Effects.hpp"
#include "sampler_core.h"

#include <cstdint>

namespace sc {

/// A track's insert effects, run in place in the order SC_P_FX_ORDER sets: bitcrush, ring mod, pitch shifter,
/// phaser, chorus, filter (DJ or comb, SC_P_FILTER_TYPE), compressor and distortion. Each ramps its own MIX (an insert switched
/// off arrives at MIX 0: see Track::bypassOffInserts), so switching is click-free. A new order or filter type can't
/// crossfade (each effect has one state): the chain ducks to silence, swaps, flushes and fades back in.
/// Audio thread, except `prepare`.
class InsertChain {
public:
    /// The clock as the track sees it this block (Track::setClock), for the compressor's clock key.
    struct Clock {
        bool running = false;
        double quarters = 0, quartersPerFrame = 0;
    };

    /// Allocates. `base` / `eff`: the track's params as set and as modulated, for the starting state.
    void prepare(float sr, const float *base, const float *eff);
    /// The compressor's track keys: every track's output peak over its last block (the engine's array,
    /// SC_NUM_TRACKS long), and which of them is this track's own.
    void setKeyLevels(const float *levels, int self) {
        keyLevels_ = levels;
        self_ = self;
    }
    /// The clock (re)started at 0: the compressor's clock key starts with a hit on its first frame.
    void clockRestarted() { compPrevQ_ = -1.0; }
    /// In place, n <= kBlock. `base` / `eff`: the track's params as set and as modulated this block.
    void process(float *sigL, float *sigR, int n, const float *base, const float *eff, const Clock &clock);
    /// The compressor's gain reduction now, dB >= 0.
    float compReductionDb() const { return comp_.reductionDb(); }

private:
    void fxCrush(float *sigL, float *sigR, int n);
    void fxRing(float *sigL, float *sigR, int n);
    void fxFilter(float *sigL, float *sigR, int n);
    void fxComp(float *sigL, float *sigR, int n);
    void fxComb(float *sigL, float *sigR, int n);
    void fxFormant(float *sigL, float *sigR, int n);
    void resetFilterState();

    float sr_ = 48000;
    // This block's params and clock (process).
    const float *base_ = nullptr, *eff_ = nullptr;
    bool clockRunning_ = false;
    double clockQ_ = 0, clockQpf_ = 0;

    float crushPhase_ = 1, crushHeld_[2] = {};
    double ringPhase_ = 0;
    Ramp ringMix_, crushMix_, filterMix_;
    // chain order as applied (SC_P_FX_ORDER), and the duck that hides a change of order
    int32_t order_[SC_NUM_INSERTS] = {SC_FX_CRUSH, SC_FX_RING, SC_FX_PITCH, SC_FX_PHASER, SC_FX_CHORUS, SC_FX_FILTER, SC_FX_COMP, SC_FX_DIST};
    int orderCode_ = 0;
    float duckGain_ = 1;
    int duckHold_ = 0; // samples left at silence after a swap
    static constexpr float kOrderDuckSeconds = 0.004f;
    // Longer than the longest delay tap of any insert (the pitch shifter's, 45 ms): every delay line
    // holds only new-order audio by the time the sound returns, so reading across the old/new boundary
    // can't step.
    static constexpr float kOrderHoldSeconds = 0.048f;
    PitchShifter pitch_;
    Phaser phaser_;
    Chorus chorus_;
    Compressor comp_;
    Distortion dist_;
    // Its keys: the other tracks' output peaks (setKeyLevels), and the clock's hits (SC_COMP_KEY_CLOCK): the clock's
    // position at the last frame (quarters, -1: just started) and frames left of the hit sounding.
    const float *keyLevels_ = nullptr;
    int self_ = -1;
    double compPrevQ_ = -1.0;
    int compHitLeft_ = 0;

    SVF lp_[2], hp_[2];
    // formant filter: three band passes per channel, and each one's gain (ramped across each block)
    static constexpr int kFormants = 3;
    SVF formant_[2][kFormants];
    float formantGain_[kFormants] = {};
    static constexpr float kFormantLoudness = 2.25f, kFormantMaxMakeup = 10.0f; // tuned in FormantFilterTests
    // filter type as applied (SC_P_FILTER_TYPE); a change ducks the chain like a change of order
    int filterType_ = SC_FILTER_DJ;
    // comb filter: one feedback delay line per channel (a power of two long, for the lowest comb pitch)
    DelayLine comb_[2];
    float combDelay_ = 0, combG_ = 0; // delay in samples and feedback, ramped across each block
};

} // namespace sc
