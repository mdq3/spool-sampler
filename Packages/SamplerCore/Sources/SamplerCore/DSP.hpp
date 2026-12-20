#pragma once
// Small real-time-safe DSP building blocks shared by the core.

#include <algorithm>
#include <array>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <vector>

namespace sc {

constexpr float kPi = 3.14159265358979323846f;
constexpr float kTwoPi = 2.0f * kPi;
/// Control-rate block: params & modulation are evaluated once per this many frames.
constexpr int kBlock = 32;

inline float clampf(float x, float lo, float hi) { return x < lo ? lo : (x > hi ? hi : x); }

/// Wraps x into [0, len).
inline double wrapd(double x, double len) {
    if (len <= 0.0) return 0.0;
    double r = std::fmod(x, len);
    if (r < 0.0) r += len;
    if (r >= len) r = 0.0;
    return r;
}

inline double fract(double x) { return x - std::floor(x); }

/// Cheap, bounded tanh-like saturator.
inline float softSat(float x) {
    x = clampf(x, -3.0f, 3.0f);
    return x * (27.0f + x * x) / (27.0f + 9.0f * x * x);
}

/// Unity below 0.8, smooth knee to a hard ceiling of 1.0.
inline float softLimit(float x) {
    const float a = std::fabs(x);
    if (a <= 0.8f) return x;
    const float y = 0.8f + 0.2f * std::tanh((a - 0.8f) / 0.2f);
    return x < 0.0f ? -y : y;
}

inline size_t nextPow2(size_t n) {
    size_t p = 1;
    while (p < n) p <<= 1;
    return p;
}

struct Rng {
    uint32_t s;
    explicit Rng(uint32_t seed = 0x9E3779B9u) : s(seed ? seed : 1u) {}
    uint32_t next() {
        s ^= s << 13;
        s ^= s >> 17;
        s ^= s << 5;
        return s;
    }
    float uniform() { return (float)(next() >> 8) * (1.0f / 16777216.0f); } // [0,1)
    float bipolar() { return uniform() * 2.0f - 1.0f; }
};

/// 4-point Hermite read from a circular buffer of `len` frames.
inline float readHermite(const float *buf, size_t len, double pos) {
    const double p = wrapd(pos, (double)len);
    size_t i1 = (size_t)p;
    if (i1 >= len) i1 = 0;
    const float f = (float)(p - (double)i1);
    const size_t i0 = i1 == 0 ? len - 1 : i1 - 1;
    size_t i2 = i1 + 1;
    if (i2 >= len) i2 -= len;
    size_t i3 = i2 + 1;
    if (i3 >= len) i3 -= len;
    const float y0 = buf[i0], y1 = buf[i1], y2 = buf[i2], y3 = buf[i3];
    const float c1 = 0.5f * (y2 - y0);
    const float c2 = y0 - 2.5f * y1 + 2.0f * y2 - 0.5f * y3;
    const float c3 = 0.5f * (y3 - y0) + 1.5f * (y1 - y2);
    return ((c3 * f + c2) * f + c1) * f + y1;
}

inline const std::array<float, 1025> &hannTable() {
    static const std::array<float, 1025> table = [] {
        std::array<float, 1025> t{};
        for (int i = 0; i <= 1024; ++i) t[i] = 0.5f - 0.5f * std::cos(kTwoPi * (float)i / 1024.0f);
        return t;
    }();
    return table;
}

/// Hann window, phase in [0,1].
inline float hann(float phase) {
    const auto &t = hannTable();
    const float x = clampf(phase, 0.0f, 1.0f) * 1024.0f;
    const int i = (int)x;
    if (i >= 1024) return t[1024];
    const float f = x - (float)i;
    return t[i] + (t[i + 1] - t[i]) * f;
}

/// Topology-preserving state variable filter (Simper).
struct SVF {
    float ic1 = 0, ic2 = 0, a1 = 0, a2 = 0, a3 = 0, k = 1.4142f;
    void set(float cutoffHz, float q, float sr) {
        const float g = std::tan(kPi * clampf(cutoffHz, 10.0f, sr * 0.49f) / sr);
        k = 1.0f / q;
        a1 = 1.0f / (1.0f + g * (g + k));
        a2 = g * a1;
        a3 = g * a2;
    }
    void process(float v0, float &lp, float &hp) {
        const float v3 = v0 - ic2;
        const float v1 = a1 * ic1 + a2 * v3;
        const float v2 = ic2 + a2 * ic1 + a3 * v3;
        ic1 = 2.0f * v1 - ic1;
        ic2 = 2.0f * v2 - ic2;
        lp = v2;
        hp = v0 - k * v1 - v2;
    }
    /// The band pass alone, peak gain 1 at the cutoff.
    float band(float v0) {
        const float v3 = v0 - ic2;
        const float v1 = a1 * ic1 + a2 * v3;
        const float v2 = ic2 + a2 * ic1 + a3 * v3;
        ic1 = 2.0f * v1 - ic1;
        ic2 = 2.0f * v2 - ic2;
        return k * v1;
    }
    void reset() { ic1 = ic2 = 0; }
};

/// Linear per-sample ramp toward a per-block target (de-zippering).
struct Ramp {
    float cur = 0, step = 0;
    void set(float v) { cur = v; step = 0; }
    void target(float t, int n) { step = (t - cur) / (float)n; }
    float next() {
        cur += step;
        return cur;
    }
};

/// A delay line: a power-of-two ring with one write head, read back at a fractional delay (linear interpolation).
/// A delay of d reads the sample written d samples before the one at the write head; the head moves on only with
/// `advance`, so a caller can read before or after writing the current sample, whichever its effect needs.
/// Allocates in `prepare` only.
class DelayLine {
public:
    /// At least `minLength` samples long, cleared.
    void prepare(size_t minLength) {
        buf_.assign(nextPow2(minLength), 0.0f);
        mask_ = buf_.size() - 1;
        w_ = 0;
    }
    void clear() {
        std::fill(buf_.begin(), buf_.end(), 0.0f);
        w_ = 0;
    }
    size_t size() const { return mask_ + 1; }
    /// Writes the sample at the write head.
    void write(float x) { buf_[w_] = x; }
    void advance() { w_ = (w_ + 1) & mask_; }
    /// The signal `delay` samples back from the write head (0 ≤ delay < size - 1).
    float read(double delay) const {
        const double rp = (double)w_ + (double)size() - delay;
        const size_t i = (size_t)rp;
        const float f = (float)(rp - (double)i);
        const float a = buf_[i & mask_], b = buf_[(i + 1) & mask_];
        return a + (b - a) * f;
    }

private:
    std::vector<float> buf_;
    size_t mask_ = 0, w_ = 0;
};

} // namespace sc
