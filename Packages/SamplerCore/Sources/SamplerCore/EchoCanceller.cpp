#include "EchoCanceller.hpp"

#include <algorithm>
#include <cmath>
#include <cstring>

namespace sc {

// ---------------------------------------------------------------- FFT

void FFT::init(int n) {
    n_ = n;
    rev_.assign((size_t)n, 0);
    int bits = 0;
    while ((1 << bits) < n) ++bits;
    for (int i = 0; i < n; ++i) {
        int r = 0;
        for (int b = 0; b < bits; ++b)
            if (i & (1 << b)) r |= 1 << (bits - 1 - b);
        rev_[(size_t)i] = r;
    }
    cos_.resize((size_t)n / 2);
    sin_.resize((size_t)n / 2);
    for (int k = 0; k < n / 2; ++k) {
        const double a = 2.0 * M_PI * k / n;
        cos_[(size_t)k] = (float)std::cos(a);
        sin_[(size_t)k] = (float)std::sin(a);
    }
}

void FFT::run(float *re, float *im, bool inverse) const {
    const int n = n_;
    const int *rev = rev_.data();
    for (int i = 0; i < n; ++i) {
        const int j = rev[i];
        if (j > i) {
            std::swap(re[i], re[j]);
            std::swap(im[i], im[j]);
        }
    }
    const float *cs = cos_.data(), *sn = sin_.data();
    const float sign = inverse ? 1.0f : -1.0f;
    for (int len = 2; len <= n; len <<= 1) {
        const int half = len / 2, step = n / len;
        for (int i = 0; i < n; i += len) {
            for (int j = 0; j < half; ++j) {
                const float wr = cs[j * step], wi = sign * sn[j * step];
                const int a = i + j, b = a + half;
                const float tr = re[b] * wr - im[b] * wi;
                const float ti = re[b] * wi + im[b] * wr;
                re[b] = re[a] - tr;
                im[b] = im[a] - ti;
                re[a] += tr;
                im[a] += ti;
            }
        }
    }
}

void FFT::inverse(float *re, float *im) const {
    run(re, im, true);
    const float s = 1.0f / (float)n_;
    for (int i = 0; i < n_; ++i) {
        re[i] *= s;
        im[i] *= s;
    }
}

// ---------------------------------------------------------------- echo canceller

namespace {
// A reference block quieter than this (about -80 dB) doesn't drive adaptation.
constexpr float kRefFloor = EchoCanceller::kB * 1e-8f;
// Blocks of playback the filter adapts at full rate for after (re)starting, before the per-bin step control takes
// over (which needs an echo estimate to work from): at least about 0.25 s at 48 kHz, and on until the echo estimate
// moves in step with the mic (kLearntCoherence), so that the filter knows the path before anything played into the
// mic is looked for, but no longer than about 4 s.
constexpr int kWarmUpBlocks = 192, kWarmUpCapBlocks = 3000;
constexpr float kLearntCoherence = 0.9f;
// Learning rate once warmed up: lower, so the filter averages out the room's and the mic's noise.
constexpr float kSettledRate = 0.6f;
// "Something is being played into the mic": less of the mic than this moves in step with the working filter's echo
// estimate (the playback alone gives 0.9 and more once learnt, even through a distorting speaker; playing along,
// well under 0.7). Learning stops then, and for kPlayingHoldBlocks after (about 0.15 s), while a note's tail rings.
constexpr float kPlayingCoherence = 0.75f;
constexpr int kPlayingHoldBlocks = 110;
// The background filter takes over only once it has been clearly better for this long (about 40 ms): long enough
// for something starting to be played into the mic to have been noticed (and that one to have learnt none of it).
constexpr int kBetterForBlocks = 30;
// The filters start over only once cancelling has made the mic louder (by 3 dB, over ~70 ms) for this long (about
// 50 ms): a brief swell (a note and the leftover echo cancelling each other in the mic, the speaker's own limiter)
// is no reason to throw away what was learnt. (Playing doesn't do it: the error is then the playing and a little
// echo, the mic the playing and all of the echo.) Nor is it judged while the mic is within kAboveFloor (6 dB) of its
// own noise floor, or the playback is near silent: comparing noise with noise says nothing.
constexpr float kAboveFloor = 4.0f;
constexpr int kDivergeBlocks = 40;
// The coherence is judged over the bins up to about 16 kHz.
constexpr int kCoherenceBins = 43;
} // namespace

EchoCanceller::EchoCanceller(int partitions) : partitions_(std::clamp(partitions, 1, kMaxPartitions)) {
    fft_.init(kN);
    const size_t size = (size_t)partitions_ * kK;
    for (auto &c : ch_) {
        c.fgRe.assign(size, 0);
        c.fgIm.assign(size, 0);
        c.bgRe.assign(size, 0);
        c.bgIm.assign(size, 0);
    }
    xRe_.assign(size, 0);
    xIm_.assign(size, 0);
    xPow_.assign(kK, 0);
    reset();
}

void EchoCanceller::reset() {
    for (auto &c : ch_) {
        std::fill(c.fgRe.begin(), c.fgRe.end(), 0.0f);
        std::fill(c.fgIm.begin(), c.fgIm.end(), 0.0f);
        std::fill(c.bgRe.begin(), c.bgRe.end(), 0.0f);
        std::fill(c.bgIm.begin(), c.bgIm.end(), 0.0f);
        std::memset(c.in, 0, sizeof c.in);
        std::memset(c.out, 0, sizeof c.out);
        c.fgErr = c.bgErr = c.micEnergy = 0;
        c.micSlow = c.errSlow = c.refSlow = 0;
        c.micFloor = 0;
        c.divergeBlocks = 0;
        resetSpectra(c);
        c.playingHold = 0;
        c.bgBetter = 0;
        c.warmUp = kWarmUpBlocks;
        c.warmUpCap = kWarmUpCapBlocks;
        c.constrainNext = 0;
    }
    std::fill(xRe_.begin(), xRe_.end(), 0.0f);
    std::fill(xIm_.begin(), xIm_.end(), 0.0f);
    std::fill(xPow_.begin(), xPow_.end(), 0.0f);
    std::memset(prevRef_, 0, sizeof prevRef_);
    std::memset(ref_, 0, sizeof ref_);
    head_ = 0;
    refEnergy_ = 0;
    micPos_ = refPos_ = 0;
    dIn_ = dOut_ = 0;
    reductionDb_.store(0, std::memory_order_relaxed);
}

void EchoCanceller::resetSpectra(Channel &c) {
    for (float *a : {c.sdd, c.syy, c.sdyRe, c.sdyIm}) std::fill(a, a + kK, 0.0f);
}

void EchoCanceller::process(float *l, float *r, int n, bool active, bool hold) {
    if (active && !active_) reset();
    active_ = active;
    if (!active || !l) {
        reductionDb_.store(0, std::memory_order_relaxed);
        return;
    }
    for (int i = 0; i < n; ++i) {
        const float inL = l[i], inR = r ? r[i] : inL;
        l[i] = ch_[0].out[micPos_];
        if (r) r[i] = ch_[1].out[micPos_];
        ch_[0].in[micPos_] = inL;
        ch_[1].in[micPos_] = inR;
        holdBlock_ |= hold;
        if (++micPos_ == kB) {
            runBlock();
            micPos_ = 0;
            holdBlock_ = false;
        }
    }
}

void EchoCanceller::pushReference(const float *l, const float *r, int n) {
    if (!active_ || !l) return;
    for (int i = 0; i < n; ++i) {
        ref_[refPos_] = r ? 0.5f * (l[i] + r[i]) : l[i];
        if (++refPos_ < kB) continue;
        refPos_ = 0;
        // Spectrum of [previous block, this block] (overlap-save), stored as the newest partition.
        std::memcpy(re_, prevRef_, sizeof prevRef_);
        std::memcpy(re_ + kB, ref_, sizeof ref_);
        std::memset(im_, 0, sizeof im_);
        fft_.forward(re_, im_);
        head_ = (head_ + 1) % partitions_;
        float *xr = &xRe_[(size_t)head_ * kK], *xi = &xIm_[(size_t)head_ * kK];
        std::memcpy(xr, re_, sizeof(float) * kK);
        std::memcpy(xi, im_, sizeof(float) * kK);
        float energy = 0;
        for (int k = 0; k < kB; ++k) energy += ref_[k] * ref_[k];
        refEnergy_ = energy;
        std::memcpy(prevRef_, ref_, sizeof ref_);
        float *pw = xPow_.data();
        std::fill(pw, pw + kK, 0.0f);
        for (int p = 0; p < partitions_; ++p) {
            const float *pr = &xRe_[(size_t)p * kK], *pi = &xIm_[(size_t)p * kK];
            for (int k = 0; k < kK; ++k) pw[k] += pr[k] * pr[k] + pi[k] * pi[k];
        }
    }
}

void EchoCanceller::runBlock() {
    const float *in = ch_[0].in;
    float inEnergy = 0;
    for (int i = 0; i < kB; ++i) inEnergy += in[i] * in[i];
    processChannel(ch_[0]);
    // A mono mic arrives as identical channels: cancel once.
    if (std::memcmp(ch_[0].in, ch_[1].in, sizeof ch_[0].in) == 0)
        std::memcpy(ch_[1].out, ch_[0].out, sizeof ch_[0].out);
    else
        processChannel(ch_[1]);

    if (++profileCountdown_ >= 375) { // about twice a second at 48 kHz
        profileCountdown_ = 0;
        publishProfile();
    }
    {
        float outEnergy = 0;
        for (int i = 0; i < kB; ++i) outEnergy += ch_[0].out[i] * ch_[0].out[i];
        const Channel &c = ch_[0];
        ++statBlocks_;
        ++sinceReset_;
        cohSum_ += lastCoherence_;
        cohMin_ = std::min(cohMin_, lastCoherence_);
        playingBlocks_ += c.playingHold > 0;
        warmBlocks_ += c.warmUp > 0;
        micSum_ += inEnergy;
        outSum_ += outEnergy;
        if (statBlocks_ >= 1500) {
            const float nb = (float)statBlocks_;
            const auto dB = [](float e) { return 10.0f * std::log10(e / kB + 1e-12f); };
            const float v[kStats] = {cohSum_ / nb, cohMin_, playingBlocks_ / nb, warmBlocks_ / nb, dB(micSum_ / nb),
                                     dB(outSum_ / nb), dB(resetMic_), dB(resetErr_), resetCoh_, (float)sinceReset_,
                                     dB(resetFloor_), dB(resetRef_)};
            for (int i = 0; i < kStats; ++i) stats_[i].store(v[i], std::memory_order_relaxed);
            cohSum_ = micSum_ = outSum_ = 0;
            cohMin_ = 1;
            statBlocks_ = playingBlocks_ = warmBlocks_ = 0;
        }
    }
    if (refEnergy_ > kRefFloor) {
        float outEnergy = 0;
        for (int i = 0; i < kB; ++i) outEnergy += ch_[0].out[i] * ch_[0].out[i];
        dIn_ = 0.97f * dIn_ + 0.03f * inEnergy;
        dOut_ = 0.97f * dOut_ + 0.03f * outEnergy;
        reductionDb_.store(10.0f * std::log10((dIn_ + 1e-12f) / (dOut_ + 1e-12f)), std::memory_order_relaxed);
    }
}

void EchoCanceller::publishProfile() {
    const Channel &c = ch_[0];
    for (int p = 0; p < partitions_; ++p) {
        const float *wr = &c.fgRe[(size_t)p * kK], *wi = &c.fgIm[(size_t)p * kK];
        float e = 0;
        for (int k = 0; k < kK; ++k) e += wr[k] * wr[k] + wi[k] * wi[k];
        profile_[p].store(e, std::memory_order_relaxed);
    }
}

int EchoCanceller::stats(float *out, int maxCount) const {
    const int n = std::min(maxCount, kStats);
    for (int i = 0; i < n; ++i) out[i] = stats_[i].load(std::memory_order_relaxed);
    return n;
}

int EchoCanceller::pathProfile(float *energies, int maxCount) const {
    const int n = std::min(maxCount, partitions_);
    for (int p = 0; p < n; ++p) energies[p] = profile_[p].load(std::memory_order_relaxed);
    return n;
}

void EchoCanceller::echoEstimate(const float *wRe, const float *wIm, float *y) {
    float *yr = tmpRe_, *yi = tmpIm_;
    std::fill(yr, yr + kK, 0.0f);
    std::fill(yi, yi + kK, 0.0f);
    for (int p = 0; p < partitions_; ++p) {
        const int slot = (head_ - p + partitions_) % partitions_;
        const float *xr = &xRe_[(size_t)slot * kK], *xi = &xIm_[(size_t)slot * kK];
        const float *wr = wRe + (size_t)p * kK, *wi = wIm + (size_t)p * kK;
        for (int k = 0; k < kK; ++k) {
            yr[k] += wr[k] * xr[k] - wi[k] * xi[k];
            yi[k] += wr[k] * xi[k] + wi[k] * xr[k];
        }
    }
    // Back to time (Hermitian spectrum of a real signal); the last kB samples are the valid ones (overlap-save).
    for (int k = 0; k < kK; ++k) {
        re_[k] = yr[k];
        im_[k] = yi[k];
    }
    for (int k = kK; k < kN; ++k) {
        re_[k] = yr[kN - k];
        im_[k] = -yi[kN - k];
    }
    fft_.inverse(re_, im_);
    std::memcpy(y, re_ + kB, sizeof(float) * kB);
}

void EchoCanceller::spectrumOfTail(const float *x, float *re, float *im) {
    std::memset(re_, 0, sizeof(float) * kB);
    std::memcpy(re_ + kB, x, sizeof(float) * kB);
    std::memset(im_, 0, sizeof im_);
    fft_.forward(re_, im_);
    std::memcpy(re, re_, sizeof(float) * kK);
    std::memcpy(im, im_, sizeof(float) * kK);
}

/// Keeps one partition's filter to kB taps (the gradient constraint), one partition per call in turn.
void EchoCanceller::constrain(float *wRe, float *wIm) {
    for (int k = 0; k < kK; ++k) {
        re_[k] = wRe[k];
        im_[k] = wIm[k];
    }
    for (int k = kK; k < kN; ++k) {
        re_[k] = wRe[kN - k];
        im_[k] = -wIm[kN - k];
    }
    fft_.inverse(re_, im_);
    std::memset(re_ + kB, 0, sizeof(float) * kB);
    std::memset(im_, 0, sizeof im_);
    fft_.forward(re_, im_);
    std::memcpy(wRe, re_, sizeof(float) * kK);
    std::memcpy(wIm, im_, sizeof(float) * kK);
}

void EchoCanceller::processChannel(Channel &c) {
    const float *d = c.in;
    float fgOut[kB], yb[kB], eb[kB];
    echoEstimate(c.fgRe.data(), c.fgIm.data(), y_);
    for (int i = 0; i < kB; ++i) fgOut[i] = d[i] - y_[i];
    echoEstimate(c.bgRe.data(), c.bgIm.data(), yb);
    for (int i = 0; i < kB; ++i) eb[i] = d[i] - yb[i];

    float sff = 0, sbb = 0, sdd = 0, syf = 0;
    for (int i = 0; i < kB; ++i) {
        sff += fgOut[i] * fgOut[i];
        sbb += eb[i] * eb[i];
        sdd += d[i] * d[i];
        syf += y_[i] * y_[i];
    }
    // Cancelling keeps making the mic clearly louder than it is: the path has changed (the phone was moved, or the
    // audio restarted with a different latency) and the filters are subtracting an echo that isn't there. Start over.
    c.micEnergy = 0.8f * c.micEnergy + 0.2f * sdd;
    c.micSlow = 0.98f * c.micSlow + 0.02f * sdd;
    c.errSlow = 0.98f * c.errSlow + 0.02f * sff;
    c.refSlow = 0.98f * c.refSlow + 0.02f * refEnergy_;
    // Noise floor: follows the mic straight down, creeps back up (about 1 dB a second).
    c.micFloor = c.micFloor <= 0 ? c.micSlow : std::min(c.micSlow, c.micFloor * 1.0003f);
    c.divergeBlocks = c.warmUp == 0 && c.errSlow > 2.0f * c.micSlow && c.micSlow > kAboveFloor * c.micFloor &&
                              c.refSlow > 100.0f * kRefFloor
                          ? c.divergeBlocks + 1
                          : 0;
    if (c.divergeBlocks > kDivergeBlocks) {
        c.divergeBlocks = 0;
        if (&c == &ch_[0]) {
            resetMic_ = c.micSlow;
            resetErr_ = c.errSlow;
            resetFloor_ = c.micFloor;
            resetRef_ = c.refSlow;
            resetCoh_ = lastCoherence_;
            sinceReset_ = 0;
        }
        std::fill(c.fgRe.begin(), c.fgRe.end(), 0.0f);
        std::fill(c.fgIm.begin(), c.fgIm.end(), 0.0f);
        std::fill(c.bgRe.begin(), c.bgRe.end(), 0.0f);
        std::fill(c.bgIm.begin(), c.bgIm.end(), 0.0f);
        c.fgErr = c.bgErr = c.micEnergy;
        c.warmUp = kWarmUpBlocks;
        c.warmUpCap = kWarmUpCapBlocks;
        resetSpectra(c);
        c.playingHold = 0;
        resets_.fetch_add(1, std::memory_order_relaxed);
        std::memcpy(fgOut, d, sizeof fgOut);
        std::memcpy(eb, d, sizeof eb);
        std::memset(yb, 0, sizeof yb);
        sff = sbb = sdd;
    }

    // Is something being played into the mic? Judged by how much of the mic moves in step with an echo estimate:
    // the playback's echo does, even while the filter has learnt only part of the path or the path has changed;
    // something played into the mic doesn't (it isn't correlated with the playback).
    float dRe[kK], dIm[kK], fRe[kK], fIm[kK], bRe[kK], bIm[kK];
    spectrumOfTail(d, dRe, dIm);
    spectrumOfTail(y_, fRe, fIm);
    spectrumOfTail(yb, bRe, bIm);
    float num = 0, den = 0;
    for (int k = 1; k < kCoherenceBins; ++k) {
        constexpr float a = 0.95f, b = 1 - a;
        c.sdd[k] = a * c.sdd[k] + b * (dRe[k] * dRe[k] + dIm[k] * dIm[k]);
        c.syy[k] = a * c.syy[k] + b * (fRe[k] * fRe[k] + fIm[k] * fIm[k]);
        c.sdyRe[k] = a * c.sdyRe[k] + b * (dRe[k] * fRe[k] + dIm[k] * fIm[k]);
        c.sdyIm[k] = a * c.sdyIm[k] + b * (dIm[k] * fRe[k] - dRe[k] * fIm[k]);
        // Weighted by the estimate's power: bins where there is little echo count for little.
        num += (c.sdyRe[k] * c.sdyRe[k] + c.sdyIm[k] * c.sdyIm[k]) / (c.sdd[k] + 1e-20f);
        den += c.syy[k];
    }
    const float coherence = den > 1e-15f ? num / den : 0.0f;
    if (&c == &ch_[0]) lastCoherence_ = coherence;
    if (!holdBlock_ && c.warmUp == 0 && refEnergy_ > kRefFloor && coherence < kPlayingCoherence)
        c.playingHold = kPlayingHoldBlocks;
    const bool playing = c.playingHold > 0;
    if (playing) --c.playingHold;

    if (refEnergy_ > kRefFloor && !playing && !holdBlock_) {
        float eRe[kK], eIm[kK], mu[kK];
        const float *yRe = bRe, *yIm = bIm;
        spectrumOfTail(eb, eRe, eIm);

        if (c.warmUp > 0) {
            // Nothing learnt yet (so no echo estimate to judge by): adapt at full rate.
            std::fill(mu, mu + kK, 1.0f);
            if (c.warmUp > 1 || coherence >= kLearntCoherence || c.warmUpCap <= 1) --c.warmUp;
            --c.warmUpCap;
        } else {
            // Per bin: full rate where the error is mostly echo (the echo estimate is at least as strong), next to
            // nothing where something played into the mic dominates it, so the filter doesn't learn the playing.
            const float rate = kSettledRate;
            for (int k = 0; k < kK; ++k) {
                const float yp = yRe[k] * yRe[k] + yIm[k] * yIm[k];
                const float ep = eRe[k] * eRe[k] + eIm[k] * eIm[k] + 1e-12f;
                mu[k] = rate * std::min(1.0f, yp / ep);
            }
        }

        // Normalized update of the background filter: per bin, by the reference power across the whole filter.
        const float delta = (float)partitions_ * kN * 1e-7f;
        for (int k = 0; k < kK; ++k) mu[k] /= xPow_[(size_t)k] + delta;
        for (int p = 0; p < partitions_; ++p) {
            const int slot = (head_ - p + partitions_) % partitions_;
            const float *xr = &xRe_[(size_t)slot * kK], *xi = &xIm_[(size_t)slot * kK];
            float *wr = &c.bgRe[(size_t)p * kK], *wi = &c.bgIm[(size_t)p * kK];
            for (int k = 0; k < kK; ++k) {
                // conj(X) * E
                const float gr = xr[k] * eRe[k] + xi[k] * eIm[k];
                const float gi = xr[k] * eIm[k] - xi[k] * eRe[k];
                wr[k] += mu[k] * gr;
                wi[k] += mu[k] * gi;
            }
        }
        const size_t q = (size_t)c.constrainNext * kK;
        constrain(&c.bgRe[q], &c.bgIm[q]);
        c.constrainNext = (c.constrainNext + 1) % partitions_;
    }

    // Foreground / background: the foreground filter does the cancelling and only takes on the background one once
    // that one's error is clearly lower; a background filter that has diverged (e.g. adapting to something played
    // into the mic) is put back to the foreground one.
    c.fgErr = 0.8f * c.fgErr + 0.2f * sff;
    c.bgErr = 0.8f * c.bgErr + 0.2f * sbb;
    if (!holdBlock_) c.bgBetter = !playing && c.bgErr < 0.7f * c.fgErr ? c.bgBetter + 1 : 0;
    if (c.bgBetter > (c.warmUp > 0 ? 0 : kBetterForBlocks) && sbb < sff) {
        c.bgBetter = 0;
        std::copy(c.bgRe.begin(), c.bgRe.end(), c.fgRe.begin());
        std::copy(c.bgIm.begin(), c.bgIm.end(), c.fgIm.begin());
        c.fgErr = c.bgErr;
        fgUpdates_.fetch_add(1, std::memory_order_relaxed);
        // Crossfade this block from the old foreground's output to the new one's.
        for (int i = 0; i < kB; ++i) {
            const float w = (float)(i + 1) / kB;
            c.out[i] = fgOut[i] + w * (eb[i] - fgOut[i]);
        }
        return;
    }
    if (c.warmUp == 0 && c.bgErr > 4.0f * c.fgErr) {
        std::copy(c.fgRe.begin(), c.fgRe.end(), c.bgRe.begin());
        std::copy(c.fgIm.begin(), c.fgIm.end(), c.bgIm.begin());
        c.bgErr = c.fgErr;
    }
    std::memcpy(c.out, fgOut, sizeof fgOut);
}

} // namespace sc
