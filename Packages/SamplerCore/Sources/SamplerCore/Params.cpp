#include "Params.hpp"

#include "DSP.hpp"

#include <cmath>
#include <cstdio>
#include <iterator>

namespace sc {
namespace {

constexpr float kSyncCycles[] = {0.25f, 0.5f, 1, 2, 3, 4, 6, 8, 12, 16, 24, 32};
constexpr int kSyncCount = sizeof(kSyncCycles) / sizeof(kSyncCycles[0]);

struct Table {
    ParamDef defs[SC_PARAM_COUNT];
    int dests[SC_TRACK_PARAM_COUNT + 1];
    int destCount = 0;
    char seqNames[SC_NUM_MODS][3][24];
    char stepNames[SC_NUM_MODS][SC_SEQ_STEPS][20];
    char stepShort[SC_SEQ_STEPS][8];

    void set(int id, const char *name, const char *shortName, float mn, float mx, float df, SCUnit unit,
             bool mod = false, bool discrete = false, float curve = 1.0f) {
        defs[id] = ParamDef{name, shortName, mn, mx, df, unit, id >= SC_TRACK_PARAM_COUNT, mod, discrete, curve};
    }

    Table() {
        const bool M = true;   // modulatable
        const bool D = true;   // discrete

        set(SC_P_MODE, "Mode", "MODE", 0, 2, 0, SC_UNIT_CHOICE, false, D);

        set(SC_P_SPEED, "Speed", "SPEED", -5, 5, 1, SC_UNIT_SPEED, M);
        set(SC_P_START, "Start", "START", 0, 1, 0, SC_UNIT_PERCENT, M);
        set(SC_P_END, "End", "END", 0, 1, 1, SC_UNIT_PERCENT, M);
        set(SC_P_DUB_FEEDBACK, "Dub Feedback", "DUB FB", 0, 1, 0.85f, SC_UNIT_PERCENT);
        set(SC_P_BRAKE, "Tape Brake", "TAPE BRAKE", 0, 2, 0.25f, SC_UNIT_SECONDS, false, false, 2.0f);
        set(SC_P_SCRUB, "Scrub", "SCRUB", 0, 1, 0, SC_UNIT_CHOICE, false, D);
        set(SC_P_KEEP_PITCH, "Keep Pitch", "KEEP PITCH", 0, 1, 0, SC_UNIT_CHOICE, false, D);

        set(SC_P_WOW, "Wow", "WOW", 0, 1, 0, SC_UNIT_PERCENT, M, false, 2.0f);
        set(SC_P_FLUTTER, "Flutter", "FLUTTER", 0, 1, 0, SC_UNIT_PERCENT, M, false, 2.0f);
        set(SC_P_HISS, "Hiss", "HISS", 0, 1, 0, SC_UNIT_PERCENT, M);
        set(SC_P_HEAD2, "Head 2", "HEAD 2", 0, 1, 0, SC_UNIT_CHOICE, false, D);
        set(SC_P_HEAD2_OFFSET, "Head 2 Offset", "H2 OFFSET", 0, 1, 0.25f, SC_UNIT_PERCENT, M, false, 2.0f);
        set(SC_P_HEAD2_LEVEL, "Head 2 Level", "H2 LEVEL", 0, 1, 0.6f, SC_UNIT_PERCENT, M);
        set(SC_P_BOUNCE, "Bounce", "BOUNCE", 0, 1, 0, SC_UNIT_CHOICE, false, D);

        set(SC_P_SLICES, "Slices", "SLICES", 1, 16, 8, SC_UNIT_INTEGER, M, D);
        set(SC_P_ORDER, "Slice Playback", "SLICE PLAYBACK", 0, SC_ORDER_COUNT - 1, SC_ORDER_FORWARD, SC_UNIT_CHOICE, false, D);
        set(SC_P_GATE, "Gate", "GATE", 0.05f, 1, 1, SC_UNIT_PERCENT, M);
        set(SC_P_CHANCE, "Chance", "CHANCE", 0, 1, 1, SC_UNIT_PERCENT, M);
        set(SC_P_ATTACK, "Attack", "ATTACK", 0, 1, 0, SC_UNIT_PERCENT, M, false, 2.0f);

        // Default: half the default SPRAY, so the spray band starts at the loop start instead of wrapping to its end.
        set(SC_P_GRAIN_POS, "Position", "POS", 0, 1, 0.1f, SC_UNIT_PERCENT, M);
        set(SC_P_GRAIN_SIZE, "Grain Size", "SIZE", 10, 1000, 120, SC_UNIT_MS, M, false, 2.5f);
        set(SC_P_GRAIN_DENSITY, "Density", "DENSITY", 1, 120, 20, SC_UNIT_PER_SECOND, M, false, 2.0f);
        set(SC_P_GRAIN_SYNC, "Density Sync", "SYNC", 0, 1, 0, SC_UNIT_CHOICE, false, D);
        // Not an LFO destination of its own: an LFO on DENSITY moves it while synced (Track::updateParams).
        set(SC_P_GRAIN_NOTE, "Density Note", "DENSITY", 0, kNoteCount - 1, kNoteCount - 1 - 4, SC_UNIT_NOTE, false, D); // 1/16
        set(SC_P_GRAIN_SPRAY, "Spray", "SPRAY", 0, 1, 0.2f, SC_UNIT_PERCENT, M);
        set(SC_P_GRAIN_PITCH, "Pitch", "PITCH", -24, 24, 0, SC_UNIT_SEMITONES, M);
        set(SC_P_GRAIN_SPREAD, "L/R Spread", "L/R SPREAD", 0, 1, 0.5f, SC_UNIT_PERCENT, M);
        set(SC_P_GRAIN_SHAPE, "Grain Shape", "SHAPE", -1, 1, 0, SC_UNIT_BIPOLAR, M);
        set(SC_P_GRAIN_REVERSE, "Reverse", "REVERSE", 0, 1, 0, SC_UNIT_PERCENT, M);
        set(SC_P_GRAIN_PITCH_SPRAY, "Pitch Spray", "PITCH SPRAY", 0, 12, 0, SC_UNIT_SEMITONES, M, false, 2.0f);

        set(SC_P_CRUSH_ON, "Bitcrush On", "ON", 0, 1, 0, SC_UNIT_CHOICE, false, D);
        set(SC_P_CRUSH_BITS, "Bitcrush Bits", "BITS", 1, 16, 8, SC_UNIT_BITS, M);
        set(SC_P_CRUSH_RATE, "Bitcrush Rate", "RATE", 100, 48000, 48000, SC_UNIT_HZ, M, false, 3.0f);
        set(SC_P_CRUSH_MIX, "Bitcrush Mix", "MIX", 0, 1, 1, SC_UNIT_PERCENT, M);
        set(SC_P_RING_ON, "Ringmod On", "ON", 0, 1, 0, SC_UNIT_CHOICE, false, D);
        set(SC_P_RING_FREQ, "Ringmod Freq", "FREQ", 1, 5000, 220, SC_UNIT_HZ, M, false, 3.0f);
        set(SC_P_RING_MIX, "Ringmod Mix", "MIX", 0, 1, 0.5f, SC_UNIT_PERCENT, M);
        set(SC_P_PITCH_ON, "Pitch On", "ON", 0, 1, 0, SC_UNIT_CHOICE, false, D);
        set(SC_P_PITCH_SHIFT, "Pitch Shift", "SHIFT", -24, 24, 0, SC_UNIT_SEMITONES, M, D);
        set(SC_P_PITCH_INTERVAL, "Doubler Interval", "INTERVAL", 0, 12, 7, SC_UNIT_SEMITONES, M, D);
        set(SC_P_PITCH_DIRECTION, "Doubler Direction", "DIRECTION", 0, SC_DOUBLER_COUNT - 1, SC_DOUBLER_UP, SC_UNIT_CHOICE, false, D);
        set(SC_P_PITCH_DOUBLE, "Doubler Level", "DOUBLE", 0, 1, 0.6f, SC_UNIT_PERCENT, M);
        set(SC_P_PITCH_MIX, "Pitch Mix", "MIX", 0, 1, 0.5f, SC_UNIT_PERCENT, M);
        set(SC_P_PHASER_ON, "Phaser On", "ON", 0, 1, 0, SC_UNIT_CHOICE, false, D);
        set(SC_P_PHASER_RATE, "Phaser Rate", "RATE", 0.02f, 5, 0.3f, SC_UNIT_HZ, M, false, 2.5f);
        set(SC_P_PHASER_DEPTH, "Phaser Depth", "DEPTH", 0, 1, 0.7f, SC_UNIT_PERCENT, M);
        set(SC_P_PHASER_FEEDBACK, "Phaser Feedback", "FDBK", 0, 1, 0.5f, SC_UNIT_PERCENT, M);
        set(SC_P_PHASER_MIX, "Phaser Mix", "MIX", 0, 1, 1, SC_UNIT_PERCENT, M);
        set(SC_P_CHORUS_ON, "Chorus On", "ON", 0, 1, 0, SC_UNIT_CHOICE, false, D);
        set(SC_P_CHORUS_RATE, "Chorus Rate", "RATE", 0.05f, 5, 0.6f, SC_UNIT_HZ, M, false, 2.5f);
        set(SC_P_CHORUS_DEPTH, "Chorus Depth", "DEPTH", 0, 1, 0.5f, SC_UNIT_PERCENT, M);
        set(SC_P_CHORUS_MIX, "Chorus Mix", "MIX", 0, 1, 0.5f, SC_UNIT_PERCENT, M);
        set(SC_P_DIST_ON, "Distortion On", "ON", 0, 1, 0, SC_UNIT_CHOICE, false, D);
        set(SC_P_DIST_TYPE, "Distortion Type", "TYPE", 0, SC_DIST_TYPE_COUNT - 1, SC_DIST_SOFT, SC_UNIT_CHOICE, false, D);
        set(SC_P_DIST_DRIVE, "Distortion Drive", "DRIVE", 0, 1, 0.5f, SC_UNIT_PERCENT, M);
        set(SC_P_DIST_BIAS, "Distortion Bias", "BIAS", -1, 1, 0, SC_UNIT_BIPOLAR, M);
        set(SC_P_DIST_MIX, "Distortion Mix", "MIX", 0, 1, 1, SC_UNIT_PERCENT, M);

        set(SC_P_FILTER_ON, "Filter On", "ON", 0, 1, 0, SC_UNIT_CHOICE, false, D);
        set(SC_P_FILTER, "Filter", "FILTER", -1, 1, 0, SC_UNIT_FILTER, M);
        set(SC_P_RESONANCE, "Resonance", "RESO", 0, 1, 0.2f, SC_UNIT_PERCENT, M);
        set(SC_P_FILTER_MIX, "Filter Mix", "MIX", 0, 1, 1, SC_UNIT_PERCENT, M);
        set(SC_P_FILTER_TYPE, "Filter Type", "TYPE", 0, SC_FILTER_TYPE_COUNT - 1, SC_FILTER_DJ, SC_UNIT_CHOICE, false, D);
        set(SC_P_FILTER_KEY, "Comb Key Snap", "KEY", 0, SC_SCALE_COUNT - 1, 0, SC_UNIT_CHOICE, false, D);
        set(SC_P_FILTER_ROOT, "Comb Key Root", "ROOT", 0, 11, 0, SC_UNIT_CHOICE, false, D);
        set(SC_P_FILTER_SIZE, "Formant Size", "SIZE", -1, 1, 0, SC_UNIT_BIPOLAR, M);
        set(SC_P_COMP_ON, "Compressor On", "ON", 0, 1, 0, SC_UNIT_CHOICE, false, D);
        set(SC_P_COMP_KEY, "Comp Sidechain", "KEY", 0, SC_COMP_KEY_TRACK1 + SC_NUM_TRACKS - 1, SC_COMP_KEY_SELF,
            SC_UNIT_CHOICE, false, D);
        set(SC_P_COMP_NOTE, "Comp Note", "EVERY", 0, kNoteCount - 1, 10, SC_UNIT_NOTE, false, D); // 1/4
        set(SC_P_COMP_THRESH, "Comp Threshold", "THRESH", -40, 0, -18, SC_UNIT_DB, M);
        set(SC_P_COMP_RATIO, "Comp Ratio", "RATIO", 1, 20, 4, SC_UNIT_RATIO, M, false, kLogCurve);
        set(SC_P_COMP_ATTACK, "Comp Attack", "ATTACK", 0.5f, 100, 10, SC_UNIT_MS, M, false, kLogCurve);
        set(SC_P_COMP_RELEASE, "Comp Release", "RELEASE", 10, 1000, 150, SC_UNIT_MS, M, false, kLogCurve);
        set(SC_P_COMP_MAKEUP, "Comp Makeup", "MAKEUP", 0, 24, 0, SC_UNIT_DB, M);
        set(SC_P_COMP_MIX, "Comp Mix", "MIX", 0, 1, 1, SC_UNIT_PERCENT, M);
        // Default: distortion before the filter (the filter tames what it adds), the rest in SCInsert order.
        static constexpr int32_t kDefaultOrder[SC_NUM_INSERTS] = {SC_FX_CRUSH, SC_FX_RING,   SC_FX_PITCH, SC_FX_PHASER,
                                                                  SC_FX_CHORUS, SC_FX_DIST, SC_FX_FILTER, SC_FX_COMP};
        set(SC_P_FX_ORDER, "FX Order", "ORDER", 0, SC_FX_ORDER_COUNT - 1, (float)encodeFxOrder(kDefaultOrder),
            SC_UNIT_INTEGER, false, D);
        // EQ frequencies and Qs on a log scale (kLogCurve), as on the EQ's graph, so LFOs sweep them evenly.
        set(SC_P_EQ_ON, "EQ On", "ON", 0, 1, 0, SC_UNIT_CHOICE, false, D);
        set(SC_P_EQ_HP_FREQ, "EQ High Pass", "HIGH PASS", kEqHpOff, 2000, kEqHpOff, SC_UNIT_HZ, M, false, kLogCurve);
        set(SC_P_EQ_HP_Q, "EQ High Pass Q", "Q", 0.5f, 8, 0.7071f, SC_UNIT_PLAIN, M, false, kLogCurve);
        set(SC_P_EQ_HP_SLOPE, "EQ High Pass Slope", "SLOPE", 0, 1, 0, SC_UNIT_CHOICE, false, D);
        set(SC_P_EQ_B1_FREQ, "EQ Band 1 Freq", "FREQ", 20, 20000, 120, SC_UNIT_HZ, M, false, kLogCurve);
        set(SC_P_EQ_B1_GAIN, "EQ Band 1 Gain", "GAIN", -18, 18, 0, SC_UNIT_DB, M);
        set(SC_P_EQ_B1_Q, "EQ Band 1 Q", "Q", 0.2f, 10, 0.7f, SC_UNIT_PLAIN, M, false, kLogCurve);
        set(SC_P_EQ_B1_SHAPE, "EQ Band 1 Shelf", "SHELF", 0, 1, 0, SC_UNIT_CHOICE, false, D);
        set(SC_P_EQ_B2_FREQ, "EQ Band 2 Freq", "FREQ", 20, 20000, 1000, SC_UNIT_HZ, M, false, kLogCurve);
        set(SC_P_EQ_B2_GAIN, "EQ Band 2 Gain", "GAIN", -18, 18, 0, SC_UNIT_DB, M);
        set(SC_P_EQ_B2_Q, "EQ Band 2 Q", "Q", 0.2f, 10, 0.7f, SC_UNIT_PLAIN, M, false, kLogCurve);
        set(SC_P_EQ_B3_FREQ, "EQ Band 3 Freq", "FREQ", 20, 20000, 5000, SC_UNIT_HZ, M, false, kLogCurve);
        set(SC_P_EQ_B3_GAIN, "EQ Band 3 Gain", "GAIN", -18, 18, 0, SC_UNIT_DB, M);
        set(SC_P_EQ_B3_Q, "EQ Band 3 Q", "Q", 0.2f, 10, 0.7f, SC_UNIT_PLAIN, M, false, kLogCurve);
        set(SC_P_EQ_B3_SHAPE, "EQ Band 3 Shelf", "SHELF", 0, 1, 0, SC_UNIT_CHOICE, false, D);
        set(SC_P_EQ_LP_FREQ, "EQ Low Pass", "LOW PASS", 1000, kEqLpOff, kEqLpOff, SC_UNIT_HZ, M, false, kLogCurve);
        set(SC_P_EQ_LP_Q, "EQ Low Pass Q", "Q", 0.5f, 8, 0.7071f, SC_UNIT_PLAIN, M, false, kLogCurve);
        set(SC_P_EQ_LP_SLOPE, "EQ Low Pass Slope", "SLOPE", 0, 1, 0, SC_UNIT_CHOICE, false, D);
        set(SC_P_LEVEL, "Level", "LEVEL", 0, 1, 0.8f, SC_UNIT_PERCENT, M);
        set(SC_P_PAN, "Pan", "PAN", -1, 1, 0, SC_UNIT_PAN, M);
        set(SC_P_MUTE, "Mute", "MUTE", 0, 1, 0, SC_UNIT_CHOICE, false, D);
        set(SC_P_SOLO, "Solo", "SOLO", 0, 1, 0, SC_UNIT_CHOICE, false, D);
        set(SC_P_SEND_DELAY, "Delay Send", "DELAY", 0, 1, 0, SC_UNIT_PERCENT, M);
        set(SC_P_SEND_REVERB, "Reverb Send", "REVERB", 0, 1, 0.2f, SC_UNIT_PERCENT, M);
        set(SC_P_REC_SOURCE, "Rec Source", "REC SOURCE", 0, SC_REC_SOURCE_COUNT - 1, SC_REC_INPUT, SC_UNIT_CHOICE, false, D);
        set(SC_P_REC_BARS, "Loop Bars", "BARS", 0, kRecBarsChoices - 1, 1, SC_UNIT_CHOICE, false, D);
        set(SC_P_LAUNCH, "Sync", "SYNC", 0, SC_LAUNCH_COUNT - 1, SC_LAUNCH_OFF, SC_UNIT_CHOICE, false, D);
        set(SC_P_SNAP_CALIPER, "Snap Caliper", "SNAP CALIPER", 0, 1, 1, SC_UNIT_CHOICE, false, D);

        static const char *shapeNames[SC_NUM_MODS] = {"LFO 1 Shape", "LFO 2 Shape", "LFO 3 Shape", "LFO 4 Shape"};
        static const char *rateNames[SC_NUM_MODS] = {"LFO 1 Rate", "LFO 2 Rate", "LFO 3 Rate", "LFO 4 Rate"};
        static const char *depthNames[SC_NUM_MODS] = {"LFO 1 Depth", "LFO 2 Depth", "LFO 3 Depth", "LFO 4 Depth"};
        static const char *syncNames[SC_NUM_MODS] = {"LFO 1 Sync", "LFO 2 Sync", "LFO 3 Sync", "LFO 4 Sync"};
        static const char *destNames[SC_NUM_MODS] = {"LFO 1 Dest", "LFO 2 Dest", "LFO 3 Dest", "LFO 4 Dest"};
        static const char *onNames[SC_NUM_MODS] = {"LFO 1 On", "LFO 2 On", "LFO 3 On", "LFO 4 On"};
        static const char *typeNames[SC_NUM_MODS] = {"LFO 1 Type", "LFO 2 Type", "LFO 3 Type", "LFO 4 Type"};
        static const char *triggerNames[SC_NUM_MODS] = {"LFO 1 Trigger", "LFO 2 Trigger", "LFO 3 Trigger",
                                                        "LFO 4 Trigger"};
        static const char *attackNames[SC_NUM_MODS] = {"LFO 1 Attack", "LFO 2 Attack", "LFO 3 Attack", "LFO 4 Attack"};
        static const char *decayNames[SC_NUM_MODS] = {"LFO 1 Decay", "LFO 2 Decay", "LFO 3 Decay", "LFO 4 Decay"};
        static const char *threshNames[SC_NUM_MODS] = {"LFO 1 Threshold", "LFO 2 Threshold", "LFO 3 Threshold",
                                                       "LFO 4 Threshold"};
        static const char *noteNames[SC_NUM_MODS] = {"LFO 1 Note", "LFO 2 Note", "LFO 3 Note", "LFO 4 Note"};
        static const char *envDepthNames[SC_NUM_MODS] = {"LFO 1 Env Depth", "LFO 2 Env Depth", "LFO 3 Env Depth",
                                                         "LFO 4 Env Depth"};
        for (int m = 0; m < SC_NUM_MODS; ++m) {
            set(modParam(m, SC_MOD_SHAPE), shapeNames[m], "SHAPE", 0, SC_SHAPE_COUNT - 1, SC_SHAPE_SINE, SC_UNIT_CHOICE, false, D);
            // RATE and DEPTH are modulatable, so one LFO can drive another (see Track::updateParams).
            set(modParam(m, SC_MOD_RATE), rateNames[m], "RATE", 0, 1, 0.45f, SC_UNIT_MOD_RATE, M);
            // Curve 2: half the knob travel is a 25% swing, so small depths get most of the knob.
            set(modParam(m, SC_MOD_DEPTH), depthNames[m], "DEPTH", 0, 1, 0.25f, SC_UNIT_PERCENT, M, false, 2.0f);
            set(modParam(m, SC_MOD_SYNC), syncNames[m], "SYNC", 0, 1, 1, SC_UNIT_CHOICE, false, D);
            // Every LFO has a destination (1 = the first, SPEED); its ON switch takes the place of "none".
            set(modParam(m, SC_MOD_DEST), destNames[m], "DEST", 1, 1, 1, SC_UNIT_CHOICE, false, D); // max fixed below
            // "ON / OFF": a bare "ON" would read as the switch's state.
            set(modParam(m, SC_MOD_ON), onNames[m], "ON / OFF", 0, 1, 0, SC_UNIT_CHOICE, false, D);
            // Envelope (SC_MOD_TYPE): what fires it, its rise and fall, and how far it moves its destination.
            set(modParam(m, SC_MOD_TYPE), typeNames[m], "TYPE", 0, SC_MOD_TYPE_COUNT - 1, 0, SC_UNIT_CHOICE, false, D);
            set(modParam(m, SC_MOD_TRIGGER), triggerNames[m], "TRIGGER", 0, SC_ENV_TRIGGER_COUNT - 1, SC_ENV_LEVEL, SC_UNIT_CHOICE, false, D);
            set(modParam(m, SC_MOD_ATTACK), attackNames[m], "ATTACK", 1, 2000, 2, SC_UNIT_MS, false, false, kLogCurve);
            set(modParam(m, SC_MOD_DECAY), decayNames[m], "DECAY", 10, 5000, 250, SC_UNIT_MS, false, false, kLogCurve);
            set(modParam(m, SC_MOD_THRESH), threshNames[m], "THRESH", -60, 0, -24, SC_UNIT_DB);
            set(modParam(m, SC_MOD_NOTE), noteNames[m], "EVERY", 0, kNoteCount - 1, 10, SC_UNIT_NOTE, false, D); // 1/4
            set(modParam(m, SC_MOD_ENV_DEPTH), envDepthNames[m], "DEPTH", -1, 1, 0.5f, SC_UNIT_BIPOLAR, M);
            // Sequence (SC_MOD_TYPE_SEQ): what picks its step, the glide between steps (modulatable, like RATE), and
            // each step's value (drawn on the step editor; not destinations: a pattern isn't something to wobble).
            std::snprintf(seqNames[m][0], sizeof seqNames[m][0], "LFO %d Seq Trigger", m + 1);
            std::snprintf(seqNames[m][1], sizeof seqNames[m][1], "LFO %d Glide", m + 1);
            set(modParam(m, SC_MOD_SEQ_TRIGGER), seqNames[m][0], "TRIGGER", 0, SC_ENV_TRIGGER_COUNT - 1, SC_ENV_LOOP, SC_UNIT_CHOICE, false, D);
            set(modParam(m, SC_MOD_GLIDE), seqNames[m][1], "GLIDE", 0, 1000, 5, SC_UNIT_MS, M, false, 3.0f);
            // An envelope on Level or Input: whether it fires at THRESH or follows the loudness.
            std::snprintf(seqNames[m][2], sizeof seqNames[m][2], "LFO %d Respond To", m + 1);
            set(modParam(m, SC_MOD_RESPONSE), seqNames[m][2], "RESPOND TO", 0, SC_MOD_RESPONSE_COUNT - 1, SC_MOD_RESPONSE_THRESHOLD,
                SC_UNIT_CHOICE, false, D);
            for (int k = 0; k < SC_SEQ_STEPS; ++k) {
                std::snprintf(stepNames[m][k], sizeof stepNames[m][k], "LFO %d Step %d", m + 1, k + 1);
                std::snprintf(stepShort[k], sizeof stepShort[k], "STEP %d", k + 1);
                set(modParam(m, SC_MOD_STEP1 + k), stepNames[m][k], stepShort[k], -1, 1, 0, SC_UNIT_BIPOLAR);
            }
        }

        set(SC_G_DELAY_TIME, "Delay Time", "TIME", 10, 2000, 375, SC_UNIT_MS, false, false, 2.0f);
        set(SC_G_DELAY_SYNC, "Delay Sync", "SYNC", 0, 1, 0, SC_UNIT_CHOICE, false, D);
        set(SC_G_DELAY_NOTE, "Delay Note", "TIME", 0, kNoteCount - 1, 9, SC_UNIT_NOTE, false, D); // 1/8D: 375 ms at 120
        set(SC_G_DELAY_FEEDBACK, "Delay Feedback", "FEEDBACK", 0, 1, 0.45f, SC_UNIT_PERCENT);
        set(SC_G_DELAY_TONE, "Delay Tone", "TONE", 0, 1, 0.8f, SC_UNIT_PERCENT);
        set(SC_G_DELAY_LEVEL, "Delay Return", "RETURN", 0, 1, 0.8f, SC_UNIT_PERCENT);
        set(SC_G_DELAY_REVERSE, "Delay Reverse", "REVERSE", 0, 1, 0, SC_UNIT_CHOICE, false, D);
        set(SC_G_DELAY_WIDTH, "Delay L/R Spread", "L/R SPREAD", 0, 1, 1, SC_UNIT_PERCENT);
        set(SC_G_REVERB_DECAY, "Reverb Decay", "DECAY", 0.3f, 20, 3.5f, SC_UNIT_SECONDS, false, false, 2.0f);
        set(SC_G_REVERB_DAMP, "Reverb Damping", "DAMP", 0, 1, 0.4f, SC_UNIT_PERCENT);
        set(SC_G_REVERB_SIZE, "Reverb Size", "SIZE", 0.25f, 2, 1, SC_UNIT_SPEED);
        set(SC_G_SHIMMER, "Shimmer", "SHIMMER", 0, 1, 0, SC_UNIT_PERCENT);
        set(SC_G_SHIMMER_TONE, "Shimmer Tone", "TONE", 0, 1, 0.45f, SC_UNIT_PERCENT);
        set(SC_G_SHIMMER_INTERVAL, "Shimmer Interval", "INTERVAL", 0, SC_SHIMMER_INTERVAL_COUNT - 1, SC_SHIMMER_OCTAVE,
            SC_UNIT_CHOICE, false, D);
        set(SC_G_SHIMMER_DETUNE, "Shimmer Detune", "DETUNE", 0, 1, 0.35f, SC_UNIT_PERCENT);
        set(SC_G_REVERB_LEVEL, "Reverb Return", "RETURN", 0, 1, 0.8f, SC_UNIT_PERCENT);
        set(SC_G_MONITOR, "Input Monitor", "MONITOR", 0, 1, 0, SC_UNIT_PERCENT);
        // Output level while recording from the mic on the speaker: lower keeps more of the loop out of the take,
        // higher lets the player hear it better. Off: the loop plays at full level (and bleeds in at full level).
        set(SC_G_REC_DUCK_ON, "Record Duck", "DUCK", 0, 1, 1, SC_UNIT_CHOICE, false, D);
        set(SC_G_REC_DUCK, "Duck Amount", "DUCK AMOUNT", -60, 0, -12, SC_UNIT_DB);
        set(SC_G_REC_ECHO_CANCEL, "Echo Cancel", "ECHO CANCEL", 0, 1, 1, SC_UNIT_CHOICE, false, D);
        set(SC_G_MASTER, "Master", "MASTER", 0, 1, 0.85f, SC_UNIT_PERCENT);
        set(SC_G_TEMPO, "Tempo", "TEMPO", 40, 240, 120, SC_UNIT_BPM, false, D);
        set(SC_G_METER, "Time Signature", "TIME SIG", 0, kMeterChoices - 1, 2, SC_UNIT_CHOICE, false, D);
        set(SC_G_CLICK, "Click", "CLICK", 0, SC_CLICK_COUNT - 1, SC_CLICK_REC, SC_UNIT_CHOICE, false, D);
        set(SC_G_CLICK_LEVEL, "Click Level", "LEVEL", 0, 1, 0.3f, SC_UNIT_PERCENT);
        set(SC_G_CLICK_PITCH, "Click Pitch", "PITCH", -12, 12, 0, SC_UNIT_SEMITONES, false, D);

        dests[0] = -1;
        for (int p = 0; p < SC_TRACK_PARAM_COUNT; ++p)
            if (defs[p].modulatable) dests[++destCount] = p;
        for (int m = 0; m < SC_NUM_MODS; ++m) defs[modParam(m, SC_MOD_DEST)].maxValue = (float)destCount;
    }
};

const Table &table() {
    static const Table t;
    return t;
}

} // namespace

bool isValidParam(int id) { return id >= 0 && id < SC_PARAM_COUNT; }

const ParamDef &paramDef(int id) { return table().defs[id]; }

int modDestCount() { return table().destCount; }

int modDestParam(int destIndex) {
    const auto &t = table();
    if (destIndex < 1 || destIndex > t.destCount) return -1;
    return t.dests[destIndex];
}

float clampParam(int id, float value) {
    const auto &d = paramDef(id);
    if (!std::isfinite(value)) value = d.defaultValue;
    float v = value < d.minValue ? d.minValue : (value > d.maxValue ? d.maxValue : value);
    if (d.discrete) v = std::round(v);
    return v;
}

float toNorm(int id, float value) {
    const auto &d = paramDef(id);
    if (d.curve == kLogCurve) return clampf(std::log(value / d.minValue) / std::log(d.maxValue / d.minValue), 0, 1);
    float n = (value - d.minValue) / (d.maxValue - d.minValue);
    n = n < 0 ? 0 : (n > 1 ? 1 : n);
    if (d.curve != 1.0f) n = std::pow(n, 1.0f / d.curve);
    return n;
}

float fromNorm(int id, float norm) {
    const auto &d = paramDef(id);
    float n = norm < 0 ? 0 : (norm > 1 ? 1 : norm);
    if (d.curve == kLogCurve) return clampParam(id, d.minValue * std::pow(d.maxValue / d.minValue, n));
    if (d.curve != 1.0f) n = std::pow(n, d.curve);
    float v = d.minValue + n * (d.maxValue - d.minValue);
    if (d.discrete) v = std::round(v);
    return v;
}

float combDelayHz(float filter) {
    return kCombLowHz * std::pow(kCombHighHz / kCombLowHz, std::fmin(std::fabs(filter), 1.0f));
}

// Pitch classes of each SCCombScale from its root, bit i = i semitones up.
constexpr uint16_t kScaleMasks[SC_SCALE_COUNT] = {
    0xFFF,                                                                  // off (unused)
    0xFFF,                                                                  // chromatic
    (1 << 0) | (1 << 2) | (1 << 4) | (1 << 5) | (1 << 7) | (1 << 9) | (1 << 11), // major
    (1 << 0) | (1 << 2) | (1 << 3) | (1 << 5) | (1 << 7) | (1 << 8) | (1 << 10), // natural minor
    (1 << 0) | (1 << 2) | (1 << 3) | (1 << 5) | (1 << 7) | (1 << 9) | (1 << 10), // dorian
    (1 << 0) | (1 << 2) | (1 << 4) | (1 << 5) | (1 << 7) | (1 << 9) | (1 << 10), // mixolydian
    (1 << 0) | (1 << 2) | (1 << 4) | (1 << 7) | (1 << 9),                   // major pentatonic
    (1 << 0) | (1 << 3) | (1 << 5) | (1 << 7) | (1 << 10),                  // minor pentatonic
};

int combScaleNotes(int scale) {
    if (scale < 0 || scale >= SC_SCALE_COUNT) return 12;
    int n = 0;
    for (int i = 0; i < 12; ++i) n += (kScaleMasks[scale] >> i) & 1;
    return n;
}

float combSnap(float filter, int scale, int root) {
    if (scale <= SC_SCALE_OFF || scale >= SC_SCALE_COUNT) return filter;
    const uint16_t mask = kScaleMasks[scale];
    root = ((root % 12) + 12) % 12;
    // Negative feedback sounds an octave below the delay's frequency.
    const bool neg = filter < 0;
    const float octave = neg ? 0.5f : 1.0f;
    const float lo = kCombLowHz * octave, hi = kCombHighHz * octave;
    const float hz = combDelayHz(filter) * octave;
    const float midi = 69.0f + 12.0f * std::log2(hz / 440.0f);
    // The nearest in-range MIDI note of the scale (every scale has a note within 4 semitones).
    float best = std::round(midi), bestDist = 1e9f;
    for (int c = (int)std::floor(midi) - 6; c <= (int)std::ceil(midi) + 6; ++c) {
        if (!((mask >> ((((c - root) % 12) + 12) % 12)) & 1)) continue;
        const float cHz = 440.0f * std::exp2((float)(c - 69) / 12.0f);
        if (cHz < lo * 0.9999f || cHz > hi * 1.0001f) continue;
        const float d = std::fabs((float)c - midi);
        if (d < bestDist) {
            bestDist = d;
            best = (float)c;
        }
    }
    const float delayHz = 440.0f * std::exp2((best - 69.0f) / 12.0f) / octave;
    const float mag = std::log(delayHz / kCombLowHz) / std::log(kCombHighHz / kCombLowHz);
    return neg ? -mag : mag;
}

const char *choiceLabel(int id, int index) {
    static const char *modes[] = {"Loop", "Slice", "Grain"};
    // In the order of each param's enum (sampler_core.h): the static_asserts below keep the counts in step.
    static const char *orders[] = {"Forward", "Reverse", "Random", "Ping pong"};
    static const char *shapes[] = {"Sine", "Tri", "Saw", "Ramp", "Square", "Random", "Glide", "Pulse"};
    static const char *syncs[] = {"Free", "Loop"};
    static const char *sources[] = {"Input", "Resample"};
    static const char *offOn[] = {"Off", "On"};
    static const char *directions[] = {"Up", "Down", "Both"};
    static const char *filterTypes[] = {"DJ", "Comb", "Formant"};
    static const char *distTypes[] = {"Soft", "Hard", "Fold", "Tri Fold", "Rectify"};
    static const char *eqSlopes[] = {"12 dB", "24 dB"};
    static const char *scales[] = {"Off", "Chromatic", "Major", "Minor", "Dorian", "Mixolydian", "Major Pent",
                                   "Minor Pent"};
    static const char *meters[] = {"2/4", "3/4", "4/4", "5/4", "6/4", "7/4", "3/8", "5/8", "6/8", "7/8", "9/8", "12/8"};
    static const char *clicks[] = {"Off", "Rec", "On"};
    static const char *launches[] = {"Off", "Beat", "Bar"};
    static const char *shimmerIntervals[] = {"Octave", "Oct + 5th", "Up + Down", "Fifth"};
    static const char *recBars[] = {"Free", "Auto", "1", "2", "3", "4", "6", "8", "12", "16"};
    static const char *noteValues[kNoteCount] = {"1/64", "1/32T", "1/32", "1/16T", "1/16", "1/8T", "1/16D", "1/8",
                                                 "1/4T", "1/8D", "1/4", "1/2T", "1/4D", "1/2", "1/2D", "1/1"};
    static const char *tempoSyncs[] = {"Free", "Tempo"};
    static const char *compKeys[] = {"Self", "Clock", "T1", "T2", "T3", "T4"};
    static const char *notes[] = {"C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"};

    auto pick = [index](const char *const *arr, int count) -> const char * {
        return (index >= 0 && index < count) ? arr[index] : nullptr;
    };
    if (id == SC_P_MODE) return pick(modes, 3);
    if (id == SC_P_GRAIN_SYNC || id == SC_G_DELAY_SYNC) return pick(tempoSyncs, 2);
    if (isNoteParam(id))
        return index >= 0 && index < kNoteCount ? noteValues[noteIndex(id, (float)index)] : nullptr;
    static_assert(std::size(orders) == SC_ORDER_COUNT && std::size(shapes) == SC_SHAPE_COUNT &&
                  std::size(sources) == SC_REC_SOURCE_COUNT && std::size(directions) == SC_DOUBLER_COUNT &&
                  std::size(filterTypes) == SC_FILTER_TYPE_COUNT && std::size(distTypes) == SC_DIST_TYPE_COUNT &&
                  std::size(clicks) == SC_CLICK_COUNT &&
                  std::size(launches) == SC_LAUNCH_COUNT && std::size(shimmerIntervals) == SC_SHIMMER_INTERVAL_COUNT);
    if (id == SC_P_ORDER) return pick(orders, SC_ORDER_COUNT);
    if (id == SC_P_REC_SOURCE) return pick(sources, SC_REC_SOURCE_COUNT);
    if (id == SC_P_PITCH_DIRECTION) return pick(directions, SC_DOUBLER_COUNT);
    if (id == SC_P_FILTER_TYPE) return pick(filterTypes, SC_FILTER_TYPE_COUNT);
    if (id == SC_P_DIST_TYPE) return pick(distTypes, SC_DIST_TYPE_COUNT);
    if (id == SC_P_EQ_HP_SLOPE || id == SC_P_EQ_LP_SLOPE) return pick(eqSlopes, 2);
    if (id == SC_P_FILTER_KEY) return pick(scales, SC_SCALE_COUNT);
    if (id == SC_P_FILTER_ROOT) return pick(notes, 12);
    if (id == SC_P_COMP_KEY) return pick(compKeys, SC_COMP_KEY_TRACK1 + SC_NUM_TRACKS);
    if (id == SC_G_METER) return pick(meters, kMeterChoices);
    if (id == SC_G_CLICK) return pick(clicks, SC_CLICK_COUNT);
    if (id == SC_P_LAUNCH) return pick(launches, SC_LAUNCH_COUNT);
    if (id == SC_G_SHIMMER_INTERVAL) return pick(shimmerIntervals, SC_SHIMMER_INTERVAL_COUNT);
    if (id == SC_P_REC_BARS) return pick(recBars, kRecBarsChoices);
    if (id == SC_P_SCRUB || id == SC_P_KEEP_PITCH || id == SC_P_SNAP_CALIPER || id == SC_P_BOUNCE || id == SC_P_HEAD2 || id == SC_G_DELAY_REVERSE || id == SC_P_MUTE ||
        id == SC_P_SOLO || id == SC_G_REC_DUCK_ON || id == SC_G_REC_ECHO_CANCEL || id == SC_P_CRUSH_ON ||
        id == SC_P_RING_ON || id == SC_P_PITCH_ON || id == SC_P_PHASER_ON || id == SC_P_CHORUS_ON || id == SC_P_FILTER_ON ||
        id == SC_P_DIST_ON ||         id == SC_P_COMP_ON || id == SC_P_EQ_ON || id == SC_P_EQ_B1_SHAPE || id == SC_P_EQ_B3_SHAPE) // SHELF: Off is a bell
        return pick(offOn, 2);
    if (isModParam(id)) {
        static const char *types[] = {"LFO", "Envelope", "Sequence"};
        static_assert(std::size(types) == SC_MOD_TYPE_COUNT);
        static const char *triggers[] = {"Level", "Slice", "Clock", "Loop", "Input"};
        static_assert(std::size(triggers) == SC_ENV_TRIGGER_COUNT);
        static const char *responses[] = {"Threshold", "Loudness"};
        static_assert(std::size(responses) == SC_MOD_RESPONSE_COUNT);
        const int field = (id - SC_P_MOD1_SHAPE) % SC_MOD_FIELDS;
        if (field == SC_MOD_RESPONSE) return pick(responses, SC_MOD_RESPONSE_COUNT);
        if (field == SC_MOD_TYPE) return pick(types, SC_MOD_TYPE_COUNT);
        if (field == SC_MOD_TRIGGER || field == SC_MOD_SEQ_TRIGGER) return pick(triggers, SC_ENV_TRIGGER_COUNT);
        if (field == SC_MOD_SHAPE) return pick(shapes, SC_SHAPE_COUNT);
        if (field == SC_MOD_SYNC) return pick(syncs, 2);
        if (field == SC_MOD_ON) return pick(offOn, 2);
        if (field == SC_MOD_DEST) {
            const int p = modDestParam(index);
            return p >= 0 ? paramDef(p).name : nullptr;
        }
    }
    return nullptr;
}

int encodeFxOrder(const int32_t *order) {
    // Lehmer code: for each position, how many later inserts have a smaller id.
    bool seen[SC_NUM_INSERTS] = {};
    for (int i = 0; i < SC_NUM_INSERTS; ++i) {
        const int fx = order[i];
        if (fx < 0 || fx >= SC_NUM_INSERTS || seen[fx]) return -1;
        seen[fx] = true;
    }
    int code = 0;
    for (int i = 0; i < SC_NUM_INSERTS; ++i) {
        int smaller = 0;
        for (int j = i + 1; j < SC_NUM_INSERTS; ++j) smaller += order[j] < order[i];
        code = code * (SC_NUM_INSERTS - i) + smaller;
    }
    return code;
}

void decodeFxOrder(int code, int32_t *order) {
    code = code < 0 ? 0 : (code >= SC_FX_ORDER_COUNT ? SC_FX_ORDER_COUNT - 1 : code);
    int digits[SC_NUM_INSERTS];
    for (int i = SC_NUM_INSERTS - 1; i >= 0; --i) {
        const int base = SC_NUM_INSERTS - i;
        digits[i] = code % base;
        code /= base;
    }
    bool used[SC_NUM_INSERTS] = {};
    for (int i = 0; i < SC_NUM_INSERTS; ++i) {
        int k = digits[i];
        for (int fx = 0; fx < SC_NUM_INSERTS; ++fx) {
            if (used[fx]) continue;
            if (k-- == 0) {
                order[i] = fx;
                used[fx] = true;
                break;
            }
        }
    }
}

float modRateHz(float rate) { return 0.05f * std::pow(400.0f, clampf(rate, 0, 1)); }

float modRateCycles(float rate) {
    int i = (int)std::lround(clampf(rate, 0, 1) * (kSyncCount - 1));
    return kSyncCycles[i];
}

void describeModRate(float rate, bool synced, char *out, int maxLen) {
    if (!out || maxLen <= 0) return;
    if (synced) {
        const float c = modRateCycles(rate);
        if (c >= 1.0f)
            std::snprintf(out, (size_t)maxLen, "%d/loop", (int)c);
        else
            std::snprintf(out, (size_t)maxLen, "1/%d loops", (int)std::lround(1.0f / c));
    } else {
        const float hz = modRateHz(rate);
        if (hz < 1.0f)
            std::snprintf(out, (size_t)maxLen, "%.2fHz", hz);
        else
            std::snprintf(out, (size_t)maxLen, "%.1fHz", hz);
    }
}

} // namespace sc
