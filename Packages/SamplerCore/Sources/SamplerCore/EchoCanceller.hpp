#pragma once
// Acoustic echo canceller for recording from the built-in mic while the loops play on the built-in speaker.
//
// The engine knows every sample it sends to the speaker (the reference), so an adaptive filter can learn the
// speaker-to-mic path (delay, the phone's speaker and mic, the room) and subtract its estimate of the playback from
// the mic. Only that linear subtraction is done: no suppression or gating, so whatever is played into the mic comes
// through whole (held notes keep their sustain); a faint residue of the playback can remain.
//
// Algorithm: a partitioned-block frequency-domain adaptive filter (overlap-save, blocks of kB frames, kN-point FFTs),
// normalized per frequency bin, in the style of the multidelay filter (MDF) used by Speex:
//  - two filters: a background one that adapts all the time and a foreground one that does the cancelling, replaced
//    by the background one only once that is clearly doing better (and the background one is reset to the foreground
//    one if it diverges), so playing over the loop can't throw the cancellation off;
//  - the step size, per frequency bin, follows how much of the error is echo (the echo estimate's power against the
//    error's), so it adapts fast on playback alone and barely at all where something is played into the mic;
//  - the gradient constraint is applied to one partition per block, in turn.
// The mic comes out delayed by kB frames (1.3 ms at 48 kHz) while it is active; inactive, it passes straight through.
// Real-time safe: everything is allocated in the constructor.

#include <atomic>
#include <vector>

namespace sc {

/// In-place radix-2 complex FFT on split real/imaginary arrays.
class FFT {
public:
    void init(int n); // allocates: not on the audio thread
    void forward(float *re, float *im) const { run(re, im, false); }
    /// Inverse, scaled by 1/n.
    void inverse(float *re, float *im) const;

private:
    void run(float *re, float *im, bool inverse) const;
    int n_ = 0;
    std::vector<int> rev_;
    std::vector<float> cos_, sin_;
};

class EchoCanceller {
public:
    static constexpr int kB = 64;          // frames per block
    static constexpr int kN = 2 * kB;      // FFT size
    static constexpr int kK = kN / 2 + 1;  // bins kept (real signals)
    static constexpr int kDefaultPartitions = 96; // 6144-tap filter: 128 ms at 48 kHz (delay + room tail)

    explicit EchoCanceller(int partitions = kDefaultPartitions);

    /// Audio thread, before rendering: cleans `n` (<= kB) mic frames in place (r nullable). When `active` turns on
    /// the filters start from scratch; while inactive the mic passes through untouched (and undelayed). `hold`: these
    /// frames may hold sound that is neither in the reference nor played into the mic (what is left of the metronome
    /// click, see ClickCanceller): don't learn from them, nor take them for playing.
    void process(float *l, float *r, int n, bool active, bool hold = false);
    /// Audio thread, after rendering: the `n` frames just sent to the speaker (r nullable).
    void pushReference(const float *l, const float *r, int n);

    /// How far the mic level is brought down, in dB (smoothed): the echo reduction while nothing is played into the mic.
    /// 0 while inactive or with no playback. Any thread.
    float reductionDb() const { return reductionDb_.load(std::memory_order_relaxed); }

    // Diagnostics (any thread).
    int partitions() const { return partitions_; }
    /// The foreground filter's energy per partition (kB frames each, earliest first), refreshed about twice a second:
    /// where the speaker-to-mic path sits in the filter. Returns the number written.
    int pathProfile(float *energies, int maxCount) const;
    /// Times the filters were started over because cancelling made the mic louder, and times the foreground filter
    /// took on the background one, since the canceller was created.
    int resets() const { return resets_.load(std::memory_order_relaxed); }
    int foregroundUpdates() const { return fgUpdates_.load(std::memory_order_relaxed); }
    /// Diagnostics, refreshed about every 2 s: [mean coherence, lowest coherence, share of blocks judged playing,
    /// share warming up, mean mic level dB, mean output level dB, then for the latest reset: mic level dB, error
    /// level dB, coherence, blocks since it, mic noise floor dB, playback level dB]. Returns the count written.
    int stats(float *out, int maxCount) const;

private:
    struct Channel {
        std::vector<float> fgRe, fgIm, bgRe, bgIm; // filters, [partition][bin]
        float in[kB] = {}, out[kB] = {};            // the block being gathered, the cleaned one being played out
        float fgErr = 0, bgErr = 0;                 // smoothed error energy of each filter
        float micEnergy = 0;                        // smoothed energy of the mic before cancelling
        float micSlow = 0, errSlow = 0;             // mic and working filter's error energy, ~70 ms
        float micFloor = 0;                         // the mic's noise floor (lowest micSlow, slowly let back up)
        float refSlow = 0;                          // reference energy, ~70 ms
        int divergeBlocks = 0;                      // blocks in a row cancelling has made the mic louder
        // Smoothed spectra of the mic and of each filter's echo estimate, and their cross-spectra (~25 ms), for
        // their coherence: how much of the mic moves in step with the echo estimate.
        float sdd[kK] = {}, syy[kK] = {}, sdyRe[kK] = {}, sdyIm[kK] = {};
        int playingHold = 0;                        // blocks left of "something is being played into the mic"
        int bgBetter = 0;                           // blocks in a row the background filter has been clearly better
        int warmUp = 0;                             // blocks left at the full adaptation rate (at least)
        int warmUpCap = 0;                          // blocks left before warming up ends regardless
        int constrainNext = 0;
    };

    void reset();
    void runBlock();
    void processChannel(Channel &c);
    void echoEstimate(const float *wRe, const float *wIm, float *y);
    void constrain(float *wRe, float *wIm);
    void spectrumOfTail(const float *x, float *re, float *im); // FFT of [kB zeros, x]
    static void resetSpectra(Channel &c);

    const int partitions_;
    FFT fft_;
    Channel ch_[2];
    std::vector<float> xRe_, xIm_; // reference spectra, [partition][bin], newest at head_
    std::vector<float> xPow_;      // per bin: sum over partitions of |X|^2
    int head_ = 0;
    float prevRef_[kB] = {}, ref_[kB] = {};
    float refEnergy_ = 0;          // of the newest reference block
    int micPos_ = 0, refPos_ = 0;
    bool active_ = false;
    bool holdBlock_ = false;       // the block being gathered had held frames (see process)
    float dIn_ = 0, dOut_ = 0;     // smoothed mic energy in / out, for reductionDb
    std::atomic<float> reductionDb_{0};
    std::atomic<int> resets_{0}, fgUpdates_{0};
    static constexpr int kStats = 12;
    std::atomic<float> stats_[kStats] = {};
    float cohSum_ = 0, cohMin_ = 1, micSum_ = 0, outSum_ = 0, lastCoherence_ = 1;
    int statBlocks_ = 0, playingBlocks_ = 0, warmBlocks_ = 0, sinceReset_ = 0;
    float resetMic_ = 0, resetErr_ = 0, resetCoh_ = 0, resetFloor_ = 0, resetRef_ = 0;
    static constexpr int kMaxPartitions = 512;
    std::atomic<float> profile_[kMaxPartitions] = {};
    int profileCountdown_ = 0;
    void publishProfile();
    // Scratch.
    float re_[kN], im_[kN], tmpRe_[kK], tmpIm_[kK], y_[kB], e_[kB];
};

} // namespace sc
