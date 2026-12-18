#pragma once

#include "sampler_core.h"

namespace sc {

struct ParamDef {
    const char *name;
    const char *shortName;
    float minValue;
    float maxValue;
    float defaultValue;
    SCUnit unit;
    bool global;
    bool modulatable;
    bool discrete;
    float curve; ///< plain = min + (max-min) * norm^curve; kLogCurve: plain = min * (max/min)^norm
};

/// A ParamDef curve meaning a logarithmic scale (min > 0): equal knob turns are equal ratios (octaves of a frequency).
constexpr float kLogCurve = 0.0f;
/// The EQ's high pass at its minimum, and its low pass at its maximum, are off.
constexpr float kEqHpOff = 20.0f;
constexpr float kEqLpOff = 20000.0f;

const ParamDef &paramDef(int id);
bool isValidParam(int id);

int modDestCount();
/// destIndex 1...modDestCount() → param id, otherwise -1.
int modDestParam(int destIndex);

float clampParam(int id, float value);
float toNorm(int id, float value);
float fromNorm(int id, float norm);
const char *choiceLabel(int id, int index);
// SC_P_REC_BARS: its choices, and the fixed length (bars) of each (0: Free, Auto).
constexpr int kMeterChoices = 12;
constexpr int kMeterBeats[kMeterChoices] = {2, 3, 4, 5, 6, 7, 3, 5, 6, 7, 9, 12};
constexpr int kMeterUnits[kMeterChoices] = {4, 4, 4, 4, 4, 4, 8, 8, 8, 8, 8, 8};
inline int meterIndex(float value) { int v = (int)value; return v < 0 ? 0 : v >= kMeterChoices ? kMeterChoices - 1 : v; }
inline int meterBeats(float value) { return kMeterBeats[meterIndex(value)]; }
inline bool meterEighths(float value) { return kMeterUnits[meterIndex(value)] == 8; }
constexpr int kRecBarsChoices = 10;
constexpr int kRecBarsCounts[kRecBarsChoices] = {0, 0, 1, 2, 3, 4, 6, 8, 12, 16};
inline int recBarsCount(int value) { return value >= 0 && value < kRecBarsChoices ? kRecBarsCounts[value] : 0; }
// Note values (SC_UNIT_NOTE), shortest first: lengths in quarter notes, and labels. SC_G_DELAY_NOTE's value is the
// index; SC_P_GRAIN_NOTE runs the other way (turning it up packs the grains closer).
constexpr int kNoteCount = SC_NOTE_COUNT;
constexpr float kNoteQuarters[kNoteCount] = {1.0f / 16, 1.0f / 12, 1.0f / 8, 1.0f / 6, 1.0f / 4, 1.0f / 3, 3.0f / 8,
                                             1.0f / 2, 2.0f / 3, 3.0f / 4, 1, 4.0f / 3, 3.0f / 2, 2, 3, 4};
inline bool isModNoteParam(int id) {
    return id >= SC_P_MOD1_SHAPE && id < SC_P_MOD1_SHAPE + SC_NUM_MODS * SC_MOD_FIELDS &&
           (id - SC_P_MOD1_SHAPE) % SC_MOD_FIELDS == SC_MOD_NOTE;
}
inline bool isNoteParam(int id) {
    return id == SC_P_GRAIN_NOTE || id == SC_G_DELAY_NOTE || id == SC_P_COMP_NOTE || isModNoteParam(id);
}
inline int noteIndex(int id, float value) {
    int v = (int)(value + 0.5f);
    v = v < 0 ? 0 : v >= kNoteCount ? kNoteCount - 1 : v;
    return id == SC_P_GRAIN_NOTE ? kNoteCount - 1 - v : v;
}
/// A note value param's value -> quarter notes (0 for any other param).
inline float noteQuarters(int id, float value) {
    return isNoteParam(id) ? kNoteQuarters[noteIndex(id, value)] : 0.0f;
}
// Comb filter type: the comb's delay as a frequency (sample rate / delay), from |SC_P_FILTER|.
constexpr float kCombLowHz = 30.0f, kCombHighHz = 4000.0f;
float combDelayHz(float filter);
// The FILTER value nearest `filter` (same sign) whose sounding comb pitch is a note of `scale` (SCCombScale)
// on `root` (0 = C).
float combSnap(float filter, int scale, int root);
int combScaleNotes(int scale);

/// SC_P_FX_ORDER value ⇄ insert chain (see sc_fx_order_encode/decode).
int encodeFxOrder(const int32_t *order);
void decodeFxOrder(int code, int32_t *order);

float modRateHz(float rate);
float modRateCycles(float rate); ///< cycles per loop when synced
void describeModRate(float rate, bool synced, char *out, int maxLen);

inline int modParam(int slot, int field) { return SC_P_MOD1_SHAPE + slot * SC_MOD_FIELDS + field; }
/// True for any LFO slot's params (SC_P_MODn_*).
inline bool isModParam(int id) { return id >= SC_P_MOD1_SHAPE && id <= SC_P_MOD4_ENV_DEPTH; }

} // namespace sc
