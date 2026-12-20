#pragma once

#include "DSP.hpp"

#include <vector>

namespace sc {

/// Stereo ping-pong delay with tape-style time glide, filtered & saturated feedback.
/// Width blends the routing: at 1 the input enters the left line only and each line feeds the other, so
/// repeats bounce left/right; at 0 both lines get the input and feed themselves, so repeats sit centred.
/// Reverse mode swaps the fixed tap for two read heads that each play the last delay-time chunk backwards,
/// half a chunk apart and Hann-windowed so they sum to unity. The heads sit inside the feedback loop, so
/// repeats alternate reversed / forward like a classic reverse delay.
class PingPongDelay {
public:
    /// The longest delay time (SC_G_DELAY_NOTE at slow tempos reaches it; SC_G_DELAY_TIME stops at 2 s).
    static constexpr float kMaxTimeMs = 4000.0f;
    void prepare(float sr);
    void process(const float *inL, const float *inR, float *outL, float *outR, int n, float timeMs, float feedback,
                 float tone, bool reverse, float width);

private:
    DelayLine l_, r_;
    float sr_ = 48000, cur_ = 0, lpL_ = 0, lpR_ = 0, width_ = 1;
    // Reverse heads: a shared phase (head B runs half a cycle after head A); each head latches its chunk
    // length when its phase wraps. revMix_ crossfades between the forward tap and the reverse heads.
    float revPhase_ = 0, revLen_[2] = {}, revMix_ = 0;
};

/// The reverb's shimmer: its output pitched up (by SC_G_SHIMMER_INTERVAL) and fed back into it, so each pass climbs
/// again and the tail blooms upwards. Each channel's voices read one delay line through two Hann-windowed taps that
/// sweep (a long window, different on L and R, so the taps' crossfades blur instead of buzzing), DETUNE spreading L
/// and R a few cents apart and drifting slowly (a chorus that keeps it from ringing metallic). A high pass before the
/// shift keeps the lows from muddying it; TONE, a 12 dB/oct low pass after it, sets how bright the climb gets (and
/// where it fades out).
class Shimmer {
public:
    void prepare(float sr);
    void reset();
    /// Once a block: the interval (SCShimmerInterval), DETUNE and TONE (0…1).
    void setup(int interval, float detune, float tone, int n);
    /// The shifted, filtered signal of one stereo frame.
    void process(float inL, float inR, float &outL, float &outR);

private:
    static constexpr int kVoices = 2;
    struct Tap {
        float phase = 0, step = 0; // window phase (0…1) and its step per frame (|ratio - 1| / window)
        bool up = true;
    };
    DelayLine buf_[2];
    Tap taps_[2][kVoices];
    float window_[2] = {}, gain_[kVoices] = {}, semis_[kVoices] = {};
    float hp_[2] = {}, lp1_[2] = {}, lp2_[2] = {};
    float hpC_ = 0, lpC_ = 0;
    float driftPhase_[2] = {};
    float sr_ = 48000;
};

/// Stereo chorus: one modulated delay tap per channel, the two LFOs a quarter cycle apart.
/// In place. mix is a wet/dry crossfade (0.5 = classic chorus, 1 = vibrato); at 0 the signal is
/// left untouched once the mix ramp has settled.
class Chorus {
public:
    void prepare(float sr);
    void reset();
    void process(float *l, float *r, int n, float rateHz, float depth, float mix);

private:
    DelayLine l_, r_;
    float sr_ = 48000;
    double phase_ = 0;
    float delay_[2] = {}; // current tap delays in samples, ramped toward a per-block target
    Ramp mix_;
};

/// Stereo pitch shifter with a doubler voice. Each voice reads the input through a delay line with two taps
/// whose delay sweeps at (1 - ratio) samples per sample, half a sweep apart and Hann-windowed so they sum to
/// unity: the windows hide each tap's jump back. The main voice is `semis` away from the input (at 0 it is the
/// input itself, with no delay). The doubler voices sit `interval` semitones above and/or below the main voice
/// (`direction`: 0 = above, 1 = below, 2 = both), detuned a few cents apart on L and R for width (more at a
/// unison interval: the classic doubled-voice thickening; the two unison voices detune opposite ways).
/// In place. mix is a wet/dry crossfade; at 0 the signal is untouched once the mix ramp has settled.
class PitchShifter {
public:
    void prepare(float sr);
    void reset();
    void process(float *l, float *r, int n, float semis, float interval, int direction, float doubleLevel,
                 float mix);

private:
    /// The two-tap read of one voice at `phase` (advanced by the caller).
    float voice(const DelayLine &line, float phase) const;
    DelayLine l_, r_;
    float sr_ = 48000, window_ = 2160;
    float mainPhase_ = 0;
    float dblPhase_[2][2] = {}; // [up, down][L, R]
    float shifted_ = 0; // 0 = main voice is the dry input, 1 = pitched (crossfades when SHIFT leaves/reaches 0)
    Ramp mix_, dbl_[2]; // doubler levels, up and down: a change of direction fades voices in and out
};

/// Stereo phaser: a chain of first-order allpasses swept by an LFO (L/R a quarter cycle apart),
/// with feedback around the chain. In place. mix 0 = untouched … 1 = dry + wet summed equally
/// (deepest notches).
class Phaser {
public:
    void prepare(float sr);
    void reset();
    void process(float *l, float *r, int n, float rateHz, float depth, float feedback, float mix);

private:
    static constexpr int kStages = 8;
    float coeffAt(double phase, float depth) const;
    float state_[2][kStages] = {};
    float fbSig_[2] = {}, coeff_[2] = {};
    float sr_ = 48000;
    double phase_ = 0;
    bool active_ = false;
    Ramp mix_;
};

/// Stereo-linked peak compressor with a 6 dB soft knee. Attack and release smooth the gain reduction (in dB), so the
/// detector follows peaks at once and the gain moves at the set speeds. The level it listens to is the input, or a
/// key handed in per sample (a sidechain). MAKEUP gains the compressed signal only; MIX crossfades it with the dry one
/// (parallel compression). In place; MIX 0 leaves the signal untouched.
class Compressor {
public:
    struct Settings {
        float threshDb = -18, ratio = 4, attackMs = 10, releaseMs = 150, makeupDb = 0, mix = 1;
    };
    static constexpr float kKneeDb = 6.0f;
    void prepare(float sr);
    void reset();
    /// key: n linear levels to listen to instead of the input (nullptr: the input).
    void process(float *l, float *r, int n, const float *key, const Settings &s);
    /// The gain reduction now, dB >= 0.
    float reductionDb() const { return grDb_; }
    /// The steady gain reduction (dB >= 0) for a level (dBFS).
    static float staticReductionDb(float levelDb, float threshDb, float ratio);

private:
    float sr_ = 48000;
    float grDb_ = 0;
    bool active_ = false;
    Ramp mix_, makeup_;
};

/// Waveshaping distortion (SCDistType): u = gain·x + bias goes through the shaper, less what silence gives (the
/// shaper at `bias`), then a DC blocker. Run at twice the rate (halfband filters up and down) with first-order
/// antiderivative antialiasing (ADAA) there: each sample is the mean of the shaper over the segment from the last u to
/// this one, (F(u1) - F(u0)) / (u1 - u0). Together they keep the folds' harmonics from aliasing back down (a triangle
/// fold's corners make them endless). The filters delay the wet signal `kLatency` samples; the dry signal is always
/// delayed as much (even at MIX 0), so the track's timing never moves with MIX or the ON switch. Gain and bias ramp
/// across each block, a new type crossfades over one block, MIX ramps; at MIX 0 only the dry delay runs.
class Distortion {
public:
    struct Settings {
        int type = 0; // SCDistType
        float drive = 0.5f, bias = 0, mix = 1;
    };
    static constexpr int kTaps = 47;                  // halfband filter length (at twice the rate)
    static constexpr int kLatency = (kTaps - 1) / 2;  // up + down: kTaps - 1 samples at twice the rate

    void prepare(float sr);
    void reset();
    void process(float *l, float *r, int n, const Settings &s);

    /// The gain into the shaper for a DRIVE (0..1): 1 + 24·DRIVE², 0..28 dB.
    static float gain(float drive) { return 1.0f + 24.0f * drive * drive; }
    /// The shaper, and an antiderivative of it.
    static double shape(int type, double u);
    static double antiderivative(int type, double u);
    /// What the shaper's output is scaled by at a gain: SOFT is normalised so a full-scale input stays full scale.
    static double outputScale(int type, double gain);

private:
    /// The ADAA of one type for one channel: its last F (the last u is shared).
    double adaa(int type, double u, double u0, double &F0) const;

    static constexpr int kEven = (kTaps + 1) / 2;     // the halfband's non-zero taps beside its centre
    float sr_ = 48000;
    bool active_ = false;
    int type_ = 0;
    // halfband taps at even offsets from the centre's neighbours (scaled for each use), and the centre
    float hb_[kEven] = {};
    float hbCentre_ = 0.5f;
    struct Channel {
        // Rings written twice over (at i and i + length), so the newest `length` samples are always contiguous.
        float up[2 * kEven] = {};     // last base-rate inputs (upsampler)
        float down[2 * kTaps] = {};   // last twice-rate shaped samples (downsampler)
        int upW = 0, downW = 0;       // where the next sample goes
        float dry[kLatency + 1] = {}; // dry delay ring
        int dryW = 0;
        double u0 = 0, F0 = 0, F0from = 0;
        float dcX = 0, dcY = 0;
    } ch_[2];
    float dcR_ = 0.999f;
    Ramp mix_, gain_, bias_;
};

/// 8-line feedback delay network reverb (Hadamard mixing, two allpass diffusers inside each line) with input
/// diffusion, modulation and shimmer feedback (`Shimmer`, fed back into the input and also mixed into the output, so a high
/// SHIMMER is heard as its own voice in the tail). Every length scales with SIZE.
class Reverb {
public:
    void prepare(float sr);
    struct ShimmerSettings {
        float amount = 0, tone = 0.5f, detune = 0.3f;
        int interval = 0; // SCShimmerInterval
    };
    void process(const float *inL, const float *inR, float *outL, float *outR, int n, float decaySeconds,
                 float damping, const ShimmerSettings &shimmer, float size = 1.0f);

    static constexpr float kMinSize = 0.25f, kMaxSize = 2.0f;

private:
    static constexpr int N = 8, kInAps = 4;
    /// A Schroeder allpass whose length (frames, fractional) can glide: SIZE scales it.
    struct Allpass {
        std::vector<float> buf;
        size_t mask = 0, w = 0;
        float base = 0, g = 0.6f;
        void prepare(float frames, float g);
        float process(float x, float scale) {
            const double rp = (double)w + (double)(mask + 1) - (double)(base * scale);
            const size_t i = (size_t)rp;
            const float f = (float)(rp - (double)i);
            const float a = buf[i & mask], b = buf[(i + 1) & mask];
            const float v = a + (b - a) * f;
            const float in = x + g * v;
            buf[w] = in;
            w = (w + 1) & mask;
            return v - g * in;
        }
    };
    struct Line {
        std::vector<float> buf;
        size_t mask = 0, w = 0;
        float base = 0;  // length at SIZE 1, in frames
        float lp = 0;
        Allpass ap1, ap2; // inside the loop: each pass is smeared, so echoes thicken fast and nothing rings
    };
    float size_ = 1, sizeSmooth_ = 0;
    Line lines_[N];
    Allpass inL_[kInAps], inR_[kInAps];
    float modPhase_[N] = {}, modPrev_[N] = {};
    float sr_ = 48000;
    Shimmer shimmer_;
    float shimmerSig_[2] = {}, shimmerAmount_ = 0;
};

/// A track's EQ: a 12 dB/oct high pass, three bands (bells; the first can be a low shelf, the last a high shelf) and
/// a low pass (12 or 24 dB/oct, resonant), each a Simper state-variable filter whose response is a mix of its outputs, so it stays
/// stable and quiet while modulated. The high pass at kEqHpOff and the low pass at kEqLpOff pass the signal untouched.
/// Each block's settings glide in from the last block's, sample by sample. In place. `on` crossfades it in or out
/// over 5 ms; fully off it costs nothing, and starts from a clean state when switched back on.
class Eq {
public:
    static constexpr int kBands = 3;
    struct Settings {
        float hp, lp;                                   // Hz
        float hpQ, lpQ;                                 // their resonance (0.707: flat)
        float hpSteep, lpSteep;                         // 0: 12 dB/oct … 1: 24 dB/oct
        float freq[kBands], gain[kBands], q[kBands];    // Hz, dB, Q
        bool lowShelf, highShelf;                       // band 1 / band 3 as shelves
    };
    void prepare(float sr);
    void reset();
    void process(float *l, float *r, int n, const Settings &s, bool on);
    /// The settings' gain in dB at each of `count` frequencies, at sample rate `sr` (exact, not an estimate).
    static void response(const Settings &s, float sr, const float *hz, float *db, int count, int stage = -1);

private:
    // high pass, bands, low pass, then the second stages of the passes (24 dB/oct; the input as it is at 12)
    static constexpr int kStages = kBands + 4;
    struct Coefs {
        float g, k, m0, m1, m2; // out = m0 * in + m1 * band + m2 * low
    };
    static void targets(const Settings &s, float sr, Coefs *out);
    Coefs cur_[kStages] = {};
    float ic1_[kStages][2] = {}, ic2_[kStages][2] = {};
    float sr_ = 48000;
    float wet_ = 0;     // 0 bypassed … 1 fully on
    float steep_[2] = {}; // the passes' slopes as heard, gliding to the settings' over 5 ms (high, low)
    bool fresh_ = true; // the next block starts at its own settings (no glide) with cleared filters
};

} // namespace sc
