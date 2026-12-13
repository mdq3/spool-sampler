#pragma once

#include "DSP.hpp"

#include <vector>

namespace sc {

/// Stereo ping-pong delay with tape-style time glide, filtered & saturated feedback.
/// Width blends the routing: at 1 the input enters the left line only and each line feeds the other, so
/// repeats bounce left/right; at 0 both lines get the input and feed themselves, so repeats sit centred.
/// Reverse mode swaps the fixed tap for two read heads that each play the last delay-time chunk backwards,
/// half a chunk apart and Hann-windowed so they sum to unity. The heads sit inside the feedback loop, so
/// repeats alternate reversed / forward like a classic reverse delay.
class PingPongDelay {
public:
    void prepare(float sr);
    void process(const float *inL, const float *inR, float *outL, float *outR, int n, float timeMs, float feedback,
                 float tone, bool reverse, float width);

private:
    float read(const std::vector<float> &buf, float delay) const;
    std::vector<float> l_, r_;
    size_t size_ = 0, mask_ = 0, w_ = 0;
    float sr_ = 48000, cur_ = 0, lpL_ = 0, lpR_ = 0, width_ = 1;
    // Reverse heads: a shared phase (head B runs half a cycle after head A); each head latches its chunk
    // length when its phase wraps. revMix_ crossfades between the forward tap and the reverse heads.
    float revPhase_ = 0, revLen_[2] = {}, revMix_ = 0;
};

/// Pitch shifter (+1 octave) using two crossfaded sweeping delay taps.
class OctaveShifter {
public:
    void prepare(float sr);
    float process(float x);

private:
    float read(float delay) const;
    std::vector<float> buf_;
    size_t mask_ = 0, w_ = 0;
    float window_ = 2048, phase_ = 0;
};

/// Stereo chorus: one modulated delay tap per channel, the two LFOs a quarter cycle apart.
/// In place. mix is a wet/dry crossfade (0.5 = classic chorus, 1 = vibrato); at 0 the signal is
/// left untouched once the mix ramp has settled.
class Chorus {
public:
    void prepare(float sr);
    void reset();
    void process(float *l, float *r, int n, float rateHz, float depth, float mix);

private:
    float read(const std::vector<float> &buf, float delay) const;
    std::vector<float> l_, r_;
    size_t mask_ = 0, w_ = 0;
    float sr_ = 48000;
    double phase_ = 0;
    float delay_[2] = {}; // current tap delays in samples, ramped toward a per-block target
    Ramp mix_;
};

/// Stereo pitch shifter with a doubler voice. Each voice reads the input through a delay line with two taps
/// whose delay sweeps at (1 - ratio) samples per sample, half a sweep apart and Hann-windowed so they sum to
/// unity: the windows hide each tap's jump back. The main voice is `semis` away from the input (at 0 it is the
/// input itself, with no delay). The doubler voices sit `interval` semitones above and/or below the main voice
/// (`direction`: 0 = above, 1 = below, 2 = both), detuned a few cents apart on L and R for width (more at a
/// unison interval: the classic doubled-voice thickening; the two unison voices detune opposite ways).
/// In place. mix is a wet/dry crossfade; at 0 the signal is untouched once the mix ramp has settled.
class PitchShifter {
public:
    void prepare(float sr);
    void reset();
    void process(float *l, float *r, int n, float semis, float interval, int direction, float doubleLevel,
                 float mix);

private:
    float read(const std::vector<float> &buf, float delay) const;
    /// The two-tap read of one voice at `phase` (advanced by the caller).
    float voice(const std::vector<float> &buf, float phase) const;
    std::vector<float> l_, r_;
    size_t mask_ = 0, w_ = 0;
    float sr_ = 48000, window_ = 2160;
    float mainPhase_ = 0;
    float dblPhase_[2][2] = {}; // [up, down][L, R]
    float shifted_ = 0; // 0 = main voice is the dry input, 1 = pitched (crossfades when SHIFT leaves/reaches 0)
    Ramp mix_, dbl_[2]; // doubler levels, up and down: a change of direction fades voices in and out
};

/// Stereo phaser: a chain of first-order allpasses swept by an LFO (L/R a quarter cycle apart),
/// with feedback around the chain. In place. mix 0 = untouched … 1 = dry + wet summed equally
/// (deepest notches).
class Phaser {
public:
    void prepare(float sr);
    void reset();
    void process(float *l, float *r, int n, float rateHz, float depth, float feedback, float mix);

private:
    static constexpr int kStages = 8;
    float coeffAt(double phase, float depth) const;
    float state_[2][kStages] = {};
    float fbSig_[2] = {}, coeff_[2] = {};
    float sr_ = 48000;
    double phase_ = 0;
    bool active_ = false;
    Ramp mix_;
};

/// 8-line feedback delay network reverb with input diffusion, modulation and shimmer feedback.
class Reverb {
public:
    void prepare(float sr);
    void process(const float *inL, const float *inR, float *outL, float *outR, int n, float decaySeconds,
                 float damping, float shimmer);

private:
    static constexpr int N = 8;
    struct Line {
        std::vector<float> buf;
        size_t mask = 0, w = 0;
        float delay = 0, lp = 0;
    };
    struct Allpass {
        std::vector<float> buf;
        size_t idx = 0;
        float g = 0.65f;
        float process(float x) {
            const float v = buf[idx];
            const float in = x + g * v;
            buf[idx] = in;
            if (++idx >= buf.size()) idx = 0;
            return v - g * in;
        }
    };
    Line lines_[N];
    Allpass apL_[2], apR_[2];
    float modPhase_[4] = {};
    float sr_ = 48000;
    OctaveShifter shifter_;
    float shimmerSignal_ = 0, shimmerLp_ = 0;
};

} // namespace sc
