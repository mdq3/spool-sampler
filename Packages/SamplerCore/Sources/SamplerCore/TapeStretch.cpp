#include "TapeStretch.hpp"

#include "DSP.hpp"
#include "ThirdParty/signalsmith-stretch.h"

#include <algorithm>
#include <cmath>
#include <vector>

namespace sc {

using Stretch = signalsmith::stretch::SignalsmithStretch<float>;

struct TapeStretch::Impl {
    // Seeded: the default constructor asks std::random_device.
    Stretch s[2]{Stretch(0x5eed1), Stretch(0x5eed2)};
    int cur = 0;      // the stretcher heard now
    int fadeLeft = 0; // frames left of the outgoing one (the other) fading out
    bool primed = false;
    std::vector<float> tmpL, tmpR; // the outgoing stretcher's block while it fades (kBlock each)
};

TapeStretch::TapeStretch() : impl_(std::make_unique<Impl>()) {}
TapeStretch::~TapeStretch() = default;

void TapeStretch::prepare(float sampleRate, float blockSeconds, float intervalSeconds) {
    for (auto &s : impl_->s) {
        // Split computation spreads each spectrum's work over its interval instead of one burst (an interval more
        // latency, which the lookahead covers).
        s.configure(2, (int)(sampleRate * blockSeconds), (int)(sampleRate * intervalSeconds), true);
        s.reset();
    }
    lookahead_ = impl_->s[0].inputLatency() + impl_->s[0].outputLatency();
    inputLatency_ = impl_->s[0].inputLatency();
    impl_->tmpL.assign(kBlock, 0.0f);
    impl_->tmpR.assign(kBlock, 0.0f);
    impl_->cur = 0;
    impl_->fadeLeft = 0;
    impl_->primed = false;
}

void TapeStretch::reset() {
    impl_->fadeLeft = 0;
    impl_->primed = false;
}

void TapeStretch::startCold(float transpose) {
    Impl &m = *impl_;
    m.s[m.cur].reset();
    m.s[m.cur].setTransposeFactor(transpose);
    m.fadeLeft = 0;
    m.primed = true;
}

void TapeStretch::restart(const float *l, const float *r, float transpose) {
    Impl &m = *impl_;
    const int next = 1 - m.cur;
    const float *in[2] = {l, r};
    m.s[next].setTransposeFactor(transpose);
    m.s[next].outputSeek(in, lookahead_);
    // Only fade from what was playing: after a reset there is nothing to hear.
    m.fadeLeft = m.primed ? kFade : 0;
    m.cur = next;
    m.primed = true;
}

void TapeStretch::process(const float *inL, const float *inR, float *outL, float *outR, int n, float transpose) {
    Impl &m = *impl_;
    if (!m.primed) {
        std::fill(outL, outL + n, 0.0f);
        std::fill(outR, outR + n, 0.0f);
        return;
    }
    const float *in[2] = {inL, inR};
    float *out[2] = {outL, outR};
    m.s[m.cur].setTransposeFactor(transpose);
    m.s[m.cur].process(in, n, out, n);
    if (m.fadeLeft > 0) {
        Stretch &old = m.s[1 - m.cur];
        old.setTransposeFactor(transpose);
        float *tmp[2] = {m.tmpL.data(), m.tmpR.data()};
        old.process(in, n, tmp, n);
        for (int i = 0; i < n && m.fadeLeft > 0; ++i, --m.fadeLeft) {
            // Equal-power: the two read the same tape around the same place, but not in phase.
            const float x = (float)m.fadeLeft / (float)kFade; // 1 → 0: the old one's share
            const float gOld = std::sin(0.5f * kPi * x), gNew = std::cos(0.5f * kPi * x);
            outL[i] = outL[i] * gNew + m.tmpL[(size_t)i] * gOld;
            outR[i] = outR[i] * gNew + m.tmpR[(size_t)i] * gOld;
        }
    }
}

} // namespace sc
