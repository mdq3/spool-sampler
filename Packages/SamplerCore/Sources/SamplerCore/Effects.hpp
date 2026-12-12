#pragma once

#include "DSP.hpp"

#include <vector>

namespace sc {

/// Stereo ping-pong delay with tape-style time glide, filtered & saturated feedback.
class PingPongDelay {
public:
    void prepare(float sr);
    void process(const float *inL, const float *inR, float *outL, float *outR, int n, float timeMs, float feedback,
                 float tone);

private:
    float read(const std::vector<float> &buf, float delay) const;
    std::vector<float> l_, r_;
    size_t size_ = 0, mask_ = 0, w_ = 0;
    float sr_ = 48000, cur_ = 0, lpL_ = 0, lpR_ = 0;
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

/// Captures the recent dry mix; when engaged loops it as an endless granular hold.
class Freeze {
public:
    void prepare(float sr);
    void process(const float *inL, const float *inR, float *outL, float *outR, int n, bool on, float level);

private:
    struct Voice {
        size_t start = 0;
        size_t age = 0;
    };
    void respawn(Voice &v);
    std::vector<float> l_, r_;
    size_t cap_ = 0, w_ = 0, filled_ = 0, span_ = 0, grainLen_ = 0;
    bool frozen_ = false;
    float fade_ = 0, sr_ = 48000;
    size_t frozenEnd_ = 0;
    Voice voices_[2];
    Rng rng_{0xC0FFEEu};
};

} // namespace sc
