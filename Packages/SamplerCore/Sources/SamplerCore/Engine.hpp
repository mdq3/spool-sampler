#pragma once

#include "ClickCanceller.hpp"
#include "Clock.hpp"
#include "EchoCanceller.hpp"
#include "DSP.hpp"
#include "Effects.hpp"
#include "Track.hpp"
#include "sampler_core.h"

#include <array>
#include <atomic>
#include <cstdint>
#include <vector>

namespace sc {

/// Lock-free single-producer/single-consumer queue.
template <typename T, size_t N> class SPSCQueue {
public:
    bool push(const T &v) {
        const size_t h = head_.load(std::memory_order_relaxed);
        const size_t next = (h + 1) % N;
        if (next == tail_.load(std::memory_order_acquire)) return false;
        buf_[h] = v;
        head_.store(next, std::memory_order_release);
        return true;
    }
    bool pop(T &v) {
        const size_t t = tail_.load(std::memory_order_relaxed);
        if (t == head_.load(std::memory_order_acquire)) return false;
        v = buf_[t];
        tail_.store((t + 1) % N, std::memory_order_release);
        return true;
    }

private:
    std::array<T, N> buf_{};
    std::atomic<size_t> head_{0}, tail_{0};
};

/// Stereo SPSC ring carrying live input from the sink node to the render callback.
class InputRing {
public:
    void write(const float *l, const float *r, int n);
    void read(float *l, float *r, int n);

private:
    static constexpr uint64_t kSize = 16384, kMask = kSize - 1;
    float l_[kSize] = {}, r_[kSize] = {};
    std::atomic<uint64_t> write_{0}, read_{0};
};

class Engine {
public:
    Engine(double sampleRate, double maxSeconds);
    void setSampleRate(double sampleRate);
    double sampleRate() const { return sr_; }

    void pushInput(const float *l, const float *r, int n) { input_.write(l, r, n); }
    /// Renders `frames` and measures how long that took against how long they last (see sc_cpu_load).
    void render(float *outL, float *outR, int frames);
    /// Audio thread: the host's sample time of the buffer about to render, to count skipped buffers.
    void noteRenderTime(double sampleTime, int frames);
    /// Main thread: smoothed load, the peak since the last call (reset by it), and skipped buffers.
    SCCpuLoad cpuLoad();

    bool sendCommand(int track, SCCommand cmd) { return commands_.push(Command{track, (int)cmd}); }
    /// Main thread (the command producer). Queues `frames` of l/r (r nullable) as the track's new tape.
    /// False while an earlier paste is still pending, or if the track is invalid.
    bool pasteSample(int track, const float *l, const float *r, size_t frames, const SCTake *take);
    bool pastePending() const { return pasteBusy_.load(std::memory_order_acquire); }
    float setParam(int track, int id, float value);
    float getParam(int track, int id) const;

    Track &track(int i) { return tracks_[i]; }
    const Track &track(int i) const { return tracks_[i]; }
    float masterPeak() const { return masterPeak_.load(std::memory_order_relaxed); }
    /// The last `count` (<= SC_SCOPE_SAMPLES) samples of the reverb's return (after RETURN, mono), oldest first.
    int32_t reverbScope(float *out, int32_t count) const;
    void setMuteOnMicOverdub(bool on) { muteOnMicDub_.store(on, std::memory_order_relaxed); }
    void setIoLatency(int frames) { ioLatency_.store(std::max(0, frames), std::memory_order_relaxed); }
    bool outputMuted() const { return outputMuted_.load(std::memory_order_relaxed); }
    float echoReductionDb() const { return aec_.reductionDb(); }
    const EchoCanceller &echoCanceller() const { return aec_; }
    const Clock &clock() const { return clock_; }
    const ClickCanceller &clickCanceller() const { return clickCancel_; }
    /// Beats left of an armed track's count-in (0: not armed).
    int countIn(int track) const { return countInOut_[track].load(std::memory_order_relaxed); }
    bool cued(int track) const { return cuedOut_[track].load(std::memory_order_relaxed); }

private:
    struct Command {
        int track;
        int cmd; // an SCCommand, or kCmdPaste
    };
    static constexpr int kCmdPaste = 1000;
    static constexpr int kGlobalCount = SC_PARAM_COUNT - SC_TRACK_PARAM_COUNT;

    void prepare(bool resetParams);
    void renderFrames(float *outL, float *outR, int frames);
    void processBlock(const float *inL, const float *inR, float *outL, float *outR, int n);
    float global(int id) const { return globals_[id - SC_TRACK_PARAM_COUNT].load(std::memory_order_relaxed); }
    float trackParam(int t, int id) const { return tracks_[t].params[id].load(std::memory_order_relaxed); }

    double sr_, maxSeconds_;
    InputRing input_;
    SPSCQueue<Command, 256> commands_;
    Track tracks_[SC_NUM_TRACKS];
    // KEEP PITCH: stretcher restarts allowed per render, across the tracks (Track::setStretchBudget).
    static constexpr int kStretchRestarts = 2;
    int stretchBudget_ = kStretchRestarts;
    // Paste staging: filled by the main thread while pasteBusy_ is false, then swapped into a track
    // by the audio thread (which hands back that track's old buffers and clears the flag).
    std::vector<float> stageL_, stageR_;
    size_t stageLen_ = 0;
    SCTake stageTake_{};
    std::atomic<bool> pasteBusy_{false};
    std::atomic<float> globals_[kGlobalCount];
    PingPongDelay delay_;
    Reverb reverb_;
    Ramp masterGain_;
    // Master mix history for resampling (pre master volume and limiter, see processBlock). Tracks record it delayed by exactly
    // kBlock frames, so the recording stays contiguous whatever block sizes the host's buffers split into. Each track's own dry
    // output is kept alongside so it can be left out of what that track resamples: overdubbing a track with its own output
    // would add the loop to itself every pass (runaway feedback that squeals within a few passes).
    static constexpr uint32_t kResSize = 2 * kBlock, kResMask = kResSize - 1;
    float resL_[kResSize] = {}, resR_[kResSize] = {};
    float ownL_[SC_NUM_TRACKS][kResSize] = {}, ownR_[SC_NUM_TRACKS][kResSize] = {};
    uint32_t resWrite_ = 0;
    float peakHold_ = 0;
    std::atomic<float> masterPeak_{0};
    // The reverb's return as it goes into the master (sc_reverb_scope): sample i at i % SC_SCOPE_SAMPLES.
    std::atomic<float> reverbScope_[SC_SCOPE_SAMPLES] = {};
    std::atomic<uint32_t> reverbScopeWrite_{0};
    // Output duck while a track records or overdubs from the mic (see sc_set_mute_on_mic_overdub).
    std::atomic<bool> muteOnMicDub_{false}, outputMuted_{false};
    std::atomic<int> ioLatency_{0};
    int64_t barFrames() const; // a bar at the current tempo and meter
    float delayTimeMs() const; // SC_G_DELAY_TIME, or SC_G_DELAY_NOTE at the tempo (SC_G_DELAY_SYNC)
    void stopRecording(int track, int cmd); // RECORD / PLAY / STOP on a recording track
    float dubMute_ = 1; // output gain, 0 = muted
    // Tempo clock and metronome (see SCClockState).
    Clock clock_;
    float clickOut_[kBlock] = {}; // the click in the block just rendered
    float keyLevels_[SC_NUM_TRACKS] = {}; // each track's output peak over its last block (compressor keys)
    // Takes the click out of the mic on the speaker (see ClickCanceller: around the echo canceller).
    ClickCanceller clickCancel_;
    int64_t now_ = 0; // engine frames rendered: the time base for the click canceller
    // Count-in: per armed track, the downbeats still to come before it starts recording (0: not armed).
    int armLeft_[SC_NUM_TRACKS] = {};
    // Launch quantize: per track, the PLAY or RETRIGGER waiting for its beat or bar (-1: none).
    int cued_[SC_NUM_TRACKS] = {-1, -1, -1, -1};
    std::atomic<bool> cuedOut_[SC_NUM_TRACKS] = {};
    bool sounding_[SC_NUM_TRACKS] = {}; // each track's tape running and audible, last block (for playbackStarted)
    std::atomic<int> countInOut_[SC_NUM_TRACKS] = {};
    void trackCommand(int track, int cmd);
    // CPU load (see sc_cpu_load): written by the audio thread, read by the main thread.
    float loadAvg_ = 0;
    std::atomic<float> loadOut_{0}, loadPeak_{0};
    std::atomic<int32_t> dropouts_{0};
    double nextSampleTime_ = -1; // the host sample time the next buffer should start at (-1: unknown)
    // Cleans the mic of the speaker's playback (see sc_echo_reduction_db).
    EchoCanceller aec_;
};

} // namespace sc
