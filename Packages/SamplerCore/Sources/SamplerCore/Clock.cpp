#include "Clock.hpp"

#include <algorithm>
#include <cmath>

namespace sc {

namespace {
constexpr double kTwoPi = 6.283185307179586;
// Click pitch and loudness per accent (downbeat, group start, other beat).
constexpr float kClickHz[3] = {1760.0f, 1320.0f, 880.0f};
constexpr float kClickGain[3] = {1.0f, 0.8f, 0.6f};
// The ping's envelope: a Gaussian rise (2 ms) to its peak at 6 ms, then a Gaussian fall (8 ms). Smooth all through, so
// its spectrum stays close around its pitch, which is what lets ClickCanceller learn it quickly from the mic.
constexpr float kRiseSigma = 0.002f, kFallSigma = 0.008f, kPeakAt = 3 * kRiseSigma;
} // namespace

float Clock::clickPitch(int accent) { return kClickHz[accent]; }

void Clock::prepare(float sr) {
    sr_ = sr;
    running_ = ringing_ = false;
    inBeat_ = 0;
    beat_ = bar_ = 0;
    const int len = (int)((kPeakAt + 4 * kFallSigma) * sr);
    for (int a = 0; a < kAccents; ++a) {
        wave_[a].assign((size_t)len, 0.0f);
        for (int i = 0; i < len; ++i) {
            const float t = (float)i / sr - kPeakAt;
            const float sigma = t < 0 ? kRiseSigma : kFallSigma;
            const float env = std::exp(-0.5f * (t / sigma) * (t / sigma));
            wave_[a][(size_t)i] = kClickGain[a] * env * (float)std::sin(kTwoPi * kClickHz[a] * i / sr);
        }
    }
    runningOut.store(false, std::memory_order_relaxed);
    clickingOut.store(false, std::memory_order_relaxed);
}

int64_t Clock::beatFrames(float sr, float bpm, bool eighths) {
    const double quarter = 60.0 * (double)sr / std::max(1.0, (double)bpm);
    return std::max<int64_t>(1, (int64_t)std::llround(eighths ? quarter * 0.5 : quarter));
}

int Clock::accentOf(int beat, int beatsPerBar, bool eighths) {
    if (beat == 0) return 0;
    const bool compound = eighths && beatsPerBar > 3 && beatsPerBar % 3 == 0;
    return compound && beat % 3 == 0 ? 1 : 2;
}

void Clock::trigger(int accent, float amp) {
    ringing_ = true;
    voice_ = accent;
    voiceAmp_ = amp;
    age_ = 0;
}

void Clock::process(float *click, int n, bool run, bool audible, float bpm, int beatsPerBar, bool eighths,
                    float level, float gain) {
    beatsPerBar = std::max(1, beatsPerBar);
    const int64_t len = beatFrames(sr_, bpm, eighths);
    if (run && !running_) {
        running_ = true;
        inBeat_ = 0;
        beat_ = bar_ = 0;
        beatLen_ = len;
    } else if (!run) {
        running_ = false;
    }
    if (running_) {
        if (len != beatLen_) { // tempo change: keep the place within the beat
            inBeat_ = std::min(len - 1, inBeat_ * len / beatLen_);
            beatLen_ = len;
        }
        if (beat_ >= beatsPerBar) beat_ %= beatsPerBar; // the bar got shorter
    }

    const float amp = 0.8f * level * level * gain;
    onsetCount_ = 0;
    downbeat_ = beatStart_ = -1;
    for (int i = 0; i < n; ++i) {
        if (running_) {
            if (inBeat_ == 0 && beatStart_ < 0) beatStart_ = i;
            if (inBeat_ == 0 && beat_ == 0) downbeat_ = i;
            if (inBeat_ == 0 && audible) {
                const int accent = accentOf(beat_, beatsPerBar, eighths);
                trigger(accent, amp);
                if (onsetCount_ < kMaxOnsets && amp > 0) onsets_[onsetCount_++] = Onset{i, accent, amp};
            }
            if (++inBeat_ >= beatLen_) {
                inBeat_ = 0;
                if (++beat_ >= beatsPerBar) {
                    beat_ = 0;
                    ++bar_;
                }
            }
        }
        if (ringing_) {
            const auto &w = wave_[voice_];
            click[i] += voiceAmp_ * w[(size_t)age_];
            if (++age_ >= (int)w.size()) ringing_ = false;
        }
    }

    runningOut.store(running_, std::memory_order_relaxed);
    clickingOut.store(running_ && audible, std::memory_order_relaxed);
    barOut.store(bar_, std::memory_order_relaxed);
    beatOut.store(beat_, std::memory_order_relaxed);
    beatsPerBarOut.store(beatsPerBar, std::memory_order_relaxed);
    phaseOut.store(running_ ? (float)((double)inBeat_ / (double)beatLen_) : 0.0f, std::memory_order_relaxed);
}

} // namespace sc
