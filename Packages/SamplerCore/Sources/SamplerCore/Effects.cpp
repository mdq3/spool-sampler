#include "Effects.hpp"

#include <algorithm>
#include <cmath>

namespace sc {

// ---------------------------------------------------------------- delay

void PingPongDelay::prepare(float sr) {
    sr_ = sr;
    size_ = nextPow2((size_t)(2.6f * sr));
    mask_ = size_ - 1;
    l_.assign(size_, 0.0f);
    r_.assign(size_, 0.0f);
    w_ = 0;
    cur_ = 0.375f * sr;
    lpL_ = lpR_ = 0;
}

float PingPongDelay::read(const std::vector<float> &buf, float delay) const {
    const double rp = (double)w_ + (double)size_ - (double)delay;
    const size_t i = (size_t)rp;
    const float f = (float)(rp - (double)i);
    const float a = buf[i & mask_], b = buf[(i + 1) & mask_];
    return a + (b - a) * f;
}

void PingPongDelay::process(const float *inL, const float *inR, float *outL, float *outR, int n, float timeMs,
                            float feedback, float tone) {
    const float target = clampf(timeMs * 0.001f * sr_, 16.0f, (float)(size_ - 8));
    const float glide = 1.0f - std::exp(-1.0f / (0.12f * sr_));
    const float cutoff = 300.0f * std::pow(50.0f, clampf(tone, 0, 1));
    const float c = 1.0f - std::exp(-kTwoPi * cutoff / sr_);
    const float fb = clampf(feedback, 0.0f, 1.0f);
    for (int i = 0; i < n; ++i) {
        cur_ += glide * (target - cur_);
        const float yL = read(l_, cur_);
        const float yR = read(r_, cur_);
        lpL_ += c * (yL - lpL_);
        lpR_ += c * (yR - lpR_);
        const float in = 0.5f * (inL[i] + inR[i]);
        l_[w_] = softSat(in + fb * lpR_);
        r_[w_] = softSat(fb * lpL_);
        w_ = (w_ + 1) & mask_;
        outL[i] = yL;
        outR[i] = yR;
    }
}

// ---------------------------------------------------------------- shifter

void OctaveShifter::prepare(float sr) {
    window_ = 0.05f * sr;
    const size_t size = nextPow2((size_t)(window_ * 2.0f + 16.0f));
    buf_.assign(size, 0.0f);
    mask_ = size - 1;
    w_ = 0;
    phase_ = 0;
}

float OctaveShifter::read(float delay) const {
    const double rp = (double)w_ + (double)(mask_ + 1) - (double)delay;
    const size_t i = (size_t)rp;
    const float f = (float)(rp - (double)i);
    const float a = buf_[i & mask_], b = buf_[(i + 1) & mask_];
    return a + (b - a) * f;
}

float OctaveShifter::process(float x) {
    buf_[w_] = x;
    // ratio 2: the tap delay shrinks by 1 sample per sample, so the read head moves at 2x.
    phase_ += 1.0f / window_;
    if (phase_ >= 1.0f) phase_ -= 1.0f;
    float p2 = phase_ + 0.5f;
    if (p2 >= 1.0f) p2 -= 1.0f;
    const float y = read((1.0f - phase_) * window_ + 2.0f) * std::sin(kPi * phase_) +
                    read((1.0f - p2) * window_ + 2.0f) * std::sin(kPi * p2);
    w_ = (w_ + 1) & mask_;
    return y;
}

// ---------------------------------------------------------------- reverb

void Reverb::prepare(float sr) {
    sr_ = sr;
    static const float delaysMs[N] = {31.7f, 37.3f, 41.9f, 47.3f, 53.1f, 61.7f, 67.9f, 79.3f};
    for (int k = 0; k < N; ++k) {
        Line &ln = lines_[k];
        ln.delay = delaysMs[k] * 0.001f * sr * 1.4f;
        const size_t size = nextPow2((size_t)ln.delay + 64);
        ln.buf.assign(size, 0.0f);
        ln.mask = size - 1;
        ln.w = 0;
        ln.lp = 0;
    }
    const float scale = sr / 48000.0f;
    const int apLensL[2] = {142, 379}, apLensR[2] = {157, 401};
    for (int i = 0; i < 2; ++i) {
        apL_[i].buf.assign((size_t)std::max(1.0f, apLensL[i] * scale), 0.0f);
        apR_[i].buf.assign((size_t)std::max(1.0f, apLensR[i] * scale), 0.0f);
        apL_[i].idx = apR_[i].idx = 0;
    }
    for (float &p : modPhase_) p = 0;
    modPhase_[1] = 1.3f;
    modPhase_[2] = 2.6f;
    modPhase_[3] = 3.9f;
    shifter_.prepare(sr);
    shimmerSignal_ = shimmerLp_ = 0;
}

void Reverb::process(const float *inL, const float *inR, float *outL, float *outR, int n, float decaySeconds,
                     float damping, float shimmer) {
    float g[N];
    for (int k = 0; k < N; ++k) g[k] = std::pow(10.0f, -3.0f * lines_[k].delay / (std::max(0.1f, decaySeconds) * sr_));
    const float dampHz = 16000.0f * std::pow(0.06f, clampf(damping, 0, 1));
    const float c = 1.0f - std::exp(-kTwoPi * dampHz / sr_);
    const float modInc[4] = {kTwoPi * 0.31f / sr_, kTwoPi * 0.43f / sr_, kTwoPi * 0.57f / sr_, kTwoPi * 0.71f / sr_};
    const float modDepth = 0.00025f * sr_;
    const float shimmerGain = clampf(shimmer, 0, 1) * 0.55f;
    const float shimmerHp = 1.0f - std::exp(-kTwoPi * 300.0f / sr_);

    for (int i = 0; i < n; ++i) {
        float xl = inL[i] + shimmerGain * shimmerSignal_;
        float xr = inR[i] + shimmerGain * shimmerSignal_;
        xl = apL_[1].process(apL_[0].process(xl));
        xr = apR_[1].process(apR_[0].process(xr));

        float d[N];
        for (int k = 0; k < N; ++k) {
            Line &ln = lines_[k];
            float delay = ln.delay;
            if (k < 4) delay += modDepth * std::sin(modPhase_[k]);
            const double rp = (double)ln.w + (double)(ln.mask + 1) - (double)delay;
            const size_t idx = (size_t)rp;
            const float f = (float)(rp - (double)idx);
            const float a = ln.buf[idx & ln.mask], b = ln.buf[(idx + 1) & ln.mask];
            d[k] = a + (b - a) * f;
        }
        for (int k = 0; k < 4; ++k) {
            modPhase_[k] += modInc[k];
            if (modPhase_[k] > kTwoPi) modPhase_[k] -= kTwoPi;
        }

        float fl[N], sum = 0;
        for (int k = 0; k < N; ++k) {
            lines_[k].lp += c * (d[k] - lines_[k].lp);
            fl[k] = lines_[k].lp * g[k];
            sum += fl[k];
        }
        sum *= 2.0f / N; // Householder reflection
        for (int k = 0; k < N; ++k) {
            Line &ln = lines_[k];
            const float in = (k & 1) ? xr : xl;
            ln.buf[ln.w] = softSat(fl[k] - sum + in * 0.5f);
            ln.w = (ln.w + 1) & ln.mask;
        }

        const float l = 0.35f * (d[0] - d[2] + d[4] - d[6]);
        const float r = 0.35f * (d[1] - d[3] + d[5] - d[7]);
        outL[i] = l;
        outR[i] = r;

        if (shimmerGain > 0.0f) {
            const float mono = 0.5f * (l + r);
            shimmerLp_ += shimmerHp * (mono - shimmerLp_);
            shimmerSignal_ = shifter_.process(mono - shimmerLp_);
        } else {
            shimmerSignal_ = 0;
        }
    }
}

// ---------------------------------------------------------------- freeze

void Freeze::prepare(float sr) {
    sr_ = sr;
    cap_ = (size_t)(2.0f * sr);
    l_.assign(cap_, 0.0f);
    r_.assign(cap_, 0.0f);
    w_ = filled_ = 0;
    frozen_ = false;
    fade_ = 0;
}

void Freeze::respawn(Voice &v) {
    const size_t back = grainLen_ + (size_t)(rng_.uniform() * (float)(span_ - grainLen_));
    v.start = (frozenEnd_ + cap_ - back) % cap_;
    v.age = 0;
}

void Freeze::process(const float *inL, const float *inR, float *outL, float *outR, int n, bool on, float level) {
    if (on && !frozen_ && filled_ > (size_t)(0.1f * sr_)) {
        frozen_ = true;
        frozenEnd_ = w_;
        span_ = std::min(filled_, (size_t)(1.2f * sr_));
        grainLen_ = std::min((size_t)(0.25f * sr_), span_ / 2);
        respawn(voices_[0]);
        respawn(voices_[1]);
        voices_[1].age = grainLen_ / 2;
    }
    const float fadeStep = 1.0f / (0.08f * sr_);
    for (int i = 0; i < n; ++i) {
        if (frozen_) {
            fade_ = on ? std::min(1.0f, fade_ + fadeStep) : std::max(0.0f, fade_ - fadeStep);
            float sl = 0, sr = 0;
            for (Voice &v : voices_) {
                const float w = hann((float)v.age / (float)grainLen_);
                const size_t idx = (v.start + v.age) % cap_;
                sl += l_[idx] * w;
                sr += r_[idx] * w;
                if (++v.age >= grainLen_) respawn(v);
            }
            const float g = fade_ * level;
            outL[i] = sl * g;
            outR[i] = sr * g;
            if (!on && fade_ <= 0.0f) frozen_ = false;
        } else {
            l_[w_] = inL[i];
            r_[w_] = inR[i];
            w_ = (w_ + 1) % cap_;
            if (filled_ < cap_) ++filled_;
            outL[i] = outR[i] = 0;
        }
    }
}

} // namespace sc
