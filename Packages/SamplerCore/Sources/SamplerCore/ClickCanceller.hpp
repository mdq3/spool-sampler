#pragma once
// Takes the metronome click out of the mic while it plays on the built-in speaker.
//
// The engine knows each click exactly: which ping it is (one of three accents, each always the same waveform), how loud,
// and the frame it starts on. Through a fixed speaker-to-mic path, every click of an accent therefore comes back into
// the mic as the same waveform (its echo), scaled by its level. So instead of learning the whole path from a sparse
// reference (which the main EchoCanceller does slowly), this keeps one echo template per accent, per mic channel: the
// mic over the kLen frames from a click's start, per unit of click level. It subtracts each click's template from the
// mic as the click comes back, and after each click refines that accent's template from what was left:
//  - only within the ping's own band and its overtones' (a phone speaker distorts): each update is weighted per frequency by how much of the ping is there (from its
//    exact waveform, and the ping is made smooth so that band is narrow), so the template learns every part of the
//    echo at the same pace, while what is played into the mic outside the band can't get into it;
//  - averaging over the clicks (the first click sets it outright, later ones move it by 1/n, at least 1/8);
//  - only when the band is much louder over the click's window than just before the click, and not while the residue is
//    far above the echo the template expects: not while something is played into the mic in the band (a held note
//    can be in step with the beat, and would otherwise be learnt as part of the echo);
//  - not when something started with the click and is still there at the end of its window, well over what was there
//    before it and the echo the template expects there (the room's reverb): a note played on the beat, near the
//    click's pitch, would pass the check above (the band was quiet before it) and then be taken out of later clicks;
//  - outright when there is nothing else in the band at all and the template is clearly off, so a moved phone is
//    relearnt from the next click of each accent;
//  - starting over when the subtraction keeps making the band louder (the path changed, e.g. the phone moved).
// What is left after that is suppressed: while each click's echo comes back, the mic is cut in narrow bands around the
// ping and its overtones, as far as the residue expected there makes up what is in the band at the time (so a note
// played there, which masks the residue, is left alone).
//
// The click's echo is taken out before the main EchoCanceller (whose reference leaves the click out, so it never has to
// deal with the click), and learnt from after it, once the loops' echo is out too. Sample-by-sample subtraction: no
// added latency. Real-time safe once prepared.

#include "EchoCanceller.hpp" // kB, the delay it adds
#include "FFT.hpp"

#include <atomic>
#include <cstdint>
#include <vector>

namespace sc {

class Clock;

class ClickCanceller {
public:
    static constexpr int kLen = 8192;     // template length: frames from a click's start (latency + ping + room)
    static constexpr int kAccents = 3;    // see Clock::accentOf
    static constexpr int kMaxEvents = 32; // clicks remembered (at most a few are within kLen of now)

    /// Allocates: not on the audio thread. Takes the clicks' pitch and envelope from `clock` (already prepared).
    void prepare(float sr, const Clock &clock);
    /// Audio thread (real-time safe): the click's pitch changed (Clock::setPitch). Rebuilds what follows from it and
    /// starts the templates over.
    void retune(const Clock &clock);

    /// Audio thread: a click of `accent` and peak level `amp` started at engine frame `frame` (on the output).
    void addClick(int64_t frame, int accent, float amp);
    /// Something started playing at `frame` (a loop starting or unmuted): a click whose echo it lands in isn't learnt
    /// from (its sudden start, not yet cancelled, would pass for the click's echo in a quiet band).
    void playbackStarted(int64_t frame) { lastStart_ = frame; }

    /// Audio thread, before the echo canceller: takes the clicks' expected echo out of `n` mic frames in place (r
    /// nullable), the first at engine frame `frame` (the frame of the output rendered alongside it). While inactive
    /// the mic is left alone and nothing is learnt; turning active starts the templates over.
    void subtract(float *l, float *r, int n, int64_t frame, bool active);
    /// Audio thread, after the echo canceller (active only alongside this): the same mic, the loops taken out too, kDelay
    /// frames later. Learns from it, then suppresses what is left of the click in it, in place.
    void observe(float *l, float *r, int n, int64_t frame);
    static constexpr int kDelay = EchoCanceller::kB; // the echo canceller's delay while active
    /// Audio thread: whether the echo of a click not yet cancelled well can be in the mic over `n` frames from `frame`
    /// (where its template has it, or anywhere in kLen before that is learnt).
    bool echoing(int64_t frame, int n) const;

    /// Clicks of `accent` learnt from on channel `ch` since the templates last started over (tests).
    int learnt(int ch, int accent) const { return count_[ch][accent]; }
    int resets() const { return resets_; }
    /// Diagnostics, any thread (published by the audio thread after each observe()): [clicks learnt per accent on
    /// channel 0 (3), resets, last click's band level after vs before it (dB), last residue vs expected echo (dB),
    /// clicks skipped, what started on the last click and stayed vs its window (dB)].
    static constexpr int kStats = 8;
    int stats(float *out, int maxCount) const;

private:
    struct Event {
        int64_t t = 0;
        int accent = 0;
        float amp = 0;
        bool learnt = true; // amp 0: a free slot
        float depth = -1;   // unlearnt accent: how far the suppressor cuts over its window (0..1), -1 until judged
    };
    struct Biquad {
        float b0, b1, b2, a1, a2;
        float run(float x, float *z) const { // transposed direct form II, z[2]
            const float y = b0 * x + z[0];
            z[0] = b1 * x - a1 * y + z[1];
            z[1] = b2 * x - a2 * y;
            return y;
        }
    };
    static constexpr int kHarmonics = 4; // the ping and its overtones learnt and suppressed
    static constexpr int kRing = 16384; // mic history, > kPre + kLen + kDelay + a render block
    static constexpr int kRingMask = kRing - 1;

    void reset();
    void learn(const Event &e, int64_t nextStart, int channels);
    /// Whether something played into the mic started with the click `e` (in the band it learns, over a window of `w`
    /// frames) and is still there at the window's end: then it isn't the click's echo, and isn't learnt from.
    bool startedOnClick(const Event &e, int w, int ch);
    void suppress(float **chans, int n, int64_t first);
    float bandRun(int accent, int which, float x); // the accent's band-pass on the residue (0) or the prediction (1)

    float sr_ = 48000;
    bool active_ = false;
    Event events_[kMaxEvents];
    std::vector<float> tmpl_[2][kAccents];
    std::vector<float> micRing_[2], resRing_[2], predRing_[2];
    static constexpr int kN = 2 * kLen; // FFT size: a window plus room for the weighting's spread
    FFT fft_;
    std::vector<float> re_, im_, re2_, im2_;
    std::vector<float> weight_[kAccents]; // per FFT bin: the ping's power / (that + a floor), 0..1
    float bp_[kAccents][4] = {};          // band-pass biquad per accent (RBJ, 0 dB peak): b0, b2 (b1 = 0), a1, a2
    /// Mean energy of `ring` over `n` frames from `from`, through the accent's band-pass.
    double bandEnergy(const std::vector<float> &ring, int64_t from, int n, int accent) const;
    int count_[2][kAccents] = {};
    int diverge_[2] = {};
    int resets_ = 0;
    int64_t lastStereo_ = 0; // end of the latest block whose two mic channels differed
    int64_t lastStart_ = INT64_MIN / 2; // when playback last started (playbackStarted)
    int extentLo_[kAccents] = {}, extentHi_[kAccents] = {}; // where each template's echo is (channel 0)
    bool good_[kAccents] = {};                               // the accent's echo is cancelled well (channel 0)
    float resFrac_[kAccents] = {1, 1, 1};                    // share of the echo's energy cancelling leaves
    // Residue suppressor: per accent, a peaking cut around the ping and each overtone (below Nyquist's margin), faded in
    // by cutGain_.
    Biquad cut_[kAccents][kHarmonics] = {};
    int cutCount_[kAccents] = {};
    float cutState_[2][kAccents][kHarmonics][2] = {};
    std::vector<float> envPower_; // the click envelope's power spectrum (retune's scratch)
    float cutGain_[kAccents] = {};
    float bandState_[kAccents][2][2] = {};       // band-pass states: residue, prediction
    float bandEnergy_[kAccents] = {}, predEnergy_[kAccents] = {}; // their smoothed energies
    float lastCleanDb_ = 0, lastResDb_ = 0, lastOnsetDb_ = -140;
    int skipped_ = 0;
    std::atomic<float> statsOut_[kStats] = {};
    void publishStats();
};

} // namespace sc
