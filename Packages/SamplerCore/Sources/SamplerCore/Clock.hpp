#pragma once

#include <atomic>
#include <cstdint>
#include <vector>

namespace sc {

/// The shared tempo clock and its metronome click. Audio thread, apart from the telemetry atomics.
///
/// A beat (one click: a quarter note, or an eighth in x/8 meters) is a whole number of frames, so a bar is too, and a
/// loop a whole number of bars long never drifts from the clock. The clock starts from bar 0, beat 0 when it is asked
/// to run, and stops (forgetting where it was) when it isn't.
class Clock {
public:
    void prepare(float sr);

    /// Runs `n` frames. `run` starts or stops the clock (at the block start); while it runs, each beat starts with a
    /// click when `audible`. The click (mono, `level` 0..1, times `gain`) is added to `click`; each click keeps the
    /// level it started with, and one still ringing finishes even if the clock stops.
    void process(float *click, int n, bool run, bool audible, float bpm, int beatsPerBar, bool eighths, float level,
                 float gain = 1);

    /// Frames per beat (whole frames, at least 1).
    static int64_t beatFrames(float sr, float bpm, bool eighths);
    /// What a beat's click sounds like: 0 the downbeat, 1 the start of a group of three in compound meters
    /// (6/8, 9/8, 12/8), 2 any other beat.
    static int accentOf(int beat, int beatsPerBar, bool eighths);

    static constexpr int kAccents = 3;
    static constexpr int kMinSemitones = -12, kMaxSemitones = 12; // SC_G_CLICK_PITCH

    /// Audio thread: transposes the click by `semitones`. Real-time safe (the waves are preallocated); waits while a
    /// click rings (returns false until it is done). Returns true when it changed the click.
    bool setPitch(int semitones);
    int semitones() const { return semitones_; }

    /// The click of an accent at level 1 (as added to the output, times the level's amp): `clickLength()` frames. Each
    /// is a sine at `clickPitch` under one smooth envelope (`clickEnvelope`, peak 1).
    const float *clickWave(int accent) const { return wave_[accent].data(); }
    int clickLength() const { return len_; }
    float clickPitch(int accent) const;
    const float *clickEnvelope() const { return env_.data(); }

    /// The clicks started by the last process(): frame offset in that block, accent, and level (times clickWave).
    struct Onset {
        int offset;
        int accent;
        float amp;
    };
    int onsetCount() const { return onsetCount_; }
    /// Where the last process() crossed a downbeat (frame offset in that block), heard or not; -1 if it didn't.
    int downbeat() const { return downbeat_; }
    /// Where the last process() crossed the start of a beat (any, the downbeat too); -1 if it didn't.
    int beatStart() const { return beatStart_; }
    bool running() const { return running_; }
    /// While it runs: where the last process() began, in quarter notes since the clock started (the grid tempo-synced
    /// things land on: whole bars from there, as long as the meter stays the same), and quarter notes a frame.
    double blockQuarters() const { return blockQuarters_; }
    double quartersPerFrame() const { return quartersPerFrame_; }
    int beat() const { return beat_; }
    const Onset &onset(int i) const { return onsets_[i]; }

    // ---- telemetry (sc_clock_state) ----
    std::atomic<bool> runningOut{false}, clickingOut{false};
    std::atomic<int> barOut{0}, beatOut{0}, beatsPerBarOut{4};
    std::atomic<float> phaseOut{0};

private:
    void trigger(int accent, float amp);

    static constexpr int kMaxOnsets = 8;
    Onset onsets_[kMaxOnsets];
    int onsetCount_ = 0;
    int downbeat_ = -1, beatStart_ = -1;

    float sr_ = 48000;
    bool running_ = false;
    int64_t beatLen_ = 24000, inBeat_ = 0;
    double quarters_ = 0, blockQuarters_ = 0, quartersPerFrame_ = 0;
    int beat_ = 0, bar_ = 0;
    void build();
    // Click voice: plays one of the precomputed pings.
    std::vector<float> wave_[kAccents], env_;
    int len_ = 0;
    int semitones_ = 0;
    bool ringing_ = false;
    int voice_ = 0, age_ = 0;
    float voiceAmp_ = 0;
};

} // namespace sc
