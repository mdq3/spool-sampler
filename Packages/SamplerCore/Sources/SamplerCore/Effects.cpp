#include "Effects.hpp"

#include "Params.hpp"

#include <algorithm>
#include <cmath>

namespace sc {

// ---------------------------------------------------------------- delay

void PingPongDelay::prepare(float sr) {
    sr_ = sr;
    // Reverse heads read up to twice the delay time back.
    l_.prepare((size_t)((2.0f * kMaxTimeMs * 0.001f + 0.2f) * sr));
    r_.prepare(l_.size());
    cur_ = 0.375f * sr;
    lpL_ = lpR_ = 0;
    revPhase_ = 0;
    revLen_[0] = revLen_[1] = cur_;
    revMix_ = 0;
}

void PingPongDelay::process(const float *inL, const float *inR, float *outL, float *outR, int n, float timeMs,
                            float feedback, float tone, bool reverse, float width) {
    const float target = clampf(timeMs * 0.001f * sr_, 16.0f, (float)(l_.size() - 8));
    const float glide = 1.0f - std::exp(-1.0f / (0.12f * sr_));
    const float cutoff = 300.0f * std::pow(50.0f, clampf(tone, 0, 1));
    const float c = 1.0f - std::exp(-kTwoPi * cutoff / sr_);
    const float fb = clampf(feedback, 0.0f, 1.0f);
    const float revTarget = reverse ? 1.0f : 0.0f;
    const float revGlide = 1.0f - std::exp(-1.0f / (0.015f * sr_));
    const float maxRev = (float)(l_.size() - 8);
    // Width is smoothed per block (linear ramp) so a knob move doesn't step the routing.
    const float w0 = width_, w1 = clampf(width, 0.0f, 1.0f);
    width_ = w1;
    for (int i = 0; i < n; ++i) {
        cur_ += glide * (target - cur_);
        float yL = l_.read(cur_);
        float yR = r_.read(cur_);

        // The heads keep running while reverse is off, so switching it on lands mid-chunk without a jump.
        revPhase_ += 1.0f / cur_;
        if (revPhase_ >= 1.0f) {
            revPhase_ -= 1.0f;
            revLen_[0] = cur_;
        }
        const float phB = revPhase_ < 0.5f ? revPhase_ + 0.5f : revPhase_ - 0.5f;
        if (revPhase_ >= 0.5f && revPhase_ - 1.0f / cur_ < 0.5f) revLen_[1] = cur_;
        revMix_ += revGlide * (revTarget - revMix_);
        if (revMix_ > 1e-4f) {
            // Head anchored at the write position when its chunk began reads backwards while the writer moves
            // forwards: the tap delay grows 0 -> 2 x chunk. sin^2 + cos^2 windows keep the sum at unity.
            const float dA = clampf(2.0f * revPhase_ * revLen_[0], 1.0f, maxRev);
            const float dB = clampf(2.0f * phB * revLen_[1], 1.0f, maxRev);
            const float sA = std::sin(kPi * revPhase_);
            const float gA = sA * sA, gB = 1.0f - gA;
            const float rL = gA * l_.read(dA) + gB * l_.read(dB);
            const float rR = gA * r_.read(dA) + gB * r_.read(dB);
            yL += revMix_ * (rL - yL);
            yR += revMix_ * (rR - yR);
        }
        // TONE filters what the heads read, so every repeat is heard through it and fed back through it: each one
        // a little darker than the one before, the first already darker than the dry sound.
        lpL_ += c * (yL - lpL_);
        lpR_ += c * (yR - lpR_);
        const float in = 0.5f * (inL[i] + inR[i]);
        const float w = w0 + (w1 - w0) * (float)(i + 1) / (float)n;
        l_.write(softSat(in + fb * (w * lpR_ + (1.0f - w) * lpL_)));
        r_.write(softSat((1.0f - w) * in + fb * (w * lpL_ + (1.0f - w) * lpR_)));
        l_.advance();
        r_.advance();
        outL[i] = lpL_;
        outR[i] = lpR_;
    }
}

// ---------------------------------------------------------------- shifter

namespace {
constexpr float kShimmerWindowMs[2] = {97.0f, 123.0f}; // L, R: long, so the sweep's crossfades blur; unequal, so they
                                                       // don't line up between the channels
constexpr float kShimmerHpHz = 220.0f;
constexpr float kShimmerSpreadCents = 14.0f; // DETUNE 1: L sharp, R flat by this
constexpr float kShimmerDriftCents = 7.0f;   // DETUNE 1: each channel's slow wander
constexpr float kShimmerDriftHz[2] = {0.11f, 0.153f};
} // namespace

void Shimmer::prepare(float sr) {
    sr_ = sr;
    for (int c = 0; c < 2; ++c) {
        window_[c] = kShimmerWindowMs[c] * 0.001f * sr;
        buf_[c].prepare((size_t)(window_[c] + 16.0f));
    }
    hpC_ = 1.0f - std::exp(-kTwoPi * kShimmerHpHz / sr);
    reset();
}

void Shimmer::reset() {
    for (int c = 0; c < 2; ++c) {
        buf_[c].clear();
        hp_[c] = lp1_[c] = lp2_[c] = 0;
        driftPhase_[c] = 0.37f * (float)c;
        // The voices' taps start apart, so the second voice's crossfades fall between the first's.
        for (int v = 0; v < kVoices; ++v) taps_[c][v].phase = 0.25f * (float)v + 0.125f * (float)c;
    }
}

void Shimmer::setup(int interval, float detune, float tone, int n) {
    switch (interval) {
    case SC_SHIMMER_OCT_FIFTH: semis_[0] = 12; semis_[1] = 19; gain_[0] = 0.8f; gain_[1] = 0.5f; break;
    case SC_SHIMMER_UP_DOWN:   semis_[0] = 12; semis_[1] = -12; gain_[0] = 0.75f; gain_[1] = 0.45f; break;
    case SC_SHIMMER_FIFTH:     semis_[0] = 7; semis_[1] = 0; gain_[0] = 1.0f; gain_[1] = 0; break;
    default:                   semis_[0] = 12; semis_[1] = 0; gain_[0] = 1.0f; gain_[1] = 0; break;
    }
    detune = clampf(detune, 0, 1);
    for (int c = 0; c < 2; ++c) {
        driftPhase_[c] += kTwoPi * kShimmerDriftHz[c] * (float)n / sr_;
        if (driftPhase_[c] > kTwoPi) driftPhase_[c] -= kTwoPi;
        const float cents = detune * ((c == 0 ? kShimmerSpreadCents : -kShimmerSpreadCents) +
                                      kShimmerDriftCents * std::sin(driftPhase_[c]));
        for (int v = 0; v < kVoices; ++v) {
            const float ratio = std::exp2((semis_[v] + 0.01f * cents) / 12.0f);
            taps_[c][v].up = ratio >= 1.0f;
            taps_[c][v].step = std::fabs(ratio - 1.0f) / window_[c];
        }
    }
    // TONE: 1.5 kHz (dark, a soft glow) … 14 kHz (open, glassy), even steps in pitch.
    const float hz = 1500.0f * std::pow(14000.0f / 1500.0f, clampf(tone, 0, 1));
    lpC_ = 1.0f - std::exp(-kTwoPi * std::min(hz, 0.45f * sr_) / sr_);
}

void Shimmer::process(float inL, float inR, float &outL, float &outR) {
    const float in[2] = {inL, inR};
    float out[2];
    for (int c = 0; c < 2; ++c) {
        hp_[c] += hpC_ * (in[c] - hp_[c]);
        DelayLine &buf = buf_[c];
        buf.write(in[c] - hp_[c]);
        const float w = window_[c];
        float y = 0;
        for (int v = 0; v < kVoices; ++v) {
            if (gain_[v] <= 0.0f) continue;
            Tap &t = taps_[c][v];
            t.phase += t.step;
            if (t.phase >= 1.0f) t.phase -= 1.0f;
            float p2 = t.phase + 0.5f;
            if (p2 >= 1.0f) p2 -= 1.0f;
            // Up: the delay shrinks across the window (the read runs faster than the write); down: it grows.
            const float d1 = (t.up ? 1.0f - t.phase : t.phase) * w + 2.0f;
            const float d2 = (t.up ? 1.0f - p2 : p2) * w + 2.0f;
            // Hann windows half a sweep apart sum to one: each tap's jump back is hidden in its silence.
            const float w1 = 0.5f - 0.5f * std::cos(kTwoPi * t.phase);
            y += gain_[v] * (buf.read(d1) * w1 + buf.read(d2) * (1.0f - w1));
        }
        buf.advance();
        lp1_[c] += lpC_ * (y - lp1_[c]);
        lp2_[c] += lpC_ * (lp1_[c] - lp2_[c]);
        out[c] = lp2_[c];
    }
    outL = out[0];
    outR = out[1];
}

// ---------------------------------------------------------------- chorus

namespace {
constexpr float kChorusBaseMs = 7.0f;  // tap delay at the bottom of the sweep
constexpr float kChorusSwingMs = 8.0f; // sweep width at full depth
} // namespace

void Chorus::prepare(float sr) {
    sr_ = sr;
    l_.prepare((size_t)((kChorusBaseMs + kChorusSwingMs) * 0.001f * sr) + 8);
    r_.prepare(l_.size());
    reset();
}

void Chorus::reset() {
    l_.clear();
    r_.clear();
    phase_ = 0;
    delay_[0] = delay_[1] = kChorusBaseMs * 0.001f * sr_;
    mix_.set(0);
}

void Chorus::process(float *l, float *r, int n, float rateHz, float depth, float mix) {
    phase_ += (double)rateHz * (double)n / (double)sr_;
    phase_ -= std::floor(phase_);
    const float base = kChorusBaseMs * 0.001f * sr_;
    const float swing = clampf(depth, 0, 1) * kChorusSwingMs * 0.001f * sr_;
    float step[2];
    for (int c = 0; c < 2; ++c) {
        const float lfo = std::sin(kTwoPi * (float)(phase_ + 0.25 * c));
        step[c] = (base + swing * (0.5f + 0.5f * lfo) - delay_[c]) / (float)n;
    }
    mix = clampf(mix, 0, 1);
    mix_.target(mix, n);
    const bool active = mix > 0.0f || mix_.cur > 0.0f;
    // The delay line is always written, so turning the mix up never replays stale audio.
    for (int i = 0; i < n; ++i) {
        l_.write(l[i]);
        r_.write(r[i]);
        delay_[0] += step[0];
        delay_[1] += step[1];
        if (active) {
            const float m = mix_.next();
            l[i] += m * (l_.read(delay_[0]) - l[i]);
            r[i] += m * (r_.read(delay_[1]) - r[i]);
        }
        l_.advance();
        r_.advance();
    }
    if (mix <= 0.0f && mix_.cur < 1e-6f) mix_.set(0); // ramp rounding: really off
}

// ---------------------------------------------------------------- pitch shifter

namespace {
constexpr float kPitchWindowMs = 45.0f;   // sweep length of each tap: longer is smoother, shorter is tighter
constexpr float kPitchMinDelay = 4.0f;    // taps never read closer to the write head than this (samples)
constexpr float kUnisonDetuneCents = 9.0f; // doubler at a unison interval: L sharp, R flat by this much
constexpr float kSpreadCents = 4.0f;       // doubler at other intervals: a little L/R detune for width
constexpr float kShiftedGlideMs = 15.0f;   // crossfade between dry and pitched main voice
} // namespace

void PitchShifter::prepare(float sr) {
    sr_ = sr;
    window_ = kPitchWindowMs * 0.001f * sr;
    l_.prepare((size_t)(window_ + kPitchMinDelay) + 8);
    r_.prepare(l_.size());
    reset();
}

void PitchShifter::reset() {
    l_.clear();
    r_.clear();
    mainPhase_ = 0;
    // Heads spread apart, so their splices don't land together.
    dblPhase_[0][0] = 0;
    dblPhase_[0][1] = 0.25f;
    dblPhase_[1][0] = 0.5f;
    dblPhase_[1][1] = 0.75f;
    shifted_ = 0;
    mix_.set(0);
    dbl_[0].set(0);
    dbl_[1].set(0);
}

float PitchShifter::voice(const DelayLine &line, float phase) const {
    float pb = phase + 0.5f;
    if (pb >= 1.0f) pb -= 1.0f;
    // hann(p) is 0 where a tap's delay wraps (p = 0 / 1), and hann(p) + hann(p + 0.5) = 1.
    const float wa = hann(phase);
    return wa * line.read(kPitchMinDelay + phase * window_) + (1.0f - wa) * line.read(kPitchMinDelay + pb * window_);
}

namespace {
inline float wrapPhase(float p) {
    if (p >= 1.0f) return p - 1.0f;
    if (p < 0.0f) return p + 1.0f;
    return p;
}

/// Phase step per sample of a voice at `semis`: the tap delay grows by (1 - ratio) samples per sample.
inline float phaseStep(float semis, float window) {
    const float ratio = std::exp2(clampf(semis, -36.0f, 36.0f) / 12.0f);
    // At most just under a window per sample, so a sweep always spans a few samples.
    return clampf((1.0f - ratio) / window, -0.45f, 0.45f);
}
} // namespace

void PitchShifter::process(float *l, float *r, int n, float semis, float interval, int direction, float doubleLevel,
                           float mix) {
    mix = clampf(mix, 0, 1);
    mix_.target(mix, n);
    const bool active = mix > 0.0f || mix_.cur > 0.0f;
    if (!active) {
        // Keep the delay line current, so turning the mix up never replays stale audio.
        for (int i = 0; i < n; ++i) {
            l_.write(l[i]);
            r_.write(r[i]);
            l_.advance();
            r_.advance();
        }
        return;
    }

    const float mainStep = phaseStep(semis, window_);
    interval = std::fabs(interval);
    const float spread = (interval < 0.5f ? kUnisonDetuneCents : kSpreadCents) * 0.01f;
    // [up, down][L, R]. L runs sharp of R on the upper voice and flat of it on the lower one, so at a
    // unison interval the two voices detune opposite ways.
    const float dblStep[2][2] = {
        {phaseStep(semis + interval + spread, window_), phaseStep(semis + interval - spread, window_)},
        {phaseStep(semis - interval - spread, window_), phaseStep(semis - interval + spread, window_)}};
    const float shiftedTarget = std::fabs(semis) >= 0.5f ? 1.0f : 0.0f;
    const float shiftedGlide = 1.0f / (kShiftedGlideMs * 0.001f * sr_);
    const float level = clampf(doubleLevel, 0, 1);
    dbl_[0].target(direction != SC_DOUBLER_DOWN ? level : 0.0f, n); // the voice above
    dbl_[1].target(direction != SC_DOUBLER_UP ? level : 0.0f, n);   // the voice below

    for (int i = 0; i < n; ++i) {
        l_.write(l[i]);
        r_.write(r[i]);
        const float m = mix_.next();
        const float d[2] = {dbl_[0].next(), dbl_[1].next()};

        shifted_ = shiftedTarget > shifted_ ? std::min(shiftedTarget, shifted_ + shiftedGlide)
                                            : std::max(shiftedTarget, shifted_ - shiftedGlide);
        float mainL = l[i], mainR = r[i];
        if (shifted_ > 0.0f) {
            mainPhase_ = wrapPhase(mainPhase_ + mainStep);
            mainL += shifted_ * (voice(l_, mainPhase_) - mainL);
            mainR += shifted_ * (voice(r_, mainPhase_) - mainR);
        }

        float wetL = mainL, wetR = mainR, power = 1.0f;
        for (int v = 0; v < 2; ++v) {
            dblPhase_[v][0] = wrapPhase(dblPhase_[v][0] + dblStep[v][0]);
            dblPhase_[v][1] = wrapPhase(dblPhase_[v][1] + dblStep[v][1]);
            if (d[v] <= 0.0f) continue;
            wetL += d[v] * voice(l_, dblPhase_[v][0]);
            wetR += d[v] * voice(r_, dblPhase_[v][1]);
            power += d[v] * d[v];
        }
        if (power > 1.0f) {
            // Unrelated voices add in power: keep the wet level about that of one voice.
            const float norm = 1.0f / std::sqrt(power);
            wetL *= norm;
            wetR *= norm;
        }

        l[i] += m * (wetL - l[i]);
        r[i] += m * (wetR - r[i]);
        l_.advance();
        r_.advance();
    }
    if (mix <= 0.0f && mix_.cur < 1e-6f) mix_.set(0); // ramp rounding: really off
}

// ---------------------------------------------------------------- phaser

namespace {
constexpr float kPhaserLowHz = 160.0f;  // allpass break frequency at the bottom of the sweep
constexpr float kPhaserOctaves = 6.0f;  // sweep width at full depth
constexpr float kPhaserMaxFeedback = 0.9f;
} // namespace

void Phaser::prepare(float sr) {
    sr_ = sr;
    phase_ = 0;
    reset();
}

void Phaser::reset() {
    for (auto &ch : state_)
        for (float &s : ch) s = 0;
    fbSig_[0] = fbSig_[1] = 0;
    active_ = false;
    mix_.set(0);
}

float Phaser::coeffAt(double phase, float depth) const {
    const float lfo = 0.5f + 0.5f * std::sin(kTwoPi * (float)phase);
    const float hz = std::min(kPhaserLowHz * std::exp2(clampf(depth, 0, 1) * kPhaserOctaves * lfo), 0.45f * sr_);
    const float t = std::tan(kPi * hz / sr_);
    return (t - 1.0f) / (t + 1.0f);
}

void Phaser::process(float *l, float *r, int n, float rateHz, float depth, float feedback, float mix) {
    phase_ += (double)rateHz * (double)n / (double)sr_;
    phase_ -= std::floor(phase_);
    const float target[2] = {coeffAt(phase_, depth), coeffAt(phase_ + 0.25, depth)};
    mix = clampf(mix, 0, 1);
    mix_.target(mix, n);
    if (mix <= 0.0f && mix_.cur <= 0.0f) {
        if (active_) reset(); // next start rings up from silence
        coeff_[0] = target[0];
        coeff_[1] = target[1];
        return;
    }
    if (!active_) {
        coeff_[0] = target[0];
        coeff_[1] = target[1];
        active_ = true;
    }
    const float step[2] = {(target[0] - coeff_[0]) / (float)n, (target[1] - coeff_[1]) / (float)n};
    const float fb = clampf(feedback, 0, 1) * kPhaserMaxFeedback;
    float *io[2] = {l, r};
    for (int i = 0; i < n; ++i) {
        const float m = mix_.next();
        for (int c = 0; c < 2; ++c) {
            coeff_[c] += step[c];
            const float a = coeff_[c];
            const float x = io[c][i];
            float v = x + fb * fbSig_[c];
            for (float &s : state_[c]) {
                const float y = a * v + s; // first-order allpass: (a + z^-1) / (1 + a z^-1)
                s = v - a * y;
                v = y;
            }
            fbSig_[c] = v;
            // An allpass chain alone only shifts phase; the notches come from summing it with the
            // dry signal. MIX 1 = equal sum (deepest notches), level kept by halving.
            io[c][i] = x + 0.5f * m * (v - x);
        }
    }
    if (mix <= 0.0f && mix_.cur < 1e-6f) mix_.set(0); // ramp rounding: really off
}

// ---------------------------------------------------------------- reverb

namespace {
constexpr float kShimmerFeedback = 1.2f; // SHIMMER 1: the shimmer's level back into the input
constexpr float kShimmerWet = 0.85f;      // SHIMMER 1: its level in the output
} // namespace

void Reverb::Allpass::prepare(float frames, float gain) {
    base = frames;
    g = gain;
    // Room for the largest SIZE, plus the interpolation's next frame.
    const size_t size = nextPow2((size_t)(frames * kMaxSize) + 4);
    buf.assign(size, 0.0f);
    mask = size - 1;
    w = 0;
}

void Reverb::prepare(float sr) {
    sr_ = sr;
    const float ms = 0.001f * sr;
    // Mutually prime-ish lengths: no two lines' echoes line up, so no pitch builds from them.
    static const float delaysMs[N] = {29.3f, 37.9f, 43.1f, 50.3f, 56.9f, 64.1f, 71.3f, 83.9f};
    static const float apMs[N] = {12.9f, 17.3f, 10.6f, 20.7f, 14.9f, 23.2f, 11.7f, 18.7f};
    for (int k = 0; k < N; ++k) {
        Line &ln = lines_[k];
        ln.base = delaysMs[k] * ms * 1.4f;
        // Room for the largest SIZE, plus the modulation and the interpolation's next frame.
        const size_t size = nextPow2((size_t)(ln.base * kMaxSize) + 64);
        ln.buf.assign(size, 0.0f);
        ln.mask = size - 1;
        ln.w = 0;
        ln.lp = 0;
        // Opposite signs, so their colourings don't stack up.
        ln.ap1.prepare(apMs[k] * ms, 0.6f);
        ln.ap2.prepare(apMs[(k + 3) % N] * 1.7f * ms, -0.6f);
    }
    static const float inMsL[kInAps] = {1.53f, 2.31f, 5.37f, 8.11f}, inMsR[kInAps] = {1.71f, 2.57f, 5.83f, 7.49f};
    static const float inG[kInAps] = {0.75f, 0.7f, 0.6f, 0.5f};
    for (int i = 0; i < kInAps; ++i) {
        inL_[i].prepare(inMsL[i] * ms, inG[i]);
        inR_[i].prepare(inMsR[i] * ms, inG[i]);
    }
    for (int k = 0; k < N; ++k) {
        modPhase_[k] = 0.79f * (float)k;
        modPrev_[k] = 0;
    }
    shimmer_.prepare(sr);
    shimmerSig_[0] = shimmerSig_[1] = 0;
    shimmerAmount_ = 0;
    size_ = 1;
    sizeSmooth_ = 1.0f - std::exp(-1.0f / (0.06f * sr));
}

void Reverb::process(const float *inL, const float *inR, float *outL, float *outR, int n, float decaySeconds,
                     float damping, const ShimmerSettings &shimmer, float size) {
    // SIZE moves every length together, glided (~60 ms) so a change sweeps the tail's pitch like tape instead of
    // clicking. The feedback follows each loop's length (its line and allpasses), so DECAY stays in seconds at any size.
    size = clampf(size, kMinSize, kMaxSize);
    const float decay = std::max(0.1f, decaySeconds) * sr_;
    float g[N];
    for (int k = 0; k < N; ++k) {
        const Line &ln = lines_[k];
        // An allpass delays by its length on average over frequency, so each loop is its line plus its allpasses.
        const float loop = size_ * (ln.base + ln.ap1.base + ln.ap2.base);
        g[k] = std::pow(10.0f, -3.0f * loop / decay);
    }
    const float dampHz = 16000.0f * std::pow(0.06f, clampf(damping, 0, 1));
    const float c = 1.0f - std::exp(-kTwoPi * dampHz / sr_);
    // Every line wobbles a little at its own slow rate, which blurs the modes that would otherwise ring. Worked out
    // once a block and drawn straight across it.
    const float modDepth = 0.0004f * sr_;
    float mod[N], modStep[N];
    for (int k = 0; k < N; ++k) {
        modPhase_[k] += kTwoPi * (0.17f + 0.11f * (float)k) * (float)n / sr_;
        if (modPhase_[k] > kTwoPi) modPhase_[k] -= kTwoPi;
        const float next = modDepth * std::sin(modPhase_[k]);
        mod[k] = modPrev_[k];
        modStep[k] = (next - modPrev_[k]) / (float)std::max(1, n);
        modPrev_[k] = next;
    }
    // SHIMMER glides across the block. It feeds the shimmer back into the input (the bloom) and mixes it into the
    // output too, so at the top it is a voice of its own in the tail, not only a colour.
    const float amount = clampf(shimmer.amount, 0, 1);
    const bool shimmerOn = amount > 0.0f || shimmerAmount_ > 0.0f;
    if (shimmerOn) {
        shimmer_.setup(shimmer.interval, shimmer.detune, shimmer.tone, n);
    } else if (shimmerSig_[0] != 0.0f || shimmerSig_[1] != 0.0f) {
        shimmer_.reset(); // turned back up later, it starts from silence, not from what it held
        shimmerSig_[0] = shimmerSig_[1] = 0;
    }
    const float amountStep = (amount - shimmerAmount_) / (float)std::max(1, n);

    for (int i = 0; i < n; ++i) {
        size_ += sizeSmooth_ * (size - size_);
        const float s = size_;
        shimmerAmount_ += amountStep;
        const float sa = shimmerAmount_;
        const float fb = kShimmerFeedback * sa, wet = kShimmerWet * sa;
        float xl = inL[i] + fb * shimmerSig_[0];
        float xr = inR[i] + fb * shimmerSig_[1];
        for (int j = 0; j < kInAps; ++j) {
            xl = inL_[j].process(xl, s);
            xr = inR_[j].process(xr, s);
        }

        float v[N], h[N];
        for (int k = 0; k < N; ++k) {
            Line &ln = lines_[k];
            mod[k] += modStep[k];
            const double rp = (double)ln.w + (double)(ln.mask + 1) - (double)(ln.base * s + mod[k]);
            const size_t idx = (size_t)rp;
            const float f = (float)(rp - (double)idx);
            const float a = ln.buf[idx & ln.mask], b = ln.buf[(idx + 1) & ln.mask];
            ln.lp += c * (a + (b - a) * f - ln.lp);
            v[k] = ln.ap2.process(ln.ap1.process(ln.lp, s), s);
            h[k] = v[k] * g[k];
        }
        // Hadamard mixing (fast Walsh-Hadamard, normalized): every line feeds every other equally, none mostly itself.
        for (int len = 1; len < N; len <<= 1)
            for (int j0 = 0; j0 < N; j0 += 2 * len)
                for (int j = j0; j < j0 + len; ++j) {
                    const float x0 = h[j], x1 = h[j + len];
                    h[j] = x0 + x1;
                    h[j + len] = x0 - x1;
                }
        constexpr float kNorm = 0.35355339f; // 1 / sqrt(8)
        for (int k = 0; k < N; ++k) {
            Line &ln = lines_[k];
            const float in = (k & 1) ? xr : xl;
            ln.buf[ln.w] = softSat(h[k] * kNorm + in * 0.5f);
            ln.w = (ln.w + 1) & ln.mask;
        }

        const float l = 0.35f * (v[0] - v[2] + v[4] - v[6]);
        const float r = 0.35f * (v[1] - v[3] + v[5] - v[7]);
        if (shimmerOn) {
            shimmer_.process(l, r, shimmerSig_[0], shimmerSig_[1]);
            outL[i] = l + wet * shimmerSig_[0];
            outR[i] = r + wet * shimmerSig_[1];
        } else {
            outL[i] = l;
            outR[i] = r;
        }
    }
    shimmerAmount_ = amount; // the glide's rounding: land on it exactly (0 is really off)
}

// ---------------------------------------------------------------- eq

void Eq::prepare(float sr) {
    sr_ = sr;
    wet_ = 0;
    reset();
}

void Eq::reset() {
    for (int b = 0; b < kStages; ++b) ic1_[b][0] = ic1_[b][1] = ic2_[b][0] = ic2_[b][1] = 0;
    fresh_ = true;
}

void Eq::targets(const Settings &s, float sr, Coefs *c) {
    constexpr float kButter = 1.41421356f; // 1 / Q for Q = 0.707: no bump at the corner
    auto kOf = [](float q) { return 1.0f / std::max(0.1f, q); };
    auto gOf = [sr](float hz) { return std::tan(kPi * clampf(hz, 10.0f, sr * 0.49f) / sr); };
    auto amp = [](float db) { return std::pow(10.0f, db / 40.0f); }; // sqrt of the linear gain
    // A pass: one stage at 12 dB/oct, resonant by its Q; at 24 dB/oct a 4th-order Butterworth (two stages, Q 0.54 and
    // 1.31) whose second stage takes the resonance, so the gain at the cutoff is Q either way. `steep` between the two
    // crossfades the second stage in (its state runs at the cutoff all along, so it comes in smoothly). Off: the input as
    // it is (the state keeps running, so turning it on glides in).
    auto pass = [&](bool off, float hz, float q, float steep, bool high, Coefs &first, Coefs &second) {
        constexpr float kQa = 0.541196f, kQb = 1.306563f, kFlat = 0.707107f;
        const float g = gOf(hz);
        const float k1 = kOf(q) + (1.0f / kQa - kOf(q)) * steep, k2 = kOf(kQb * q / kFlat);
        if (off) {
            first = {g, kButter, 1, 0, 0};
            second = {g, k2, 1, 0, 0};
            return;
        }
        first = high ? Coefs{g, k1, 1, -k1, -1} : Coefs{g, k1, 0, 0, 1};
        const Coefs full = high ? Coefs{g, k2, 1, -k2, -1} : Coefs{g, k2, 0, 0, 1};
        second = {g, k2, 1 + (full.m0 - 1) * steep, full.m1 * steep, full.m2 * steep};
    };
    pass(s.hp <= kEqHpOff * 1.0001f, s.hp, s.hpQ, s.hpSteep, true, c[0], c[kStages - 2]);
    for (int b = 0; b < kBands; ++b) {
        const float A = amp(s.gain[b]);
        const float q = std::max(0.05f, s.q[b]);
        const float g = gOf(s.freq[b]);
        if (b == 0 && s.lowShelf) {
            const float k = 1.0f / q;
            c[1 + b] = {g / std::sqrt(A), k, 1, k * (A - 1), A * A - 1};
        } else if (b == kBands - 1 && s.highShelf) {
            const float k = 1.0f / q;
            c[1 + b] = {g * std::sqrt(A), k, A * A, k * (1 - A) * A, 1 - A * A};
        } else {
            const float k = 1.0f / (q * A);
            c[1 + b] = {g, k, 1, k * (A * A - 1), 0};
        }
    }
    pass(s.lp >= kEqLpOff * 0.9999f, s.lp, s.lpQ, s.lpSteep, false, c[1 + kBands], c[kStages - 1]);
}

void Eq::response(const Settings &s, float sr, const float *hz, float *db, int count, int stage) {
    Coefs c[kStages];
    targets(s, sr, c);
    for (int i = 0; i < count; ++i) {
        // The trapezoidal SVF is the analog one through the bilinear transform: at frequency f its response is
        // H(s) = m0 + (m1 s + m2) / (s^2 + k s + 1), with s = j tan(pi f / sr) / g.
        const float t = std::tan(kPi * clampf(hz[i], 1.0f, sr * 0.4999f) / sr);
        float mag2 = 1;
        for (int j = 0; j < kStages; ++j) {
            // A pass's second stage counts as part of it (public stages: 0 high pass, 1..3 bands, 4 low pass).
            const int pub = j == kStages - 2 ? 0 : j == kStages - 1 ? 1 + kBands : j;
            if (stage >= 0 && pub != stage) continue;
            const Coefs &st = c[j];
            const float w = t / st.g;
            const float dr = 1 - w * w, di = st.k * w;             // denominator
            const float nr = st.m2, ni = st.m1 * w;                // m1 s + m2
            const float den = dr * dr + di * di;
            const float qr = (nr * dr + ni * di) / den, qi = (ni * dr - nr * di) / den;
            const float hr = st.m0 + qr, hi = qi;
            mag2 *= hr * hr + hi * hi;
        }
        db[i] = 10.0f * std::log10(std::max(mag2, 1e-12f));
    }
}

void Eq::process(float *l, float *r, int n, const Settings &s, bool on) {
    if (n <= 0) return;
    if (!on && wet_ <= 0.0f) {
        if (!fresh_) reset();
        return;
    }
    // The slopes glide over 5 ms (a block at a time; the coefficients then glide within it).
    const float want[2] = {s.hpSteep > 0.5f ? 1.0f : 0.0f, s.lpSteep > 0.5f ? 1.0f : 0.0f};
    const float steepStep = (float)n / (0.005f * sr_);
    for (int p = 0; p < 2; ++p)
        steep_[p] = fresh_ ? want[p]
                           : want[p] > steep_[p] ? std::min(want[p], steep_[p] + steepStep)
                                                 : std::max(want[p], steep_[p] - steepStep);
    Settings heard = s;
    heard.hpSteep = steep_[0];
    heard.lpSteep = steep_[1];
    Coefs tgt[kStages], step[kStages];
    targets(heard, sr_, tgt);
    const float inv = 1.0f / (float)n;
    for (int b = 0; b < kStages; ++b) {
        if (fresh_) cur_[b] = tgt[b];
        step[b] = {(tgt[b].g - cur_[b].g) * inv, (tgt[b].k - cur_[b].k) * inv, (tgt[b].m0 - cur_[b].m0) * inv,
                   (tgt[b].m1 - cur_[b].m1) * inv, (tgt[b].m2 - cur_[b].m2) * inv};
    }
    fresh_ = false;
    const float wetTarget = on ? 1.0f : 0.0f;
    const float wetStep = 1.0f / (0.005f * sr_);
    for (int i = 0; i < n; ++i) {
        float x[2] = {l[i], r[i]};
        const float dry[2] = {x[0], x[1]};
        for (int b = 0; b < kStages; ++b) {
            Coefs &c = cur_[b];
            c.g += step[b].g;
            c.k += step[b].k;
            c.m0 += step[b].m0;
            c.m1 += step[b].m1;
            c.m2 += step[b].m2;
            const float a1 = 1.0f / (1.0f + c.g * (c.g + c.k));
            const float a2 = c.g * a1, a3 = c.g * a2;
            for (int ch = 0; ch < 2; ++ch) {
                float &ic1 = ic1_[b][ch], &ic2 = ic2_[b][ch];
                const float v3 = x[ch] - ic2;
                const float v1 = a1 * ic1 + a2 * v3;
                const float v2 = ic2 + a2 * ic1 + a3 * v3;
                ic1 = 2.0f * v1 - ic1;
                ic2 = 2.0f * v2 - ic2;
                x[ch] = c.m0 * x[ch] + c.m1 * v1 + c.m2 * v2;
            }
        }
        wet_ = wetTarget > wet_ ? std::min(wetTarget, wet_ + wetStep) : std::max(wetTarget, wet_ - wetStep);
        l[i] = dry[0] + wet_ * (x[0] - dry[0]);
        r[i] = dry[1] + wet_ * (x[1] - dry[1]);
    }
    for (int b = 0; b < kStages; ++b) cur_[b] = tgt[b]; // no drift from the per-sample steps
}

// ---------------------------------------------------------------- compressor

void Compressor::prepare(float sr) {
    sr_ = sr;
    reset();
}

void Compressor::reset() {
    grDb_ = 0;
    active_ = false;
    mix_.set(0);
    makeup_.set(1);
}

float Compressor::staticReductionDb(float levelDb, float threshDb, float ratio) {
    const float over = levelDb - threshDb;
    const float slope = 1.0f - 1.0f / std::max(1.0f, ratio);
    if (2.0f * over <= -kKneeDb) return 0.0f;
    if (2.0f * over >= kKneeDb) return slope * over;
    const float k = over + 0.5f * kKneeDb; // inside the knee: a quadratic from 0 to the slope
    return slope * k * k / (2.0f * kKneeDb);
}

void Compressor::process(float *l, float *r, int n, const float *key, const Settings &s) {
    const float mix = clampf(s.mix, 0, 1);
    mix_.target(mix, n);
    if (mix <= 0.0f && mix_.cur <= 0.0f) {
        if (active_) reset();
        return;
    }
    const float makeup = std::pow(10.0f, s.makeupDb / 20.0f);
    if (!active_) {
        makeup_.set(makeup);
        active_ = true;
    }
    makeup_.target(makeup, n);
    const float atk = std::exp(-1.0f / (std::max(0.05f, s.attackMs) * 0.001f * sr_));
    const float rel = std::exp(-1.0f / (std::max(1.0f, s.releaseMs) * 0.001f * sr_));
    constexpr float kFloor = 1e-5f; // -100 dB
    for (int i = 0; i < n; ++i) {
        const float x = key ? std::fabs(key[i]) : std::max(std::fabs(l[i]), std::fabs(r[i]));
        const float levelDb = x > kFloor ? 20.0f * std::log10(x) : -100.0f;
        const float target = staticReductionDb(levelDb, s.threshDb, s.ratio);
        grDb_ = target + (target > grDb_ ? atk : rel) * (grDb_ - target);
        const float gain = std::pow(10.0f, -grDb_ / 20.0f) * makeup_.next();
        const float g = 1.0f + mix_.next() * (gain - 1.0f);
        l[i] *= g;
        r[i] *= g;
    }
    if (mix <= 0.0f && mix_.cur < 1e-6f) mix_.set(0); // ramp rounding: really off
}

// ---------------------------------------------------------------- distortion

namespace {
constexpr double kHalfPi = 1.5707963267948966;
constexpr double kLn2 = 0.6931471805599453;

/// log(cosh(u)), without overflow: the antiderivative of tanh.
double logCosh(double u) {
    const double a = std::fabs(u);
    return a + std::log1p(std::exp(-2.0 * a)) - kLn2;
}
} // namespace

double Distortion::shape(int type, double u) {
    switch (type) {
    case SC_DIST_HARD: return u > 1.0 ? 1.0 : (u < -1.0 ? -1.0 : u);
    case SC_DIST_FOLD: return std::sin(kHalfPi * u);
    case SC_DIST_TRI_FOLD: {
        const double t = std::fmod(std::fmod(u + 1.0, 4.0) + 4.0, 4.0); // period 4: a triangle through (0, 0)
        return t < 2.0 ? t - 1.0 : 3.0 - t;
    }
    case SC_DIST_RECTIFY: return std::tanh(std::fabs(u));
    default: return std::tanh(u);
    }
}

double Distortion::antiderivative(int type, double u) {
    switch (type) {
    case SC_DIST_HARD: return std::fabs(u) <= 1.0 ? 0.5 * u * u : std::fabs(u) - 0.5;
    case SC_DIST_FOLD: return -std::cos(kHalfPi * u) / kHalfPi;
    case SC_DIST_TRI_FOLD: {
        // The triangle's mean over a period is 0, so this is periodic too (0 at t = 0, 2 and 4).
        const double t = std::fmod(std::fmod(u + 1.0, 4.0) + 4.0, 4.0);
        return t < 2.0 ? 0.5 * ((t - 1.0) * (t - 1.0) - 1.0) : 0.5 * (1.0 - (t - 3.0) * (t - 3.0));
    }
    case SC_DIST_RECTIFY: return u < 0 ? -logCosh(u) : logCosh(u);
    default: return logCosh(u);
    }
}

double Distortion::outputScale(int type, double gain) {
    return type == SC_DIST_SOFT ? 1.0 / std::tanh(gain) : 1.0;
}

void Distortion::prepare(float sr) {
    sr_ = sr;
    dcR_ = 1.0f - kTwoPi * 10.0f / sr; // DC blocker: a 10 Hz high pass
    // Halfband low pass at twice the rate (cut at the base rate's Nyquist): a Kaiser-windowed sinc. Its odd offsets
    // from the centre are the non-zero taps; the even ones are 0, but for the centre (0.5).
    const int centre = (kTaps - 1) / 2;
    auto bessel0 = [](double x) {
        double sum = 1, term = 1;
        for (int k = 1; k < 30; ++k) {
            term *= (x / (2.0 * k)) * (x / (2.0 * k));
            sum += term;
        }
        return sum;
    };
    const double beta = 8.0;
    double total = 0.5;
    for (int k = 0; k < kEven; ++k) {
        const int m = 2 * k - centre; // odd: -centre … centre
        const double r = (double)m / centre;
        const double w = bessel0(beta * std::sqrt(std::max(0.0, 1.0 - r * r))) / bessel0(beta);
        const double x = 0.5 * kPi * m;
        hb_[k] = (float)(0.5 * std::sin(x) / x * w);
        total += hb_[k];
    }
    for (float &h : hb_) h = (float)(h / total); // unity gain at DC
    hbCentre_ = (float)(0.5 / total);
    for (auto &c : ch_) c = Channel{};
    reset();
}

void Distortion::reset() {
    active_ = false;
    mix_.set(0);
    for (auto &c : ch_) {
        std::fill(std::begin(c.up), std::end(c.up), 0.0f);
        std::fill(std::begin(c.down), std::end(c.down), 0.0f);
        c.dcX = c.dcY = 0;
    }
}

double Distortion::adaa(int type, double u, double u0, double &F0) const {
    const double F = antiderivative(type, u);
    const double du = u - u0;
    const double y = std::fabs(du) > 1e-6 ? (F - F0) / du : shape(type, 0.5 * (u + u0));
    F0 = F;
    return y;
}

void Distortion::process(float *l, float *r, int n, const Settings &s) {
    const int type = s.type < 0 || s.type >= SC_DIST_TYPE_COUNT ? SC_DIST_SOFT : s.type;
    const float g = gain(clampf(s.drive, 0.0f, 1.0f));
    const float b = clampf(s.bias, -1.0f, 1.0f);
    float *sig[2] = {l, r};
    if (s.mix <= 0.0f && mix_.cur <= 0.0f) {
        // Off: only the dry delay.
        if (active_) reset();
        type_ = type;
        for (int c = 0; c < 2; ++c) {
            Channel &ch = ch_[c];
            for (int i = 0; i < n; ++i) {
                const float x = sig[c][i];
                ch.dry[ch.dryW] = x;
                ch.dryW = ch.dryW == kLatency ? 0 : ch.dryW + 1;
                sig[c][i] = ch.dry[ch.dryW]; // written kLatency samples ago
            }
        }
        return;
    }
    if (!active_) {
        // Starting from off: the filters are empty, so the shaper's last input is taken as the bias (an input of 0).
        active_ = true;
        type_ = type;
        gain_.set(g);
        bias_.set(b);
        for (auto &ch : ch_) {
            ch.upW = ch.downW = 0;
            ch.u0 = b;
            ch.F0 = antiderivative(type_, b);
        }
    }
    // A new type crossfades from the old over this block (both run on the same u, each with its own last F).
    int from = -1;
    if (type != type_) {
        from = type_;
        type_ = type;
        for (auto &ch : ch_) {
            ch.F0from = ch.F0;
            ch.F0 = antiderivative(type_, ch.u0);
        }
    }
    mix_.target(clampf(s.mix, 0.0f, 1.0f), n);
    const double scale0 = outputScale(type_, gain_.cur), scale1 = outputScale(type_, g);
    const double rest0 = shape(type_, bias_.cur), rest1 = shape(type_, b);
    gain_.target(g, n);
    bias_.target(b, n);
    for (int i = 0; i < n; ++i) {
        const float m = mix_.next();
        const double gi = gain_.next(), bi = bias_.next();
        // The scale and silence's output, interpolated across the block (exact at its ends).
        const double t = (double)(i + 1) / n;
        const double scale = scale0 + (scale1 - scale0) * t, rest = rest0 + (rest1 - rest0) * t;
        const double fromScale = from >= 0 ? outputScale(from, gi) : 0, fromRest = from >= 0 ? shape(from, bi) : 0;
        const double fade = from >= 0 ? (double)(i + 1) / n : 1.0;
        for (int c = 0; c < 2; ++c) {
            Channel &ch = ch_[c];
            const float x = sig[c][i];
            // up: the two twice-rate samples for this input (the centre's phase is a pure delay). `up` from
            // `newest` back: newest first.
            ch.upW = ch.upW == 0 ? kEven - 1 : ch.upW - 1;
            ch.up[ch.upW] = ch.up[ch.upW + kEven] = x;
            const float *up = ch.up + ch.upW;
            float even = 0;
            for (int k = 0; k < kEven; ++k) even += hb_[k] * up[k];
            const float twice[2] = {2.0f * even, 2.0f * hbCentre_ * up[kLatency / 2]};
            // shape both
            for (const float xs : twice) {
                const double u = gi * xs + bi;
                double y = (adaa(type_, u, ch.u0, ch.F0) - rest) * scale;
                if (from >= 0) {
                    const double old = (adaa(from, u, ch.u0, ch.F0from) - fromRest) * fromScale;
                    y = old + (y - old) * fade;
                }
                ch.u0 = u;
                ch.downW = ch.downW == 0 ? kTaps - 1 : ch.downW - 1;
                ch.down[ch.downW] = ch.down[ch.downW + kTaps] = (float)y;
            }
            // down: the halfband at the newest twice-rate sample, kept
            const float *down = ch.down + ch.downW;
            float wet = hbCentre_ * down[kLatency];
            for (int k = 0; k < kEven; ++k) wet += hb_[k] * down[2 * k];
            // DC blocker
            const float hp = wet - ch.dcX + dcR_ * ch.dcY;
            ch.dcX = wet;
            ch.dcY = hp;
            // dry, delayed as much as the wet
            ch.dry[ch.dryW] = x;
            ch.dryW = ch.dryW == kLatency ? 0 : ch.dryW + 1;
            const float dry = ch.dry[ch.dryW];
            sig[c][i] = m >= 1.0f ? hp : dry + (hp - dry) * m;
        }
    }
    gain_.set(g);
    bias_.set(b);
    if (s.mix <= 0.0f && mix_.cur < 1e-6f) reset(); // ramp rounding: really off
}

} // namespace sc
