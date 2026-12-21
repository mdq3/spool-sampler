#pragma once

#include "DSP.hpp"
#include "Effects.hpp"
#include "InsertChain.hpp"
#include "TapeStretch.hpp"
#include "sampler_core.h"

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <vector>

namespace sc {

/// Destination buffers a track mixes into (all += ).
struct BusSet {
    float *dryL, *dryR;
    float *delayL, *delayR;
    float *reverbL, *reverbR;
};

/// Low-frequency oscillator. Free-running (Hz) or locked to the track's tape loop.
struct LFO {
    double phase = 0;
    float held = 0, from = 0, to = 0;
    Rng rng;

    float advance(int shape, float rate, bool synced, int frames, float sr, double loopPosition, bool hasLoop);
};

/// Envelope modulator (SC_MOD_TYPE_ENV): a linear rise to 1 over ATTACK from wherever it is when triggered, then an
/// exponential fall to 0 over DECAY (to -60 dB). Stepped once per control block, like an LFO.
struct Envelope {
    float value = 0;
    bool rising = false;
    bool armed = true; // SC_ENV_LEVEL / INPUT: can fire (the level has fallen far enough below THRESH since it last did)

    void trigger() { rising = true; }
    float advance(float attackMs, float decayMs, int frames, float sr) {
        const float dt = (float)frames / sr * 1000.0f;
        if (rising) {
            value += dt / std::max(attackMs, 0.001f);
            if (value >= 1.0f) {
                value = 1.0f;
                rising = false;
            }
        } else if (value > 0.0f) {
            value *= std::exp(-6.9078f * dt / std::max(decayMs, 1.0f));
            if (value < 1e-4f) value = 0.0f;
        }
        return value;
    }
};

/// Sequence modulator (SC_MOD_TYPE_SEQ): the step it is on (picked each block by its trigger, see SCModField) and its
/// output, gliding linearly to the step's value over GLIDE.
struct StepSeq {
    int step = 0;
    int64_t count = -1;  // SC_ENV_LEVEL / INPUT: hits since PLAY or a retrigger, less one
    bool armed = true;   // SC_ENV_LEVEL: as Envelope::armed
    bool started = false; // has a value (the first block jumps to its step)
    float value = 0, target = 0, rate = 0; // rate: per ms

    float advance(float stepValue, float glideMs, int frames, float sr) {
        if (!started || glideMs <= 0.0f) {
            started = true;
            value = target = stepValue;
            return value;
        }
        if (stepValue != target) {
            target = stepValue;
            rate = std::fabs(target - value) / glideMs;
        }
        const float move = rate * (float)frames / sr * 1000.0f;
        value = value < target ? std::min(target, value + move) : std::max(target, value - move);
        return value;
    }
};

/// An envelope following loudness (SC_MOD_RESPONSE_LOUDNESS): 0…1, how far a level is above THRESH, in dB.
struct LoudnessFollower {
    float value = 0;

    float advance(float level, float threshDb, float attackMs, float releaseMs, int frames, float sr) {
        const float range = std::clamp(-threshDb, 6.0f, 24.0f);
        const float target = std::clamp((20.0f * std::log10(std::max(level, 1e-6f)) - threshDb) / range, 0.0f, 1.0f);
        // 95% of the way there in ATTACK or DECAY.
        const float ms = std::max(target > value ? attackMs : releaseMs, 0.001f);
        value += (target - value) * (1.0f - std::exp(-3.0f * (float)frames / sr * 1000.0f / ms));
        if (target == 0.0f && value < 1e-4f) value = 0.0f;
        return value;
    }
};

class Track {
public:
    Track() = default;
    Track(const Track &) = delete;
    Track &operator=(const Track &) = delete;

    /// Allocates buffers. Not real-time safe.
    void prepare(float sampleRate, size_t capacityFrames, uint32_t seed, bool resetParams);
    /// Audio thread.
    void handleCommand(SCCommand cmd);
    /// Audio thread. n <= kBlock. inL/inR = live input, rsL/rsR = resample source (master).
    void process(const float *inL, const float *inR, const float *rsL, const float *rsR, const BusSet &bus, int n);

    /// Audio thread. Takes `len` frames of `l`/`r` (each holding the track's capacity) as the new
    /// tape by swapping buffers: the old tape is left in `l`/`r`. The track is stopped at the loop start.
    void swapIn(std::vector<float> &l, std::vector<float> &r, size_t len, const SCTake &take = {});

    /// UI thread: the tape as last published by the audio thread (see swapIn).
    const float *dataL() const { return pubL_.load(std::memory_order_acquire); }
    const float *dataR() const { return pubR_.load(std::memory_order_acquire); }
    size_t capacity() const { return cap_; }
    float sampleRate() const { return sr_; }

    /// Audio thread: the transport state (SCTrackStatus) as of the last command or block.
    int status() const { return status_; }
    /// Starts a new recording `offset` frames into the next process() (an empty track only). With `target` > 0 it
    /// finishes by itself after that many frames, on the exact frame (see finishTake).
    /// `bpm` > 0 puts the take on the grid (SCTake): recorded at that tempo and meter, `beatFrames` a beat.
    void startRecording(int offset, size_t target = 0, float bpm = 0, int meter = 0, int64_t beatFrames = 0);
    /// UI thread: the tape's grid as last published (bpm 0: none).
    SCTake take() const {
        return SCTake{takeBpmOut.load(std::memory_order_relaxed), takeMeterOut.load(std::memory_order_relaxed),
                      takeBeatsOut.load(std::memory_order_relaxed)};
    }
    /// Audio thread: a bar of the take being recorded on the grid, in frames (0: not on the grid).
    int64_t takeBarFrames() const;
    /// Frames recorded so far (the take's length if it finished now).
    size_t recorded() const { return recIdx_; }
    /// Ends the recording as a loop of `length` (<= recorded()) frames, playing on as if it had started looping at
    /// that length: the head is `recorded() - length` frames into it (so a loop trimmed to a bar line stays on the
    /// clock). `stop`: stopped at the loop start instead.
    void finishTake(size_t length, bool stop);
    /// Keeps recording up to `length` frames (> recorded()), then finishes as finishTake(length, stop).
    void recordUntil(size_t length, bool stop) {
        recTarget_ = std::min(length, cap_);
        recStopAfter_ = stop;
        finishingOut.store(true, std::memory_order_relaxed);
    }
    /// Frames the input reaches the track after it was played along with the output (the round trip: output, air,
    /// input; set each block by the engine for a live source, 0 otherwise). Recordings and overdubs are shifted back
    /// by it, so what is played in time with the loops and the click lands in time with them.
    /// Launch quantize (SC_P_LAUNCH): PLAY (a stopped track) or RETRIGGER, landing on a beat or bar `offset` frames
    /// into the next process(), at full speed. `grid`: frames of that beat or bar; a paused loop resumes from where it
    /// paused snapped back to it, so it stays in step.
    void launch(int cmd, int offset, double grid);
    /// Tempo-synced grains (SC_P_GRAIN_SYNC) land on the clock's grid: where the next process() begins in quarter notes
    /// (Clock::blockQuarters) and quarter notes a frame, or `running` false (they keep the tempo then, from `bpm`).
    void setClock(bool running, double quarters, double quartersPerFrame, float bpm) {
        if (running && !clockRunning_) { // the clock (re)started at 0: a grain on its first frame
            grainPrevQ_ = envPrevQ_ = -1.0;
            inserts_.clockRestarted();
        }
        clockRunning_ = running;
        clockQ_ = quarters;
        clockQpf_ = quartersPerFrame;
        bpm_ = bpm;
    }
    void setInputLatency(int frames) { inLatency_ = std::clamp(frames, 0, kMaxLatency); }
    /// KEEP PITCH (Loop mode): frames the tape is read ahead of the head for the time stretch (TapeStretch).
    int keepPitchLookahead() const { return stretch_.lookahead(); }
    /// Restarts of the stretcher left in this render (shared by the engine's tracks; each costs a burst of FFTs). A
    /// track over it restarts in a later render, its jump heard that much later. Null: no limit.
    void setStretchBudget(int *budget) { stretchBudget_ = budget; }
    /// The compressor's track keys (SC_COMP_KEY_TRACK1…): each track's output peak over its last block, read while
    /// this track renders (the engine's array, SC_NUM_TRACKS long), and which of them is this track's own.
    void setKeyLevels(const float *levels, int self) { inserts_.setKeyLevels(levels, self); }
    /// Audio thread: the output peak (after level and mute) of the last block, as a compressor key.
    float blockPeak() const { return blockPeak_; }
    static constexpr int kMaxLatency = 8192;

    // ---- shared with UI thread ----
    std::atomic<float> params[SC_TRACK_PARAM_COUNT];
    std::atomic<float> effectiveOut[SC_TRACK_PARAM_COUNT];
    std::atomic<int> statusOut{SC_TRACK_EMPTY};
    std::atomic<bool> finishingOut{false}; // told to stop, recording on to the bar line (recordUntil)
    std::atomic<bool> pausedOut{false};
    std::atomic<float> takeBpmOut{0}; // the take's grid (take())
    std::atomic<int> takeMeterOut{0}, takeBeatsOut{0};    // stopped by PLAY where the head was (not sent back to the loop start)
    std::atomic<int> modeOut{SC_MODE_LOOP};
    std::atomic<size_t> lengthOut{0};
    std::atomic<float> playheadOut{0}, chopPlayheadOut{-1}, grainCenterOut{0}, loopStartOut{0}, loopLengthOut{1}, peakOut{0};
    std::atomic<int> sliceOut{0}, numSlicesOut{8};
    std::atomic<float> head2PlayheadOut{-1};
    std::atomic<float> compReductionOut{0}; // dB
    /// Counts changes to the tape (blocks a take or overdub wrote in, a clear, a paste): SCTrackState.tapeEdits.
    std::atomic<uint32_t> tapeEditsOut{0};
    void countTapeEdit() { tapeEditsOut.store(tapeEditsOut.load(std::memory_order_relaxed) + 1, std::memory_order_relaxed); }
    std::atomic<float> modOut[SC_NUM_MODS];
    std::atomic<int> modStepOut[SC_NUM_MODS]; // a sequence's step, -1 for any other slot
    std::atomic<int> grainCountOut{0};
    std::atomic<float> grainPosOut[SC_MAX_GRAINS];
    // Grain spawn history (sc_grain_spawns): spawn i lives at i % SC_GRAIN_HISTORY; grainSpawns = spawns so far.
    std::atomic<float> spawnPosOut[SC_GRAIN_HISTORY], spawnSecondsOut[SC_GRAIN_HISTORY];
    std::atomic<uint32_t> grainSpawns{0};
    // Output scope ring (sc_scope): sample i lives at i % SC_SCOPE_SAMPLES; scopeWrite = samples written.
    std::atomic<float> scope[SC_SCOPE_SAMPLES];
    std::atomic<uint32_t> scopeWrite{0};
    // The EQ's input and output, mono, before level (sc_eq_scope); both written together, eqScopeWrite = samples.
    std::atomic<float> eqPre[SC_SCOPE_SAMPLES], eqPost[SC_SCOPE_SAMPLES];
    std::atomic<uint32_t> eqScopeWrite{0};
    /// The EQ settings in a track's params (indexed by param id: base, effective…).
    static Eq::Settings eqSettings(const float *p);
    // Audio thread only: set by the engine before each process() from every track's mute/solo.
    bool audible = true;
    // Scrub input (sc_scrub): target is 0..1 of the recording.
    std::atomic<bool> scrubActive{false};
    std::atomic<float> scrubTarget{0};
    std::atomic<float> scrubVelocity{0}; // recording fractions per second
    std::atomic<uint32_t> scrubSeq{0};   // bumped after each update

private:
    struct ChopVoice {
        bool active = false, releasing = false;
        double pos = 0;
        int remaining = 0;
        float env = 0;        // attack ramp / release (linear, so crossfades sum to unity)
        float attackInc = 0;
        float releaseInc = 0;
        double left = 0;      // KEEP PITCH: tape frames left before it runs past the end of its slice
    };
    /// A reader fading out after a jump (crossfaded against whatever now plays).
    struct Tail {
        double pos = 0;
        float spd = 0;
        int remaining = 0;
    };
    struct Grain {
        bool active = false;
        double pos = 0;
        float ratio = 1, gainL = 1, gainR = 1;
        int length = 0, age = 0;
        int peak = 0;                   // the frame it is loudest at (SC_P_GRAIN_SHAPE)
        float riseInv = 0, fallInv = 0; // half a Hann over the frames before / after the peak
    };

    void clear();
    void finishRecording();
    void rewind();
    void updateParams(int n);
    void bypassOffInserts();
    void updateWindow(int n);
    void stepWindow();
    void advanceHead(float spd);
    void scrubHead();
    void startTail(double fromPos, float spd);
    // KEEP PITCH (Loop mode)
    double plannedTravel(int frames, float speed, float *transportThen = nullptr) const;
    void readGhost(float &l, float &r, double travel, double offset, double vel);
    void restartStretch(float speed, double travel, float transpose);
    /// Puts the head `rel` frames into the loop window (wrapped into it), with no crossfade: for a take that just
    /// finished, whose head isn't sounding yet.
    void seatHead(double rel);
    double phaseOf(double rel) const { return dir_ > 0 ? rel / winLen_ : 1.0 - rel / winLen_; }
    void readTape(float &l, float &r, double at, double offset);
    void readHead2(float &l, float &r, double offset, double v);
    void updateLoopBlock(int mode, float spd, int frames);
    void applyHiss(float &l, float &r);
    void writeOverdub(float inL, float inR, float feedback);
    void writeTape(double at, float il, float ir, float f);
    void checkSliceTrigger(float spd);
    void triggerSlice(int slices, float spd);
    void renderChop(float &l, float &r, float rate, bool keepPitch);
    void spawnGrain(bool atHead);
    void renderGrains(float &l, float &r, float norm, float spd);

    float sr_ = 48000;
    size_t cap_ = 0;
    std::vector<float> bufL_, bufR_;
    std::atomic<const float *> pubL_{nullptr}, pubR_{nullptr}; // bufL_/bufR_ data, for other threads

    int status_ = SC_TRACK_EMPTY;
    int recSkip_ = 0; // frames of the next block before the recording starts
    // A recording is shifted back by recLat_ (inLatency_ when it started): input frame k is tape frame k - recLat_;
    // the first recLat_ frames (played before the take's start, as heard) are kept apart, and become the loop's end.
    int inLatency_ = 0, recLat_ = 0;
    std::vector<float> preL_, preR_; // kMaxLatency each
    size_t recTarget_ = 0;     // finish by itself at this many frames (0: when told)
    bool recStopAfter_ = false; // ...and stop then
    bool playing_ = false;
    bool rewindPending_ = false; // STOP: rewind once the tape has braked to a halt
    bool paused_ = false;        // last stopped by PLAY (pause); cleared by STOP, a rewind, a new take or clear
    size_t len_ = 0, recIdx_ = 0;
    // The take's grid (SCTake): set as a recording starts on it, its beats counted as it finishes (publishTake).
    SCTake take_{};
    int64_t takeBeatFrames_ = 0; // a beat of it while it records (0: not on the grid)
    void publishTake();

    // tape head
    double pos_ = 0, prevRel_ = 0, tapePhase_ = 0;
    int64_t loopCount_ = 0;
    // Clock for synced LFOs that modulate the tape speed: loops at the unmodulated speed, so the
    // LFO can't slow its own clock (and stall the tape at the bottom of its swing).
    double nominalLoopPos_ = 0;
    bool resyncClock_ = true;
    double winStart_ = 0, winLen_ = 1;
    // The window glides to the block's target sample by sample (modulated calipers move smoothly).
    double winStartTarget_ = 0, winLenTarget_ = 1, winStartStep_ = 0, winLenStep_ = 0;
    bool snapWindow_ = true;
    int jumpHold_ = 0, holdLen_ = 2400;
    bool fastMove_ = false; // this block's caliper move was too fast to glide (applied at once)
    bool trailing_ = false, wasInside_ = true; // head outside the window after a caliper swept past it
    Tail tail_;
    int xfadeLen_ = 192;
    float transport_ = 0, outGate_ = 0, lastSpd_ = 1;
    float dubGain_ = 0;
    int64_t lastWrite_ = -1;

    // scrub
    bool scrubbing_ = false;
    double scrubVel_ = 0, scrubCoeff_ = 0.001;
    double scrubMid_ = 0;          // first stage of the two-pole speed smoothing
    double correctGain_ = 0.0003;  // per sample: speed added per sample of position error
    double scrubGoal_ = 0, scrubGoalVel_ = 0; // finger position (samples), extrapolated per sample
    int scrubSinceUpdate_ = 0;     // samples since the last touch update
    uint32_t scrubSeen_ = 0;
    int coastSamples_ = 1200;
    double coastDecay_ = 0.998;
    double glideVel_ = 0, glideCoeff_ = 0.001;
    bool gliding_ = false;         // after release: easing from the hand's speed back to tape speed
    float scrubGain_ = 1;
    bool chopTape_ = false; // Chop: the scrubbed tape is still sounding (fading out after release)

    // KEEP PITCH in Loop mode (TapeStretch). The tape is read a second time, stretch_.lookahead() frames ahead along
    // the path the head is taking (the ghost: where the head will be then, BRAKE's ramp included), and that read,
    // pitch-corrected by the stretcher, comes out in step with the head and is heard instead of the head's own read.
    // The head itself (overdubs, LFOs, the playhead) is untouched.
    TapeStretch stretch_;
    int *stretchBudget_ = nullptr;
    bool stretchRestart_ = true; // the ghost's path changed all at once (a jump, PLAY / PAUSE…): restart first
    bool stretchOn_ = false;     // the stretcher is running (heard, or fading out)
    float stretchMix_ = 0;       // 0 the head's own read … 1 the stretched read (crossfades on / off)
    double ghostTravel_ = 0;     // tape frames from the head to the ghost, as of the end of the last block
    float ghostSpeed_ = 1;       // the SPEED the ghost's path is projected at: follows SPEED, slewed (kGhostSlew)
    // The transpose each block's ghost read needs (the head's transport when it plays it over the speed it was read
    // at), applied as the stretcher takes it in: a ring of blocks, delayed by its input latency.
    std::vector<float> ghostRatio_;
    int ghostRatioAt_ = 0;
    bool lastPlaying_ = false, lastBounce_ = false;
    struct Ghost {
        int64_t lap = 0;     // passes of the window the ghost has made (a new one: its jump is crossfaded)
        double last = -1;    // where it last read (-1: nowhere yet)
        Tail tail;
    } ghost_;
    std::vector<float> ghostPreL_, ghostPreR_; // restart input: the next lookahead frames of the ghost's path

    // KEEP PITCH overdubs: the input is pitched up by |SPEED| (dubShift_, lookahead() frames late) before it is written,
    // so the tape holds it as if recorded at 1x and it plays back in its own key. Its fade in / out (dubGain_) is
    // applied before the shift, delayed alongside it for the feedback (dubGainHist_), and it is written where the head
    // was when it was played (posHist_: the head's position, every frame).
    TapeStretch dubShift_;
    bool dubShifting_ = false;
    int dubDrain_ = 0;                // frames the shift still owes after the fade out ended
    std::vector<float> dubGainHist_;  // lookahead() frames
    std::vector<double> posHist_;     // kMaxLatency + lookahead() + 1 frames
    int64_t histN_ = 0;               // frames recorded into posHist_ (and dubGainHist_ while shifting)

    // loop mode
    int dir_ = 1;          // BOUNCE: the head's direction relative to the tape speed
    bool bounce_ = false;
    // wow & flutter: a read offset (samples) behind the head, ramped across each block
    double wowPhase_ = 0, flutterPhase_ = 0;
    float wowDrift_ = 0, flutterNoise_ = 0;
    Ramp wobble_;
    // hiss (worn tape: hiss, dull top, dropouts)
    float toneLp_[2] = {}, toneLp2_[2] = {}, toneCoef_ = 1, hiss_ = 0;
    float dropGain_ = 1, dropTarget_ = 1, dropCoef_ = 0.005f;
    int dropRemaining_ = 0;
    // second read head
    double h2Off_ = 0, h2Step_ = 0, h2Last_ = -1, h2Vel_ = 0;
    int h2Hold_ = 0, h2HoldLen_ = 2400, h2XfadeLen_ = 960;
    double h2Snap_ = 480; // drift (samples) past which head 2 re-seats by crossfade
    int h2Sign_ = 1; // the way the tape last moved (kept while it stops, so head 2 stays behind)
    Tail h2Tail_;
    Ramp h2Level_;

    // chop
    int64_t lastTrigger_ = INT64_MIN;
    static constexpr int kChopVoices = 4; // headroom for overlapping releases of very short slices
    ChopVoice voices_[kChopVoices];
    int voiceIdx_ = 0;

    // grain
    Grain grains_[SC_MAX_GRAINS];
    double grainAccum_ = 0;
    // The clock, for tempo-synced grains (setClock); grainPrevQ_: the clock's position at the last frame, in quarters.
    bool clockRunning_ = false;
    double clockQ_ = 0, clockQpf_ = 0, grainPrevQ_ = -1.0;
    float bpm_ = 120;

    LFO lfos_[SC_NUM_MODS];
    Envelope envs_[SC_NUM_MODS];
    StepSeq seqs_[SC_NUM_MODS];
    LoudnessFollower followers_[SC_NUM_MODS];
    bool seqRestart_ = false; // PLAY or a retrigger since the last block: Level sequences start from their first step
    // Envelope triggers (updateEnvTriggers): the track's level (a peak follower on its source, before the inserts,
    // as of the last block), the slice and loop the head was in, whether a Chop slice played since the last block,
    // and the clock's position at the end of the last block (quarters, -1: just started).
    float envLevel_ = 0;
    float inputLevel_ = 0; // SC_ENV_INPUT: the same follower on what the track records from (SC_P_REC_SOURCE)
    int64_t envSlice_ = INT64_MIN, envLoop_ = INT64_MIN;
    bool sliceFired_ = false;
    double envPrevQ_ = -1.0;
    // Each LFO's last output x its effective depth (normalized offset), applied to other LFOs'
    // RATE/DEPTH one block later.
    float modAmount_[SC_NUM_MODS] = {};
    float base_[SC_TRACK_PARAM_COUNT] = {};
    float eff_[SC_TRACK_PARAM_COUNT] = {};

    InsertChain inserts_;
    // The output peak of the last block (blockPeak), a compressor key for the other tracks.
    float blockPeak_ = 0;
    Eq eq_;
    Ramp gainL_, gainR_, sendDelay_, sendReverb_;
    float muteGain_ = 1; // fades over 5 ms toward 0 (muted) or 1 (audible)
    Rng rng_;
    uint32_t seed_ = 0;
    void resetLfos();
    float peakHold_ = 0;
};

} // namespace sc
