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
    float curve; ///< plain = min + (max-min) * norm^curve
};

const ParamDef &paramDef(int id);
bool isValidParam(int id);

int modDestCount();
/// destIndex 1...modDestCount() → param id, otherwise -1.
int modDestParam(int destIndex);

float clampParam(int id, float value);
float toNorm(int id, float value);
float fromNorm(int id, float norm);
const char *choiceLabel(int id, int index);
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
inline bool isModParam(int id) { return id >= SC_P_MOD1_SHAPE && id <= SC_P_MOD4_DEST; }

} // namespace sc
