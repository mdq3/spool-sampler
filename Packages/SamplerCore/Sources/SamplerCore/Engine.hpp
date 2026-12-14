#pragma once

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
    void render(float *outL, float *outR, int frames);

    bool sendCommand(int track, SCCommand cmd) { return commands_.push(Command{track, (int)cmd}); }
    /// Main thread (the command producer). Queues `frames` of l/r (r nullable) as the track's new tape.
    /// False while an earlier paste is still pending, or if the track is invalid.
    bool pasteSample(int track, const float *l, const float *r, size_t frames);
    bool pastePending() const { return pasteBusy_.load(std::memory_order_acquire); }
    float setParam(int track, int id, float value);
    float getParam(int track, int id) const;

    Track &track(int i) { return tracks_[i]; }
    const Track &track(int i) const { return tracks_[i]; }
    float masterPeak() const { return masterPeak_.load(std::memory_order_relaxed); }
    void setMuteOnMicOverdub(bool on) { muteOnMicDub_.store(on, std::memory_order_relaxed); }
    bool outputMuted() const { return outputMuted_.load(std::memory_order_relaxed); }
    float echoReductionDb() const { return aec_.reductionDb(); }
    const EchoCanceller &echoCanceller() const { return aec_; }

private:
    struct Command {
        int track;
        int cmd; // an SCCommand, or kCmdPaste
    };
    static constexpr int kCmdPaste = 1000;
    static constexpr int kGlobalCount = SC_PARAM_COUNT - SC_TRACK_PARAM_COUNT;

    void prepare(bool resetParams);
    void processBlock(const float *inL, const float *inR, float *outL, float *outR, int n);
    float global(int id) const { return globals_[id - SC_TRACK_PARAM_COUNT].load(std::memory_order_relaxed); }

    double sr_, maxSeconds_;
    InputRing input_;
    SPSCQueue<Command, 256> commands_;
    Track tracks_[SC_NUM_TRACKS];
    // Paste staging: filled by the main thread while pasteBusy_ is false, then swapped into a track
    // by the audio thread (which hands back that track's old buffers and clears the flag).
    std::vector<float> stageL_, stageR_;
    size_t stageLen_ = 0;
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
    // Output duck while a track records or overdubs from the mic (see sc_set_mute_on_mic_overdub).
    std::atomic<bool> muteOnMicDub_{false}, outputMuted_{false};
    float dubMute_ = 1; // output gain, 0 = muted
    // Cleans the mic of the speaker's playback (see sc_echo_reduction_db).
    EchoCanceller aec_;
};

} // namespace sc
