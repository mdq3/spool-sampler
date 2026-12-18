#pragma once

#include <memory>

namespace sc {

/// KEEP PITCH in Loop mode: takes the tape speed's pitch back out of a track's tape read (Signalsmith Stretch, see
/// ThirdParty/README.md), one input frame per output frame: only the pitch moves, never the timing.
///
/// The stretcher's output trails its input by `lookahead()` frames, so the track feeds it the tape that far ahead of
/// the head (a "ghost" read along the path the head will take), and what comes out lines up with the head. When that
/// path changes all at once (a jump, PLAY, PAUSE), `restart()` primes it from the new path so its next output is
/// already in place; the old output fades out meanwhile (two stretchers, ping-ponged).
///
/// Audio thread apart from `prepare()`. Real-time safe: everything is allocated in `prepare()`.
class TapeStretch {
public:
    TapeStretch();
    ~TapeStretch();
    TapeStretch(const TapeStretch &) = delete;
    TapeStretch &operator=(const TapeStretch &) = delete;

    /// Allocates. Not real-time safe.
    /// `blockSeconds` / `intervalSeconds`: the stretcher's analysis block and hop (shorter: less latency and a
    /// cheaper restart, but less clear lows).
    void prepare(float sampleRate, float blockSeconds = kBlockSeconds, float intervalSeconds = kIntervalSeconds);
    /// Frames the input runs ahead of the output it becomes (the stretcher's input + output latency).
    int lookahead() const { return lookahead_; }
    /// Of which: frames from an input frame to when the transpose set by process() applies to it.
    int inputLatency() const { return inputLatency_; }

    /// Starts over from `lookahead()` frames of input `l`/`r`: what the tape plays from the head on, along its new
    /// path. The next `process()` output is the first of those frames. The output until now fades out over kFade
    /// frames (the outgoing stretcher keeps running on the new input meanwhile). `transpose` as for process(): the
    /// primed output is made at it.
    void restart(const float *l, const float *r, float transpose);
    /// Takes `n` frames of input (the ghost read, `lookahead()` ahead) and gives `n` frames of output, transposed by
    /// `transpose` (a frequency ratio).
    void process(const float *inL, const float *inR, float *outL, float *outR, int n, float transpose);
    /// Forgets everything (both stretchers silent): the next use must `restart()`.
    void reset();
    /// Starts over from silence, no pre-roll (cheap): output is the input `lookahead()` frames late, the first
    /// `lookahead()` frames made from the silence before it. For input whose first frames don't matter (faded in).
    void startCold(float transpose);

    static constexpr float kBlockSeconds = 0.08f, kIntervalSeconds = 0.02f; // 100 ms lookahead
    static constexpr int kFade = 480; // frames the old output fades out over at a restart (10 ms at 48 kHz)

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
    int lookahead_ = 0, inputLatency_ = 0;
};

} // namespace sc
