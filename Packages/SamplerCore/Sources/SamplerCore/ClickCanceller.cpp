#include "ClickCanceller.hpp"

#include "Clock.hpp"

#include <algorithm>
#include <cmath>
#include <cstring>

namespace sc {

namespace {
constexpr float kFloor = 1e-4f;       // the ping's power (from its peak) where learning slows to half: -40 dB
constexpr int kTrusted = 4;           // clicks learnt before the near-end and divergence checks apply
constexpr float kNearEnd = 4.0f;      // residue this many times the expected echo energy: something is being played
constexpr float kDiverge = 2.0f;      // residue this many times the band's energy before subtracting: worse than nothing
constexpr int kDivergeClicks = 3;     // ... for this many clicks in a row: start over
constexpr float kMinRate = 1.0f / 8.0f;
constexpr float kClean = 4.0f;        // the band this much louder after a click than before it: the echo dominates
constexpr float kVeryClean = 1000.0f; // ... this much: nothing else there at all
constexpr float kGood = 0.01f;        // residue this far below the expected echo (-20 dB): cancelled well
constexpr int kPre = 4096;            // frames before a click to measure the band in
// Something started on the click and still there at the end of its window: the band (as learnt, its weighting) over the
// window's last quarter this much louder than what was there before the click plus the echo the template expects there
// (a room's reverb of the click), and not negligible against the window's mean.
constexpr float kOnsetNew = 10.0f;    // +10 dB
constexpr float kOnset = 1e-3f;       // -30 dB against the window
constexpr int kGuard = 1024;          // frames kept clear of the click and the window's end (the weighting's smear)
// Residue suppression: the cut around the ping and its overtones while a click's echo comes back, its width, and the
// fade in and out of it.
constexpr float kCutDb = -30.0f;
constexpr float kCutWidthHz = 200.0f;
constexpr int kRamp = 240;            // fade out (5 ms)
constexpr int kRampUp = 48;           // fade in (1 ms)
constexpr float kTrack = 1.0f / 144;  // the band levels' smoothing (3 ms)
constexpr float kQuietBand = 1e-6f;   // the band's mean energy before an unlearnt click, below which it is cut (-60 dB: well over a phone mic's noise there, about -77 dB)
} // namespace

void ClickCanceller::prepare(float sr, const Clock &clock) {
    sr_ = sr;
    for (int ch = 0; ch < 2; ++ch) {
        for (auto &t : tmpl_[ch]) t.assign(kLen, 0.0f);
        micRing_[ch].assign(kRing, 0.0f);
        resRing_[ch].assign(kRing, 0.0f);
        predRing_[ch].assign(kRing, 0.0f);
    }
    fft_.init(kN);
    re_.assign(kN, 0.0f);
    im_.assign(kN, 0.0f);
    re2_.assign(kN, 0.0f);
    im2_.assign(kN, 0.0f);
    envPower_.assign((size_t)kN / 2 + 1, 0.0f);
    for (auto &w : weight_) w.assign(kN, 0.0f);
    active_ = false;
    retune(clock);
    resets_ = 0;
    publishStats();
}

void ClickCanceller::retune(const Clock &clock) {
    // The click's envelope's power spectrum: the ping's spectrum is this, centred on its pitch.
    std::fill(re_.begin(), re_.end(), 0.0f);
    std::fill(im_.begin(), im_.end(), 0.0f);
    std::copy(clock.clickEnvelope(), clock.clickEnvelope() + std::min(clock.clickLength(), kLen), re_.begin());
    fft_.forward(re_.data(), im_.data());
    for (int k = 0; k <= kN / 2; ++k)
        envPower_[(size_t)k] = re_[(size_t)k] * re_[(size_t)k] + im_[(size_t)k] * im_[(size_t)k];
    // How far from its pitch the ping's spectrum matters (weights below 0.1% past it).
    int reach = kN / 2;
    while (reach > 1 && envPower_[(size_t)reach] < 1e-7f * envPower_[0]) --reach;
    const float A = std::pow(10.0f, kCutDb / 40.0f);

    for (int a = 0; a < kAccents; ++a) {
        const float pitch = clock.clickPitch(a);
        // Per bin: the ping's power there, or around one of its overtones (a phone speaker distorts: they come back
        // too), each overtone as strong as the ping itself so it is learnt as fast.
        const float peak = envPower_[0];
        auto &weight = weight_[a];
        std::fill(weight.begin(), weight.end(), 0.0f);
        for (int h = 1; h <= kHarmonics && h * pitch < 0.45f * sr_; ++h) {
            const int centre = (int)std::lround(h * pitch * kN / sr_);
            for (int k = std::max(1, centre - reach); k <= std::min(kN / 2, centre + reach); ++k) {
                const float pw = envPower_[(size_t)std::abs(k - centre)];
                const float w = peak > 0 ? pw / (pw + kFloor * peak) : 0.0f;
                weight[(size_t)k] = std::max(weight[(size_t)k], w);
            }
        }
        for (int k = 1; k < kN / 2; ++k) weight[(size_t)(kN - k)] = weight[(size_t)k];

        // The suppressor's cuts: a peaking cut (RBJ) around the ping and each overtone, in series.
        int n = 0;
        for (int h = 1; h <= kHarmonics && h * pitch < 0.45f * sr_; ++h) {
            const float f = h * pitch;
            const float w0 = 2.0f * 3.14159265f * f / sr_;
            const float alpha = std::sin(w0) / (2.0f * f / kCutWidthHz);
            const float a0 = 1.0f + alpha / A;
            cut_[a][n++] = Biquad{(1.0f + alpha * A) / a0, -2.0f * std::cos(w0) / a0, (1.0f - alpha * A) / a0,
                                  -2.0f * std::cos(w0) / a0, (1.0f - alpha / A) / a0};
        }
        cutCount_[a] = n;
        // A wide band-pass around the pitch, for measuring the band cheaply (learning's gate, the suppressor's judging).
        const float w0 = 2.0f * 3.14159265f * pitch / sr_;
        const float alpha = std::sin(w0) / (2.0f * pitch / 500.0f);
        const float a0 = 1.0f + alpha;
        bp_[a][0] = alpha / a0;
        bp_[a][1] = -alpha / a0;
        bp_[a][2] = -2.0f * std::cos(w0) / a0;
        bp_[a][3] = (1.0f - alpha) / a0;
    }
    reset();
}

void ClickCanceller::reset() {
    for (int ch = 0; ch < 2; ++ch) {
        for (auto &t : tmpl_[ch]) std::fill(t.begin(), t.end(), 0.0f);
        for (int a = 0; a < kAccents; ++a) count_[ch][a] = 0;
        diverge_[ch] = 0;
    }
    for (bool &g : good_) g = false;
    for (auto &e : events_) e = Event{};
    std::memset(cutState_, 0, sizeof(cutState_));
    std::memset(bandState_, 0, sizeof(bandState_));
    for (float &v : bandEnergy_) v = 0;
    for (float &v : predEnergy_) v = 0;
    for (float &g : cutGain_) g = 0;
    for (float &f : resFrac_) f = 1;
    publishStats();
}

void ClickCanceller::addClick(int64_t frame, int accent, float amp) {
    if (accent < 0 || accent >= kAccents || amp <= 0) return;
    // A free slot, else the oldest click.
    Event *slot = &events_[0];
    for (auto &e : events_) {
        if (e.learnt && e.t + kLen <= frame) {
            slot = &e;
            break;
        }
        if (e.t < slot->t) slot = &e;
    }
    *slot = Event{frame, accent, amp, false};
}

void ClickCanceller::subtract(float *l, float *r, int n, int64_t frame, bool active) {
    if (active != active_) {
        active_ = active;
        if (active) reset(); // a new route: the old path no longer holds
    }
    if (!active_) return;

    // The clicks whose echo can be in this block.
    const Event *live[kMaxEvents];
    int nLive = 0;
    for (const auto &e : events_)
        if (e.amp > 0 && e.t < frame + n && e.t + kLen > frame) live[nLive++] = &e;

    float *chans[2] = {l, r};
    for (int ch = 0; ch < 2; ++ch) {
        float *x = chans[ch];
        if (!x) continue;
        for (int i = 0; i < n; ++i) {
            const int64_t t = frame + i;
            float pred = 0;
            for (int k = 0; k < nLive; ++k) {
                const int64_t j = t - live[k]->t;
                if (j >= 0 && j < kLen) pred += live[k]->amp * tmpl_[ch][live[k]->accent][(size_t)j];
            }
            predRing_[ch][(size_t)(t & kRingMask)] = pred;
            x[i] -= pred;
        }
    }
}

void ClickCanceller::observe(float *l, float *r, int n, int64_t frame) {
    if (!active_) return;
    // These frames left subtract() kDelay frames ago.
    const int64_t first = frame - kDelay;
    float *chans[2] = {l, r};
    for (int ch = 0; ch < 2; ++ch) {
        const float *x = chans[ch];
        if (!x) continue;
        for (int i = 0; i < n; ++i) {
            const size_t k = (size_t)((first + i) & kRingMask);
            resRing_[ch][k] = x[i];
            micRing_[ch][k] = x[i] + predRing_[ch][k]; // the mic with the loops (but not the click) taken out
        }
    }

    // A mono mic comes in as two identical channels: then one is learnt and copied to the other.
    if (r && std::memcmp(l, r, sizeof(float) * (size_t)n) != 0) lastStereo_ = first + n;

    // Learn from the clicks whose window has now come back whole.
    const int64_t end = first + n;
    for (auto &e : events_) {
        if (e.learnt || e.t + kLen > end) continue;
        int64_t next = e.t + kLen;
        for (const auto &o : events_)
            if (o.amp > 0 && o.t > e.t && o.t < next) next = o.t;
        e.learnt = true;
        if (lastStart_ >= e.t - kPre && lastStart_ < next) continue; // playback started around it: not learnt from
        const bool mono = !r || lastStereo_ <= e.t - kPre;
        learn(e, next, mono ? 1 : 2);
        if (r && mono) {
            tmpl_[1][e.accent] = tmpl_[0][e.accent]; // same size: no allocation
            count_[1][e.accent] = count_[0][e.accent];
        }
    }

    suppress(chans, n, first);
    publishStats();
}

void ClickCanceller::suppress(float **chans, int n, int64_t first) {
    // A click of an accent not learnt yet: nothing to judge its residue by but the band just before it. Cut all the way
    // if that is quiet (judged once, as the click starts), otherwise leave it.
    for (auto &e : events_) {
        if (e.amp <= 0 || e.depth >= 0 || e.t > first + n) continue;
        e.depth = count_[0][e.accent] > 0 ? 0.0f
                  : (bandEnergy(resRing_[0], e.t - kPre, kPre, e.accent) < kQuietBand ? 1.0f : 0.0f);
    }

    float window[kAccents] = {};
    for (int i = 0; i < n; ++i) {
        const int64_t t = first + i;
        if ((i & 31) == 0) { // the unlearnt clicks' windows, every 32 frames
            for (float &w : window) w = 0;
            for (const auto &e : events_)
                if (e.amp > 0 && e.depth > 0 && t + 32 > e.t - kRamp && t < e.t + kLen)
                    window[e.accent] = std::max(window[e.accent], e.depth);
        }
        const float res = chans[0][i], pred = predRing_[0][(size_t)(t & kRingMask)];
        for (int a = 0; a < kAccents; ++a) {
            // In the accent's band, now: what is there (the residue, and whatever is played) against the residue
            // expected (the echo subtracted, times how much of it cancelling leaves). Cut as far as the residue makes
            // up what is there: not at all where something played masks it.
            const float br = bandRun(a, 0, res), bp = bandRun(a, 1, pred);
            bandEnergy_[a] += kTrack * (br * br - bandEnergy_[a]);
            predEnergy_[a] += kTrack * (bp * bp - predEnergy_[a]);
            float target = window[a];
            if (count_[0][a] > 0)
                target = std::max(target, std::min(1.0f, resFrac_[a] * predEnergy_[a] / (bandEnergy_[a] + 1e-14f)));
            float &g = cutGain_[a];
            g = target > g ? std::min(target, g + 1.0f / kRampUp) : std::max(target, g - 1.0f / kRamp);
        }
        for (int ch = 0; ch < 2; ++ch) {
            float *x = chans[ch];
            if (!x) continue;
            const float dry = x[i];
            float y = dry;
            for (int a = 0; a < kAccents; ++a) {
                // The cuts run all the time (so they are settled when needed) and are faded in by the gain.
                float c = dry;
                for (int h = 0; h < cutCount_[a]; ++h) c = cut_[a][h].run(c, cutState_[ch][a][h]);
                y += cutGain_[a] * (c - dry);
            }
            x[i] = y;
        }
    }
}

float ClickCanceller::bandRun(int a, int which, float x) {
    float *z = bandState_[a][which];
    const float y = bp_[a][0] * x + z[0];
    z[0] = -bp_[a][2] * y + z[1];
    z[1] = bp_[a][1] * x - bp_[a][3] * y;
    return y;
}

bool ClickCanceller::echoing(int64_t frame, int n) const {
    if (!active_) return false;
    for (const auto &e : events_) {
        if (e.amp <= 0 || good_[e.accent]) continue; // cancelled well: what is left is too faint to matter
        const bool known = count_[0][e.accent] > 0;
        const int64_t lo = e.t + (known ? extentLo_[e.accent] : 0), hi = e.t + (known ? extentHi_[e.accent] : kLen);
        if (lo < frame + n && hi > frame) return true;
    }
    return false;
}

void ClickCanceller::publishStats() {
    const float v[kStats] = {(float)count_[0][0], (float)count_[0][1], (float)count_[0][2], (float)resets_,
                             lastCleanDb_,        lastResDb_,          (float)skipped_,     lastOnsetDb_};
    for (int i = 0; i < kStats; ++i) statsOut_[i].store(v[i], std::memory_order_relaxed);
}

int ClickCanceller::stats(float *out, int maxCount) const {
    const int n = std::min(maxCount, kStats);
    for (int i = 0; i < n; ++i) out[i] = statsOut_[i].load(std::memory_order_relaxed);
    return n;
}

double ClickCanceller::bandEnergy(const std::vector<float> &ring, int64_t from, int n, int accent) const {
    const float b0 = bp_[accent][0], b2 = bp_[accent][1], a1 = bp_[accent][2], a2 = bp_[accent][3];
    float x1 = 0, x2 = 0, y1 = 0, y2 = 0;
    double e = 0;
    for (int i = 0; i < n; ++i) {
        const float x = ring[(size_t)((from + i) & kRingMask)];
        const float y = b0 * x + b2 * x2 - a1 * y1 - a2 * y2;
        x2 = x1;
        x1 = x;
        y2 = y1;
        y1 = y;
        e += (double)y * y;
    }
    return e / std::max(1, n);
}

bool ClickCanceller::startedOnClick(const Event &e, int w, int ch) {
    // Needs a window long enough for the echo to have died down over its last quarter (the ping, the round trip and the
    // room's first reflections are over by then), and the accent learnt: its template is what tells the room's reverb
    // of the click, which can still be there, from something played.
    if (w < kLen || count_[ch][e.accent] == 0) return false;
    const int pre = kPre, len = pre + w;
    // From the mic with the loops taken out but not the click: what the template takes out (and anything it holds that
    // isn't the echo) mustn't count.
    std::fill(re2_.begin(), re2_.end(), 0.0f);
    std::fill(im2_.begin(), im2_.end(), 0.0f);
    for (int j = 0; j < len; ++j) re2_[(size_t)j] = micRing_[ch][(size_t)((e.t - pre + j) & kRingMask)];
    fft_.forward(re2_.data(), im2_.data());
    const auto &weight = weight_[e.accent];
    for (int k = 0; k < kN; ++k) {
        re2_[(size_t)k] *= weight[(size_t)k];
        im2_[(size_t)k] *= weight[(size_t)k];
    }
    fft_.inverse(re2_.data(), im2_.data());
    auto mean = [&](int from, int to) {
        double sum = 0;
        for (int j = from; j < to; ++j) sum += (double)re2_[(size_t)j] * re2_[(size_t)j];
        return sum / std::max(1, to - from);
    };
    const int tailFrom = pre + w - w / 4, tailTo = len - kGuard;
    const double before = mean(0, pre - kGuard), whole = mean(pre, len), tail = mean(tailFrom, tailTo);
    double echo = 0; // the echo expected over the tail (the template is learnt within the band already)
    for (int j = tailFrom; j < tailTo; ++j) {
        const double p = predRing_[ch][(size_t)((e.t - pre + j) & kRingMask)];
        echo += p * p;
    }
    echo /= std::max(1, tailTo - tailFrom);
    const double started = tail - before - echo;
    if (ch == 0) lastOnsetDb_ = (float)(10 * std::log10((std::max(0.0, started) + 1e-14) / (whole + 1e-14)));
    return tail > kOnsetNew * (before + echo) && started > kOnset * whole;
}

void ClickCanceller::learn(const Event &e, int64_t nextStart, int channels) {
    // Only up to the next click: past it, its own echo is in the residue too.
    const int w = (int)std::min<int64_t>(kLen, nextStart - e.t);
    if (w <= 0) return;
    const auto &weight = weight_[e.accent];
    for (int ch = 0; ch < channels; ++ch) {
        double eMic = 0;
        std::fill(re_.begin(), re_.end(), 0.0f);
        std::fill(im_.begin(), im_.end(), 0.0f);
        for (int j = 0; j < w; ++j) {
            const size_t k = (size_t)((e.t + j) & kRingMask);
            re_[(size_t)j] = resRing_[ch][k];
            eMic += (double)micRing_[ch][k] * micRing_[ch][k];
        }
        fft_.forward(re_.data(), im_.data());
        // The residue within the ping's band (Parseval: the spectrum's energy is kN times the signal's).
        double eRes = 0;
        for (int k = 0; k < kN; ++k)
            eRes += (double)weight[(size_t)k] * ((double)re_[(size_t)k] * re_[(size_t)k] + (double)im_[(size_t)k] * im_[(size_t)k]);
        eRes /= kN;
        auto &tm = tmpl_[ch][e.accent];
        double ePred = 0;
        for (int j = 0; j < w; ++j) {
            const double p = (double)e.amp * tm[(size_t)j];
            ePred += p * p;
        }
        int &n = count_[ch][e.accent];
        // How much louder the band is over the click's window than just before it (what's left there after the
        // earlier clicks are taken out): something played into the mic in the band makes the two alike.
        const double before = bandEnergy(resRing_[ch], e.t - kPre, kPre, e.accent);
        const double clean = bandEnergy(micRing_[ch], e.t, w, e.accent) / (before + 1e-14);
        if (ch == 0) {
            lastCleanDb_ = (float)(10 * std::log10(clean + 1e-12));
            lastResDb_ = (float)(10 * std::log10((eRes + 1e-14) / (ePred + 1e-14)));
            // Well cancelled: trusted, and the residue in the band far below the echo (or, while something is played
            // over it, as it was).
            if (n < kTrusted || (eRes < kNearEnd * ePred && eRes > kGood * ePred)) good_[e.accent] = false;
            else if (eRes <= kGood * ePred) good_[e.accent] = true;
        }
        if (n >= kTrusted) {
            if (eRes > kDiverge * eMic + 1e-12) { // cancelling made it louder: the path has changed
                if (++diverge_[ch] >= kDivergeClicks) {
                    for (auto &t : tmpl_[ch]) std::fill(t.begin(), t.end(), 0.0f);
                    for (int a = 0; a < kAccents; ++a) count_[ch][a] = 0;
                    diverge_[ch] = 0;
                    if (ch == 0)
                        for (bool &g : good_) g = false;
                    ++resets_;
                }
                continue;
            }
            diverge_[ch] = 0;
            if (eRes > kNearEnd * ePred) { // something is being played: leave the template be
                ++skipped_;
                continue;
            }
        }
        if (clean < kClean || startedOnClick(e, w, ch)) {
            ++skipped_;
            continue;
        }
        // How much of the echo cancelling leaves, from a click with little else in the band (for the suppressor).
        if (ch == 0 && n > 0 && ePred > 0) resFrac_[e.accent] = (float)std::min(1.0, eRes / ePred);
        for (int k = 0; k < kN; ++k) {
            re_[(size_t)k] *= weight[(size_t)k];
            im_[(size_t)k] *= weight[(size_t)k];
        }
        fft_.inverse(re_.data(), im_.data());
        // Nothing else in the band and the template clearly off (a moved phone): take this click's echo as it is.
        const bool replace = clean > kVeryClean && eRes > kGood * ePred;
        const float rate = (replace ? 1.0f : std::max(1.0f / (float)(n + 1), kMinRate)) / e.amp;
        for (int j = 0; j < w; ++j) tm[(size_t)j] += rate * re_[(size_t)j];
        n = std::min(n + 1, 1 << 20);
        if (ch == 0) {
            // Where the echo is: the span holding all but 1% of the template's energy.
            double total = 0;
            for (float v : tm) total += (double)v * v;
            double acc = 0;
            int lo = 0, hi = kLen;
            for (int j = 0; j < kLen; ++j) {
                acc += (double)tm[(size_t)j] * tm[(size_t)j];
                if (acc < 0.005 * total) lo = j + 1;
                if (acc <= 0.995 * total) hi = j + 1;
            }
            extentLo_[e.accent] = std::max(0, lo - 64);
            extentHi_[e.accent] = std::min(kLen, hi + 64);
        }
    }
}

} // namespace sc
