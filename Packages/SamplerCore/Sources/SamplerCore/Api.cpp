// C API surface (see include/sampler_core.h).

#include "Engine.hpp"
#include "Params.hpp"
#include "sampler_core.h"

#include <algorithm>
#include <cmath>
#include <cstring>

struct SCEngine {
    sc::Engine engine;
    SCEngine(double sr, double maxSeconds) : engine(sr, maxSeconds) {}
};

namespace {
bool validTrack(int32_t t) { return t >= 0 && t < SC_NUM_TRACKS; }
} // namespace

extern "C" {

SCEngine *sc_create(double sampleRate, double maxSecondsPerTrack) {
    if (sampleRate <= 0) sampleRate = 48000;
    if (maxSecondsPerTrack <= 0) maxSecondsPerTrack = 30;
    return new SCEngine(sampleRate, maxSecondsPerTrack);
}

void sc_destroy(SCEngine *e) { delete e; }

void sc_set_sample_rate(SCEngine *e, double sampleRate) {
    if (e && sampleRate > 0) e->engine.setSampleRate(sampleRate);
}

double sc_sample_rate(const SCEngine *e) { return e ? e->engine.sampleRate() : 0; }

void sc_process_input(SCEngine *e, const float *left, const float *right, int32_t frames) {
    if (e) e->engine.pushInput(left, right, frames);
}

void sc_render(SCEngine *e, float *left, float *right, int32_t frames) {
    if (e) e->engine.render(left, right, frames);
}

int32_t sc_send_command(SCEngine *e, int32_t track, SCCommand command) {
    return e && validTrack(track) && e->engine.sendCommand(track, command) ? 1 : 0;
}

float sc_set_param(SCEngine *e, int32_t track, SCParamID param, float value) {
    return e ? e->engine.setParam(track, (int)param, value) : 0;
}

float sc_get_param(const SCEngine *e, int32_t track, SCParamID param) {
    return e ? e->engine.getParam(track, (int)param) : 0;
}

void sc_scrub(SCEngine *e, int32_t track, int32_t active, float position, float velocity) {
    if (!e || !validTrack(track)) return;
    sc::Track &t = e->engine.track(track);
    if (std::isfinite(position)) t.scrubTarget.store(std::clamp(position, 0.0f, 1.0f), std::memory_order_relaxed);
    t.scrubVelocity.store(std::isfinite(velocity) ? std::clamp(velocity, -100.0f, 100.0f) : 0.0f,
                          std::memory_order_relaxed);
    t.scrubActive.store(active != 0, std::memory_order_relaxed);
    t.scrubSeq.fetch_add(1, std::memory_order_release);
}

int32_t sc_sample_frames(const SCEngine *e, int32_t track) {
    if (!e || !validTrack(track)) return 0;
    return (int32_t)e->engine.track(track).lengthOut.load(std::memory_order_acquire);
}

int32_t sc_sample_capacity(const SCEngine *e) { return e ? (int32_t)e->engine.track(0).capacity() : 0; }

int32_t sc_copy_sample(const SCEngine *e, int32_t track, float *left, float *right, int32_t maxFrames) {
    if (!e || !left || maxFrames <= 0 || !validTrack(track)) return 0;
    const sc::Track &t = e->engine.track(track);
    const size_t len = t.lengthOut.load(std::memory_order_acquire);
    const float *L = t.dataL();
    const float *R = t.dataR();
    const size_t n = std::min(len, (size_t)maxFrames);
    // Like sc_waveform, this may read while an overdub writes: the copy then holds a mix of the passes.
    std::memcpy(left, L, sizeof(float) * n);
    if (right) std::memcpy(right, R, sizeof(float) * n);
    return (int32_t)n;
}

int32_t sc_paste_sample(SCEngine *e, int32_t track, const float *left, const float *right, int32_t frames) {
    if (!e || frames < 0) return 0;
    return e->engine.pasteSample(track, left, right, (size_t)frames, nullptr) ? 1 : 0;
}

int32_t sc_paste_take(SCEngine *e, int32_t track, const float *left, const float *right, int32_t frames,
                      const SCTake *take) {
    if (!e || frames < 0) return 0;
    return e->engine.pasteSample(track, left, right, (size_t)frames, take) ? 1 : 0;
}

int32_t sc_paste_pending(const SCEngine *e) { return e && e->engine.pastePending() ? 1 : 0; }

int32_t sc_keep_pitch_lookahead(const SCEngine *e) { return e ? e->engine.track(0).keepPitchLookahead() : 0; }

SCParamInfo sc_param_info(SCParamID param) {
    SCParamInfo info{};
    if (!sc::isValidParam((int)param)) return info;
    const sc::ParamDef &d = sc::paramDef((int)param);
    info.name = d.name;
    info.shortName = d.shortName;
    info.minValue = d.minValue;
    info.maxValue = d.maxValue;
    info.defaultValue = d.defaultValue;
    info.unit = d.unit;
    info.isGlobal = d.global ? 1 : 0;
    info.isModulatable = d.modulatable ? 1 : 0;
    info.isDiscrete = d.discrete ? 1 : 0;
    return info;
}

float sc_param_to_norm(SCParamID param, float value) {
    return sc::isValidParam((int)param) ? sc::toNorm((int)param, value) : 0;
}

float sc_norm_to_param(SCParamID param, float norm) {
    return sc::isValidParam((int)param) ? sc::fromNorm((int)param, norm) : 0;
}

const char *sc_param_choice_label(SCParamID param, int32_t index) {
    return sc::isValidParam((int)param) ? sc::choiceLabel((int)param, index) : nullptr;
}

SCParamID sc_mod_param(int32_t slot, SCModField field) {
    slot = std::clamp(slot, 0, SC_NUM_MODS - 1);
    return (SCParamID)sc::modParam(slot, (int)field);
}

int32_t sc_mod_dest_count(void) { return sc::modDestCount(); }

SCParamID sc_mod_dest_param(int32_t destIndex) {
    const int p = sc::modDestParam(destIndex);
    return (SCParamID)(p < 0 ? SC_P_MODE : p);
}

void sc_describe_mod_rate(float rate, int32_t synced, char *out, int32_t maxLen) {
    sc::describeModRate(rate, synced != 0, out, maxLen);
}

float sc_comb_hz(float filter) {
    const float hz = sc::combDelayHz(filter);
    return filter < 0 ? hz * 0.5f : hz;
}

float sc_comb_snap(float filter, int32_t scale, int32_t root) { return sc::combSnap(filter, scale, root); }

int32_t sc_comb_scale_notes(int32_t scale) { return sc::combScaleNotes(scale); }

int32_t sc_fx_order_encode(const int32_t *order) { return order ? sc::encodeFxOrder(order) : -1; }

void sc_fx_order_decode(int32_t value, int32_t *order) {
    if (order) sc::decodeFxOrder(value, order);
}

SCTrackState sc_track_state(const SCEngine *e, int32_t track) {
    SCTrackState s{};
    if (!e || !validTrack(track)) return s;
    const sc::Track &t = e->engine.track(track);
    const auto r = std::memory_order_relaxed;
    s.status = (SCTrackStatus)t.statusOut.load(r);
    s.mode = (SCPlayMode)t.modeOut.load(r);
    s.playhead = t.playheadOut.load(r);
    s.chopPlayhead = t.chopPlayheadOut.load(r);
    s.grainCenter = t.grainCenterOut.load(r);
    s.loopStart = t.loopStartOut.load(r);
    s.loopLength = t.loopLengthOut.load(r);
    s.lengthSeconds = (float)((double)t.lengthOut.load(r) / (double)t.sampleRate());
    s.peak = t.peakOut.load(r);
    s.currentSlice = t.sliceOut.load(r);
    s.numSlices = t.numSlicesOut.load(r);
    s.head2Playhead = t.head2PlayheadOut.load(r);
    s.countIn = e->engine.countIn(track);
    s.finishing = t.finishingOut.load(r) ? 1 : 0;
    s.cued = e->engine.cued(track) ? 1 : 0;
    s.paused = t.pausedOut.load(r) ? 1 : 0;
    for (int m = 0; m < SC_NUM_MODS; ++m) s.modValues[m] = t.modOut[m].load(r);
    s.take = t.take();
    s.compReduction = t.compReductionOut.load(r);
    return s;
}

float sc_effective_param(const SCEngine *e, int32_t track, SCParamID param) {
    if (!e || !sc::isValidParam((int)param)) return 0;
    if ((int)param >= SC_TRACK_PARAM_COUNT) return e->engine.getParam(track, (int)param);
    if (!validTrack(track)) return 0;
    return e->engine.track(track).effectiveOut[param].load(std::memory_order_relaxed);
}

void sc_effective_params(const SCEngine *e, int32_t track, float *out, int32_t count) {
    if (!e || !out || !validTrack(track)) return;
    const int n = std::min<int>(count, SC_TRACK_PARAM_COUNT);
    const sc::Track &t = e->engine.track(track);
    for (int p = 0; p < n; ++p) out[p] = t.effectiveOut[p].load(std::memory_order_relaxed);
}

int32_t sc_waveform(const SCEngine *e, int32_t track, float *out, int32_t bins) {
    if (!e || !out || bins <= 0 || !validTrack(track)) return 0;
    const sc::Track &t = e->engine.track(track);
    const size_t len = t.lengthOut.load(std::memory_order_acquire);
    if (len == 0) return 0;
    const float *L = t.dataL();
    const float *R = t.dataR();
    // Note: reads the loop buffer while the audio thread may write it (overdub/record).
    // Torn values only affect this visual overview.
    for (int b = 0; b < bins; ++b) {
        const size_t s0 = (size_t)((double)b / bins * (double)len);
        size_t s1 = (size_t)((double)(b + 1) / bins * (double)len);
        if (s1 <= s0) s1 = s0 + 1;
        if (s1 > len) s1 = len;
        const size_t stride = std::max<size_t>(1, (s1 - s0) / 64);
        float peak = 0;
        for (size_t i = s0; i < s1; i += stride) peak = std::max(peak, std::max(std::fabs(L[i]), std::fabs(R[i])));
        out[b] = peak;
    }
    return bins;
}

int32_t sc_grain_positions(const SCEngine *e, int32_t track, float *out, int32_t maxCount) {
    if (!e || !out || !validTrack(track)) return 0;
    const sc::Track &t = e->engine.track(track);
    const int n = std::min<int>(maxCount, t.grainCountOut.load(std::memory_order_relaxed));
    for (int i = 0; i < n; ++i) out[i] = t.grainPosOut[i].load(std::memory_order_relaxed);
    return n;
}

int32_t sc_grain_spawns(const SCEngine *e, int32_t track, uint32_t *seen, SCGrainSpawn *out, int32_t maxCount) {
    if (!e || !seen || !validTrack(track)) return 0;
    const sc::Track &t = e->engine.track(track);
    const uint32_t total = t.grainSpawns.load(std::memory_order_acquire);
    const uint32_t fresh = total - *seen; // wraps
    *seen = total;
    if (!out || maxCount <= 0) return 0;
    const uint32_t cap = (uint32_t)std::min<int32_t>(maxCount, SC_GRAIN_HISTORY);
    const int32_t n = (int32_t)std::min(fresh, cap);
    // An entry may be overwritten while we read it; that only nudges this visual.
    for (int32_t i = 0; i < n; ++i) {
        const uint32_t idx = (total - (uint32_t)n + (uint32_t)i) % SC_GRAIN_HISTORY;
        out[i].position = t.spawnPosOut[idx].load(std::memory_order_relaxed);
        out[i].seconds = t.spawnSecondsOut[idx].load(std::memory_order_relaxed);
    }
    return n;
}

float sc_master_peak(const SCEngine *e) { return e ? e->engine.masterPeak() : 0; }

SCCpuLoad sc_cpu_load(SCEngine *e) { return e ? e->engine.cpuLoad() : SCCpuLoad{0, 0, 0}; }

void sc_note_render_time(SCEngine *e, double sampleTime, int32_t frames) {
    if (e && frames > 0 && std::isfinite(sampleTime)) e->engine.noteRenderTime(sampleTime, frames);
}

int32_t sc_click_cancel_stats(const SCEngine *e, float *out, int32_t maxCount) {
    if (!e || !out || maxCount <= 0) return 0;
    return e->engine.clickCanceller().stats(out, maxCount);
}

SCClockState sc_clock_state(const SCEngine *e) {
    SCClockState s{};
    if (!e) return s;
    const auto &c = e->engine.clock();
    const auto r = std::memory_order_relaxed;
    s.running = c.runningOut.load(r) ? 1 : 0;
    s.clicking = c.clickingOut.load(r) ? 1 : 0;
    s.bar = c.barOut.load(r);
    s.beat = c.beatOut.load(r);
    s.beatsPerBar = c.beatsPerBarOut.load(r);
    s.beatPhase = c.phaseOut.load(r);
    return s;
}

int32_t sc_rec_bars_count(int32_t value) { return sc::recBarsCount(value); }
int32_t sc_meter_beats(int32_t value) { return sc::meterBeats((float)value); }
float sc_note_quarters(SCParamID param, int32_t value) { return sc::noteQuarters((int)param, (float)value); }

int32_t sc_meter_unit(int32_t value) { return sc::meterEighths((float)value) ? 8 : 4; }

void sc_set_io_latency(SCEngine *e, int32_t frames) {
    if (e) e->engine.setIoLatency(frames);
}

void sc_set_mute_on_mic_overdub(SCEngine *e, int32_t enabled) {
    if (e) e->engine.setMuteOnMicOverdub(enabled != 0);
}

int32_t sc_output_muted(const SCEngine *e) { return e && e->engine.outputMuted() ? 1 : 0; }

float sc_echo_reduction_db(const SCEngine *e) { return e ? e->engine.echoReductionDb() : 0; }

int32_t sc_echo_path_profile(const SCEngine *e, float *energies, int32_t maxCount) {
    if (!e || !energies || maxCount <= 0) return 0;
    return e->engine.echoCanceller().pathProfile(energies, maxCount);
}

int32_t sc_echo_resets(const SCEngine *e) { return e ? e->engine.echoCanceller().resets() : 0; }

int32_t sc_echo_filter_updates(const SCEngine *e) { return e ? e->engine.echoCanceller().foregroundUpdates() : 0; }

int32_t sc_echo_stats(const SCEngine *e, float *out, int32_t maxCount) {
    return e && out && maxCount > 0 ? e->engine.echoCanceller().stats(out, maxCount) : 0;
}

void sc_eq_response(const SCEngine *e, int32_t track, const float *hz, float *db, int32_t count) {
    if (!db || count <= 0) return;
    if (!e || !hz || !validTrack(track)) {
        for (int32_t i = 0; i < count; ++i) db[i] = 0;
        return;
    }
    const sc::Track &t = e->engine.track(track);
    if (t.params[SC_P_EQ_ON].load(std::memory_order_relaxed) < 0.5f) {
        for (int32_t i = 0; i < count; ++i) db[i] = 0;
        return;
    }
    float p[SC_TRACK_PARAM_COUNT];
    for (int i = 0; i < SC_TRACK_PARAM_COUNT; ++i) p[i] = t.effectiveOut[i].load(std::memory_order_relaxed);
    sc::Eq::response(sc::Track::eqSettings(p), (float)e->engine.sampleRate(), hz, db, count);
}

void sc_eq_curve(const float *params, double sampleRate, int32_t stage, const float *hz, float *db, int32_t count) {
    if (!db || count <= 0) return;
    if (!params || !hz || sampleRate <= 0 || stage < -1 || stage >= SC_EQ_STAGE_COUNT) {
        for (int32_t i = 0; i < count; ++i) db[i] = 0;
        return;
    }
    sc::Eq::response(sc::Track::eqSettings(params), (float)sampleRate, hz, db, count, stage);
}

int32_t sc_eq_scope(const SCEngine *e, int32_t track, float *pre, float *post, int32_t count) {
    if (!e || !pre || !post || count <= 0 || !validTrack(track)) return 0;
    const sc::Track &t = e->engine.track(track);
    const int32_t n = std::min<int32_t>(count, SC_SCOPE_SAMPLES);
    const uint32_t w = t.eqScopeWrite.load(std::memory_order_acquire);
    for (int32_t i = 0; i < n; ++i) {
        const uint32_t idx = (w - (uint32_t)n + (uint32_t)i) % SC_SCOPE_SAMPLES;
        pre[i] = t.eqPre[idx].load(std::memory_order_relaxed);
        post[i] = t.eqPost[idx].load(std::memory_order_relaxed);
    }
    return n;
}

int32_t sc_reverb_scope(const SCEngine *e, float *out, int32_t count) {
    if (!e || !out || count <= 0) return 0;
    return e->engine.reverbScope(out, count);
}

int32_t sc_scope(const SCEngine *e, int32_t track, float *out, int32_t count) {
    if (!e || !out || count <= 0 || !validTrack(track)) return 0;
    const sc::Track &t = e->engine.track(track);
    const int32_t n = std::min<int32_t>(count, SC_SCOPE_SAMPLES);
    // Samples may be overwritten while we read; that only nudges this visual.
    const uint32_t w = t.scopeWrite.load(std::memory_order_acquire);
    for (int32_t i = 0; i < n; ++i) {
        const uint32_t idx = w - (uint32_t)n + (uint32_t)i; // wraps; unwritten samples read as 0
        out[i] = t.scope[idx % SC_SCOPE_SAMPLES].load(std::memory_order_relaxed);
    }
    return n;
}

} // extern "C"
