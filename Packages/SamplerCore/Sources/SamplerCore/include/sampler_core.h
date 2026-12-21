#ifndef SAMPLER_CORE_H
#define SAMPLER_CORE_H

/*
 * Public C API of the Spool DSP core.
 *
 * Threading:
 *  - sc_render / sc_process_input: audio thread only (real-time safe).
 *  - sc_send_command: single producer (call from the main thread only).
 *  - sc_set_param / sc_get_param / telemetry getters: any non-audio thread.
 *  - sc_create / sc_destroy / sc_set_sample_rate: only while audio is stopped.
 */

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define SC_NUM_TRACKS 4
#define SC_NUM_MODS 4
#define SC_MAX_GRAINS 32
#define SC_GRAIN_HISTORY 64 /* grain spawns kept per track, see sc_grain_spawns */
#define SC_MOD_FIELDS 24
#define SC_SEQ_STEPS 8 /* a sequence slot's steps (SC_MOD_STEP1…) */
#define SC_SCOPE_SAMPLES 2048 /* live output history per track, see sc_scope */
#define SC_NUM_INSERTS 8        /* effects in each track's reorderable insert chain */
#define SC_FX_ORDER_COUNT 40320 /* SC_NUM_INSERTS! orders, see SC_P_FX_ORDER */

typedef struct SCEngine SCEngine;

typedef enum {
    SC_TRACK_EMPTY = 0,
    SC_TRACK_RECORDING,
    SC_TRACK_PLAYING,
    SC_TRACK_OVERDUBBING,
    SC_TRACK_STOPPED
} SCTrackStatus;

typedef enum {
    SC_MODE_LOOP = 0,   /* plays straight from the tape head */
    SC_MODE_CHOP,
    SC_MODE_GRAIN
} SCPlayMode;

/* The insert effects, as named in an SC_P_FX_ORDER chain. */
typedef enum {
    SC_FX_CRUSH = 0,
    SC_FX_RING,
    SC_FX_PITCH,
    SC_FX_PHASER,
    SC_FX_CHORUS,
    SC_FX_FILTER,
    SC_FX_COMP,
    SC_FX_DIST         /* distortion (added last, so saved chain numbers keep their meaning) */
} SCInsert;

typedef enum {
    SC_CMD_RECORD = 0,  /* empty→record, record→loop, loop→overdub, overdub→loop */
    SC_CMD_PLAY,        /* toggle play/pause (ends a recording) */
    SC_CMD_CLEAR,
    SC_CMD_RETRIGGER,   /* jump tape head to loop start */
    SC_CMD_STOP,        /* stop (ends a recording); the head returns to loop start once braked */
    SC_CMD_RESET_LFOS   /* restart the track's LFOs from the start of their cycle, as when the engine was created
                           (free-running ones otherwise keep their phase forever) */
} SCCommand;

typedef enum {
    /* ---- per-track parameters ---- */
    SC_P_MODE = 0,
    /* tape */
    SC_P_SPEED,
    SC_P_START,         /* loop window start, 0..1 of the recording (left caliper) */
    SC_P_END,           /* loop window end, 0..1 of the recording (right caliper) */
    SC_P_DUB_FEEDBACK,
    SC_P_BRAKE,
    SC_P_SCRUB,         /* 0/1: enables sc_scrub (UI: waveform SCRUB button, locks the calipers) */
    SC_P_KEEP_PITCH,    /* 0/1: SPEED changes the tape's timing only, not its pitch (Loop: time-stretched, Grain: grains
                           keep PITCH, Chop: slices at their own pitch, cut short by the next one or stopping at their
                           own end). BRAKE, scrubbing and wow/flutter still bend the pitch like tape. Overdubs are
                           pitched to the tape as they are written, so they play back in the key they were played in.
                           Loop mode runs the tape read sc_keep_pitch_lookahead() frames ahead to cover the stretch. */
    /* loop (Loop mode only) */
    SC_P_WOW,           /* slow tape pitch drift, 0..1 */
    SC_P_FLUTTER,       /* fast, slightly random pitch jitter, 0..1 */
    SC_P_HISS,          /* worn tape: hiss, duller highs and random dropouts, 0..1 */
    SC_P_HEAD2,         /* 0/1: second read head on */
    SC_P_HEAD2_OFFSET,  /* second read head, trailing the main head by this fraction of the loop window */
    SC_P_HEAD2_LEVEL,   /* second read head level */
    SC_P_BOUNCE,        /* 0/1: the head turns around at the window edges instead of wrapping */
    /* chop */
    SC_P_SLICES,
    SC_P_ORDER,         /* SCSliceOrder */
    SC_P_GATE,
    SC_P_CHANCE,
    SC_P_ATTACK,        /* slice fade-in 0..1 (0 = click-free minimum, 1 = over 1.5 slices) */
    /* grain */
    SC_P_GRAIN_POS,
    SC_P_GRAIN_SIZE,
    SC_P_GRAIN_DENSITY, /* grains a second, while SC_P_GRAIN_SYNC is Free */
    SC_P_GRAIN_SYNC,    /* 0 Free (DENSITY sets grains a second), 1 Tempo (a grain every SC_P_GRAIN_NOTE, on the clock's
                           grid while it runs). An LFO on DENSITY moves the note value then. */
    SC_P_GRAIN_NOTE,    /* Tempo: a note value, 0 = 1/1 (sparsest) … SC_NOTE_COUNT-1 = 1/64 (sc_note_quarters) */
    SC_P_GRAIN_SPRAY,
    SC_P_GRAIN_PITCH,
    SC_P_GRAIN_SPREAD,
    SC_P_GRAIN_SHAPE,       /* -1 (fast attack, long decay) … 0 (Hann) … +1 (slow swell, sharp end): where each grain peaks */
    SC_P_GRAIN_REVERSE,     /* 0..1: the chance each grain plays backwards (over the same stretch of tape) */
    SC_P_GRAIN_PITCH_SPRAY, /* 0..12 semitones: each grain is detuned by a random amount up to this, either way */
    /* insert fx (before the filter) */
    /* Each insert's ON switch (0/1) bypasses it without touching its MIX. */
    SC_P_CRUSH_ON,
    SC_P_CRUSH_BITS,    /* bit depth 1..16 (16 = off), fractional values allowed */
    SC_P_CRUSH_RATE,    /* sample-and-hold rate in Hz (max = off) */
    SC_P_CRUSH_MIX,     /* wet/dry crossfade (0 = dry; 1 = fully crushed) */
    SC_P_RING_ON,
    SC_P_RING_FREQ,     /* ring modulator carrier, Hz */
    SC_P_RING_MIX,      /* ring modulator wet amount (0 = dry) */
    SC_P_PITCH_ON,
    SC_P_PITCH_SHIFT,   /* pitch shifter main voice, whole semitones -24..24 */
    SC_P_PITCH_INTERVAL,/* doubler interval from the main voice, whole semitones 0..12 (0 = detuned unison) */
    SC_P_PITCH_DIRECTION,/* SCDoublerDirection: the doubler voice above, below or both */
    SC_P_PITCH_DOUBLE,  /* doubler voice level, 0..1 (0 = no doubler) */
    SC_P_PITCH_MIX,     /* wet/dry crossfade (0 = dry) */
    SC_P_PHASER_ON,
    SC_P_PHASER_RATE,   /* phaser sweep rate, Hz */
    SC_P_PHASER_DEPTH,  /* sweep width, 0..1 (up to 6 octaves) */
    SC_P_PHASER_FEEDBACK,
    SC_P_PHASER_MIX,    /* effect amount (0 = dry, 1 = dry + wet summed: deepest notches) */
    SC_P_CHORUS_ON,
    SC_P_CHORUS_RATE,   /* chorus LFO rate, Hz */
    SC_P_CHORUS_DEPTH,  /* delay sweep width, 0..1 */
    SC_P_CHORUS_MIX,    /* wet/dry crossfade (0 = dry, 0.5 = classic chorus, 1 = vibrato) */
    /* distortion: a waveshaper (SCDistType) with first-order antiderivative antialiasing and a DC blocker after it */
    SC_P_DIST_ON,
    SC_P_DIST_TYPE,     /* SCDistType */
    SC_P_DIST_DRIVE,    /* 0..1: gain into the shaper, 1 + 24·DRIVE² (0..28 dB); on the fold types, how many folds */
    SC_P_DIST_BIAS,     /* -1..1: offset into the shaper (after the gain): even harmonics; moves the fold points */
    SC_P_DIST_MIX,      /* wet/dry crossfade (0 = dry) */
    /* tone / output */
    SC_P_FILTER_ON,
    SC_P_FILTER,
    SC_P_RESONANCE,
    SC_P_FILTER_MIX,    /* wet/dry crossfade (0 = dry; 1 = fully filtered) */
    SC_P_FILTER_TYPE,   /* SCFilterType: DJ (FILTER: LP below centre, HP above) or comb (FILTER's distance from centre is
                           the comb's pitch, its sign the feedback polarity: - hollow, + bright; RESONANCE is the
                           feedback). Changes duck the track briefly. */
    SC_P_FILTER_KEY,    /* comb type: snap the comb's pitch (after modulation) to the nearest note of a scale.
                           0 = off, 1 = chromatic, then the scales of SCCombScale */
    SC_P_FILTER_ROOT,   /* comb type: the key's root note, 0 = C … 11 = B (unused when off or chromatic) */
    SC_P_FILTER_SIZE,   /* formant type: -1..1, the voice's size: every formant moved together, up to 0.75 octave down
                           (larger, +) or up (smaller, -) */
    /* compressor: a stereo-linked peak compressor with a 6 dB soft knee. Its gain reduction is SCTrackState.compReduction. */
    SC_P_COMP_ON,
    SC_P_COMP_KEY,      /* what it listens to (SCCompKey): its own input, the clock, or another track's output */
    SC_P_COMP_NOTE,     /* SC_COMP_KEY_CLOCK: a note value (SC_UNIT_NOTE, 0 = 1/64 … SC_NOTE_COUNT-1 = 1/1) */
    SC_P_COMP_THRESH,   /* dB; with the clock key, how deep each duck goes (the key hits 0 dBFS) */
    SC_P_COMP_RATIO,    /* 1..20 (SC_UNIT_RATIO) */
    SC_P_COMP_ATTACK,   /* ms */
    SC_P_COMP_RELEASE,  /* ms */
    SC_P_COMP_MAKEUP,   /* dB of gain after compressing (the wet signal only) */
    SC_P_COMP_MIX,      /* wet/dry crossfade (0 = dry; 1 = fully compressed; between: parallel compression) */
    SC_P_FX_ORDER,      /* order of the insert chain, 0..SC_FX_ORDER_COUNT-1: see sc_fx_order_decode.
                           0 = crush → ring → pitch → phaser → chorus → filter → comp → distortion (the
                           SCInsert order); the default puts distortion before the filter. Changes duck the track
                           briefly. */
    /* EQ: after the insert chain, before level/pan (not part of the reorderable insert chain). A high pass, three bands and
       a low pass; sc_eq_response gives its curve, sc_eq_scope the signal either side of it. */
    SC_P_EQ_ON,         /* 0/1: bypasses the EQ (crossfaded) without touching its settings */
    SC_P_EQ_HP_FREQ,    /* high pass, Hz; its minimum is off */
    SC_P_EQ_HP_Q,       /* its resonance: the gain at the cutoff is Q (0.707 = -3 dB, flat; higher peaks there) */
    SC_P_EQ_HP_SLOPE,   /* 0 = 12 dB/oct, 1 = 24 dB/oct (crossfaded); the gain at the cutoff is still Q */
    SC_P_EQ_B1_FREQ,    /* band 1: centre (bell) or corner (low shelf), Hz */
    SC_P_EQ_B1_GAIN,    /* dB */
    SC_P_EQ_B1_Q,       /* width: higher = narrower (a shelf's Q sets the steepness of its slope) */
    SC_P_EQ_B1_SHAPE,   /* 0 bell, 1 low shelf */
    SC_P_EQ_B2_FREQ,    /* band 2: always a bell */
    SC_P_EQ_B2_GAIN,
    SC_P_EQ_B2_Q,
    SC_P_EQ_B3_FREQ,    /* band 3 */
    SC_P_EQ_B3_GAIN,
    SC_P_EQ_B3_Q,
    SC_P_EQ_B3_SHAPE,   /* 0 bell, 1 high shelf */
    SC_P_EQ_LP_FREQ,    /* low pass, Hz; its maximum is off */
    SC_P_EQ_LP_Q,       /* its resonance, as SC_P_EQ_HP_Q */
    SC_P_EQ_LP_SLOPE,   /* as SC_P_EQ_HP_SLOPE */
    SC_P_LEVEL,
    SC_P_PAN,
    SC_P_MUTE,          /* 0/1: silence the track's output (dry and sends) */
    SC_P_SOLO,          /* 0/1: while any track is soloed, only soloed tracks are heard */
    SC_P_SEND_DELAY,
    SC_P_SEND_REVERB,
    SC_P_REC_SOURCE,    /* SCRecSource */
    SC_P_REC_BARS,      /* loop length of a new recording: 0 Free (as long as it is recorded), 1 Auto (whole bars:
                           stopping rounds it to the nearest, at least 1), 2.. that many bars (sc_rec_bars_count: it
                           stops by itself then; stopping earlier rounds as Auto). Any but Free starts it on a downbeat
                           (after the count-in, else the next one) and ends it on one, frame-exact. */
    SC_P_LAUNCH,        /* launch quantize (SCLaunch): off, beat or bar. While the clock runs, PLAY on a stopped track and
                           RETRIGGER wait for the next beat or bar (see SCTrackState.cued) and start on its frame, at full
                           speed: from the loop start, or a paused loop from where it paused snapped back to the beat or
                           bar it was in. PLAY again while cued cancels it; STOP, RECORD or CLEAR too. */
    SC_P_SNAP_CALIPER,  /* UI only, 0/1: dragging the waveform calipers snaps them to the beat lines drawn behind it
                           (the clock's, counted from the start of the recording). */
    /* modulators: SC_MOD_FIELDS params per slot, see sc_mod_param() */
    SC_P_MOD1_SHAPE, SC_P_MOD1_RATE, SC_P_MOD1_DEPTH, SC_P_MOD1_SYNC, SC_P_MOD1_DEST, SC_P_MOD1_ON,
    SC_P_MOD1_TYPE, SC_P_MOD1_TRIGGER, SC_P_MOD1_ATTACK, SC_P_MOD1_DECAY, SC_P_MOD1_THRESH, SC_P_MOD1_NOTE,
    SC_P_MOD1_ENV_DEPTH, SC_P_MOD1_SEQ_TRIGGER, SC_P_MOD1_GLIDE, SC_P_MOD1_RESPONSE,
    SC_P_MOD1_STEP1, SC_P_MOD1_STEP8 = SC_P_MOD1_STEP1 + SC_SEQ_STEPS - 1,
    SC_P_MOD2_SHAPE, SC_P_MOD2_RATE, SC_P_MOD2_DEPTH, SC_P_MOD2_SYNC, SC_P_MOD2_DEST, SC_P_MOD2_ON,
    SC_P_MOD2_TYPE, SC_P_MOD2_TRIGGER, SC_P_MOD2_ATTACK, SC_P_MOD2_DECAY, SC_P_MOD2_THRESH, SC_P_MOD2_NOTE,
    SC_P_MOD2_ENV_DEPTH, SC_P_MOD2_SEQ_TRIGGER, SC_P_MOD2_GLIDE, SC_P_MOD2_RESPONSE,
    SC_P_MOD2_STEP1, SC_P_MOD2_STEP8 = SC_P_MOD2_STEP1 + SC_SEQ_STEPS - 1,
    SC_P_MOD3_SHAPE, SC_P_MOD3_RATE, SC_P_MOD3_DEPTH, SC_P_MOD3_SYNC, SC_P_MOD3_DEST, SC_P_MOD3_ON,
    SC_P_MOD3_TYPE, SC_P_MOD3_TRIGGER, SC_P_MOD3_ATTACK, SC_P_MOD3_DECAY, SC_P_MOD3_THRESH, SC_P_MOD3_NOTE,
    SC_P_MOD3_ENV_DEPTH, SC_P_MOD3_SEQ_TRIGGER, SC_P_MOD3_GLIDE, SC_P_MOD3_RESPONSE,
    SC_P_MOD3_STEP1, SC_P_MOD3_STEP8 = SC_P_MOD3_STEP1 + SC_SEQ_STEPS - 1,
    SC_P_MOD4_SHAPE, SC_P_MOD4_RATE, SC_P_MOD4_DEPTH, SC_P_MOD4_SYNC, SC_P_MOD4_DEST, SC_P_MOD4_ON,
    SC_P_MOD4_TYPE, SC_P_MOD4_TRIGGER, SC_P_MOD4_ATTACK, SC_P_MOD4_DECAY, SC_P_MOD4_THRESH, SC_P_MOD4_NOTE,
    SC_P_MOD4_ENV_DEPTH, SC_P_MOD4_SEQ_TRIGGER, SC_P_MOD4_GLIDE, SC_P_MOD4_RESPONSE,
    SC_P_MOD4_STEP1, SC_P_MOD4_STEP8 = SC_P_MOD4_STEP1 + SC_SEQ_STEPS - 1,
    SC_TRACK_PARAM_COUNT,

    /* ---- global parameters (track argument ignored) ---- */
    SC_G_DELAY_TIME = SC_TRACK_PARAM_COUNT, /* ms, while SC_G_DELAY_SYNC is Free */
    SC_G_DELAY_SYNC,    /* 0 Free (TIME in ms), 1 Tempo (SC_G_DELAY_NOTE at SC_G_TEMPO) */
    SC_G_DELAY_NOTE,    /* Tempo: a note value, 0 = 1/64 (shortest) … SC_NOTE_COUNT-1 = 1/1. One longer than the delay
                           holds (4 s, at slow tempos) is halved until it fits, so it stays on the beat. */
    SC_G_DELAY_FEEDBACK,
    SC_G_DELAY_TONE,
    SC_G_DELAY_LEVEL,
    SC_G_DELAY_REVERSE, /* 0/1: play each delay-time chunk backwards */
    SC_G_DELAY_WIDTH,   /* 0 = repeats centred, 1 = full left/right ping-pong */
    SC_G_REVERB_DECAY,
    SC_G_REVERB_DAMP,
    SC_G_REVERB_SIZE,   /* 0.25..2: scales the reverb's delay lines (the room); moving it bends the tail's pitch */
    SC_G_SHIMMER,       /* how much of the reverb's output is pitched up and fed back into it (and heard in its return) */
    SC_G_SHIMMER_TONE,  /* 0..1: the shimmer's brightness (a low pass on it, dark to open) */
    SC_G_SHIMMER_INTERVAL, /* SCShimmerInterval: how far the shimmer climbs each pass */
    SC_G_SHIMMER_DETUNE, /* 0..1: the shimmer's L/R detune and slow drift (smooth, chorused) */
    SC_G_REVERB_LEVEL,
    SC_G_MONITOR,
    SC_G_REC_DUCK_ON,   /* 0/1: duck the output while recording from the mic on the speaker */
    SC_G_REC_DUCK,      /* dB the output drops to then */
    SC_G_REC_ECHO_CANCEL, /* 0/1: subtract the speaker's playback from the mic (while on the speaker, see below) */
    SC_G_MASTER,
    SC_G_TEMPO,         /* BPM, in quarter notes (x/8 meters click eighths, twice as fast) */
    SC_G_METER,         /* time signature, a choice (sc_meter_beats / sc_meter_unit): 2/4 3/4 4/4 5/4 6/4 7/4 3/8 5/8
                           6/8 7/8 9/8 12/8. A beat (click) is the bottom number's note */
    SC_G_CLICK,         /* metronome (SCClickMode): off, while any track records or overdubs, or always (see SCClockState).
                           While it is on, recording is counted in: SC_CMD_RECORD that would start writing (on an
                           empty, playing or stopped track) arms it (see SCTrackState.countIn), and it starts recording
                           or overdubbing on a downbeat (a recording exactly on its frame): with the clock stopped,
                           after a bar; with it running, after the rest of the current bar and then a whole one.
                           RECORD again, PLAY, STOP or CLEAR disarm it. */
    SC_G_CLICK_LEVEL,
    SC_G_CLICK_PITCH,   /* semitones the click is transposed by (-12..+12, whole). A change takes effect once the
                           click ringing finishes, and the click canceller learns it over again (a
                           click of each accent) */
    SC_PARAM_COUNT
} SCParamID;

/* SC_P_REC_BARS's fixed lengths in bars, by value (0 for Free and Auto). */
int32_t sc_rec_bars_count(int32_t value);
/* SC_G_METER value -> beats per bar (the top number) and the beat's note (4 or 8, the bottom number). */
int32_t sc_meter_beats(int32_t value);
int32_t sc_meter_unit(int32_t value);

/* Note values (SC_UNIT_NOTE: SC_P_GRAIN_NOTE, SC_G_DELAY_NOTE, SC_P_COMP_NOTE, each SC_MOD_NOTE): straight, dotted (D) and triplet (T) from 1/64 to
   1/1, in order of length. */
#define SC_NOTE_COUNT 16
/* A note value param's value -> its length in quarter notes (SC_G_TEMPO's beat), e.g. 1/8D = 0.75; 0 if not one. */
float sc_note_quarters(SCParamID param, int32_t value);

typedef enum {
    SC_MOD_SHAPE = 0,
    SC_MOD_RATE,
    SC_MOD_DEPTH,
    SC_MOD_SYNC,
    SC_MOD_DEST,        /* 1...sc_mod_dest_count() (every LFO has a destination) */
    SC_MOD_ON,          /* 0/1 (off by default): an LFO that is off leaves its destination alone (it keeps running) */
    /* A slot is an LFO (the fields above) or an envelope (SC_MOD_TYPE): the envelope rises to 1 over ATTACK when its
       trigger fires (from wherever it is, so a fast run of triggers doesn't click), then falls back to 0 over DECAY,
       and moves its destination by ENV_DEPTH x its value (DEPTH is the LFO's). It reaches its destination the way an
       LFO does: DEST and ON are shared. Its value is in SCTrackState.modValues (0…1). */
    SC_MOD_TYPE,        /* LFO, envelope or sequence (SCModType) */
    SC_MOD_TRIGGER,     /* what fires the envelope (SCEnvTrigger) */
    SC_MOD_ATTACK,      /* ms to rise to 1 */
    SC_MOD_DECAY,       /* ms to fall from 1 to near 0 (-60 dB) */
    SC_MOD_THRESH,      /* dB: SC_ENV_LEVEL / SC_ENV_INPUT fire as the level they listen to rises through it */
    SC_MOD_NOTE,        /* SC_ENV_CLOCK: a note value (SC_UNIT_NOTE, 0 = 1/64 … SC_NOTE_COUNT-1 = 1/1) */
    SC_MOD_ENV_DEPTH,   /* -1…1: how far, and which way, the envelope moves its destination (modulatable) */
    /* A sequence (SC_MOD_TYPE_SEQ) steps through SC_SEQ_STEPS values (STEP1…), each -1…1, moving its destination by
       DEPTH (the LFO's) x the step, gliding to each over GLIDE. SEQ_TRIGGER (its own, so it can start on Loop while
       an envelope's starts on Level) picks the step: Loop spreads the steps over the loop window (the tape phase),
       Slice takes the playing slice's index (Chop: the slice that played; otherwise the slice the head is in), Clock
       counts NOTEs from the clock's start (bar 0), Level and Input step on to the next on each hit over THRESH (from the first,
       again on PLAY or a retrigger). Its step is in SCTrackState.modSteps. */
    SC_MOD_SEQ_TRIGGER, /* what picks a sequence's step (SCEnvTrigger), Loop by default */
    SC_MOD_GLIDE,       /* ms to move from one step's value to the next */
    /* An envelope on SC_ENV_LEVEL or SC_ENV_INPUT can follow how loud what it listens to is instead of firing on its
       hits: its value (0…1) is 0 at THRESH and below; 1 from 24 dB above it, or at 0 dBFS if that comes first (never
       less than 6 dB above). It takes about ATTACK to rise to a louder sound and DECAY to fall to a quieter one. */
    SC_MOD_RESPONSE,    /* what an envelope on Level or Input responds to (SCModResponse) */
    SC_MOD_STEP1,       /* -1…1, then each step in turn up to SC_MOD_STEP8 */
    SC_MOD_STEP8 = SC_MOD_STEP1 + SC_SEQ_STEPS - 1
} SCModField;

typedef enum {
    SC_MOD_TYPE_LFO = 0,
    SC_MOD_TYPE_ENV,
    SC_MOD_TYPE_SEQ,
    SC_MOD_TYPE_COUNT
} SCModType;

/* What an envelope on SC_ENV_LEVEL / SC_ENV_INPUT responds to (SC_MOD_RESPONSE). */
typedef enum {
    SC_MOD_RESPONSE_THRESHOLD = 0,  /* fires, at full height, on each rise through THRESH */
    SC_MOD_RESPONSE_LOUDNESS,  /* follows the level above THRESH */
    SC_MOD_RESPONSE_COUNT
} SCModResponse;

/* An envelope's trigger (SC_MOD_TRIGGER). Triggers are seen once per control block (32 frames). */
typedef enum {
    SC_ENV_LEVEL = 0,   /* the track's own sound (its source, before the inserts) rising through THRESH; it can fire
                           again once the level has fallen 6 dB below THRESH */
    SC_ENV_SLICE,       /* the tape head entering a new slice (SC_P_SLICES): in Chop mode each slice that plays
                           (CHANCE skips the ones it skips), in the other modes each slice boundary */
    SC_ENV_CLOCK,       /* the tempo clock crossing each NOTE (only while the clock runs) */
    SC_ENV_LOOP,        /* the tape head wrapping to the loop start (or retriggered to it) */
    SC_ENV_INPUT,       /* what the track would record (SC_P_REC_SOURCE: the live input, or the master mix without the
                           track's own dry sound) rising through THRESH, like SC_ENV_LEVEL; recording or not */
    SC_ENV_TRIGGER_COUNT
} SCEnvTrigger;

/* The compressor's sidechain (SC_P_COMP_KEY). */
typedef enum {
    SC_COMP_KEY_SELF = 0,  /* the signal reaching the compressor in the insert chain */
    SC_COMP_KEY_CLOCK,     /* a 0 dBFS hit each time the tempo clock crosses SC_P_COMP_NOTE (nothing while it is stopped):
                              pumping. The hit lasts 3x ATTACK (at least 5 ms, at most half the note). */
    SC_COMP_KEY_TRACK1     /* … SC_COMP_KEY_TRACK1 + SC_NUM_TRACKS - 1: that track's output (after its level and mute;
                              one 32-frame block late if it renders after this one). A track keyed by itself hears nothing. */
} SCCompKey;

/* Values of the choice params below, named so code compares names, not numbers. Each _COUNT is the number of
 * options (the param's max is _COUNT - 1). */

/* How far the reverb's shimmer climbs each pass (SC_G_SHIMMER_INTERVAL). */
typedef enum {
    SC_SHIMMER_OCTAVE = 0,  /* +12 */
    SC_SHIMMER_OCT_FIFTH,   /* +12 and +19 (the octave's fifth): the 2nd and 3rd harmonics */
    SC_SHIMMER_UP_DOWN,     /* +12 and -12: blooms both ways, a thick pad */
    SC_SHIMMER_FIFTH,       /* +7: climbs in fifths */
    SC_SHIMMER_INTERVAL_COUNT
} SCShimmerInterval;

/* The metronome (SC_G_CLICK). */
typedef enum {
    SC_CLICK_OFF = 0,
    SC_CLICK_REC,       /* while any track records or overdubs (and counts a bar in before it does) */
    SC_CLICK_ON,        /* always (the clock runs while the click is on) */
    SC_CLICK_COUNT
} SCClickMode;

/* Launch quantize (SC_P_LAUNCH): what a cued PLAY / RETRIGGER waits for while the clock runs. */
typedef enum {
    SC_LAUNCH_OFF = 0,
    SC_LAUNCH_BEAT,
    SC_LAUNCH_BAR,
    SC_LAUNCH_COUNT
} SCLaunch;

/* Chop slice playback (SC_P_ORDER): which slice sounds as the head crosses each. */
typedef enum {
    SC_ORDER_FORWARD = 0,
    SC_ORDER_REVERSE,
    SC_ORDER_RANDOM,
    SC_ORDER_PING_PONG,
    SC_ORDER_COUNT
} SCSliceOrder;

/* The pitch doubler's voice (SC_P_PITCH_DIRECTION), INTERVAL from the main voice. */
typedef enum {
    SC_DOUBLER_UP = 0,
    SC_DOUBLER_DOWN,
    SC_DOUBLER_BOTH,
    SC_DOUBLER_COUNT
} SCDoublerDirection;

/* What a track records (SC_P_REC_SOURCE). */
typedef enum {
    SC_REC_INPUT = 0,   /* the live input (mic) */
    SC_REC_RESAMPLE,    /* the master mix */
    SC_REC_SOURCE_COUNT
} SCRecSource;

/* The distortion insert's shaper (SC_P_DIST_TYPE). */
typedef enum {
    SC_DIST_SOFT = 0,   /* tanh, normalised so a full-scale input stays full scale (the former mixer DRIVE) */
    SC_DIST_HARD,       /* hard clip */
    SC_DIST_FOLD,       /* sine wavefolder: sin(pi/2 · x) */
    SC_DIST_TRI_FOLD,   /* triangle wavefolder: reflects at ±1, sharper and brighter than FOLD */
    SC_DIST_RECTIFY,    /* full-wave rectifier (soft): an octave up, gated-fuzz */
    SC_DIST_TYPE_COUNT
} SCDistType;

/* The filter insert's type (SC_P_FILTER_TYPE). */
typedef enum {
    SC_FILTER_DJ = 0,   /* FILTER: low pass below centre, high pass above */
    SC_FILTER_COMB,     /* a tuned feedback comb */
    SC_FILTER_FORMANT,    /* formants: FILTER morphs U → O → A → E → I (A at centre), RESONANCE sharpens them */
    SC_FILTER_TYPE_COUNT
} SCFilterType;

/* An LFO's shape (SC_MOD_SHAPE), named as the app labels them. */
typedef enum {
    SC_SHAPE_SINE = 0,
    SC_SHAPE_TRI,
    SC_SHAPE_SAW,       /* rising */
    SC_SHAPE_RAMP,      /* falling */
    SC_SHAPE_SQUARE,
    SC_SHAPE_RANDOM,    /* sample and hold: a new level each cycle */
    SC_SHAPE_GLIDE,     /* smooth random: glides to a new level each cycle */
    SC_SHAPE_PULSE,     /* exponential decay from the top each cycle */
    SC_SHAPE_COUNT
} SCLfoShape;

typedef enum {
    SC_UNIT_PLAIN = 0,
    SC_UNIT_PERCENT,
    SC_UNIT_BIPOLAR,
    SC_UNIT_SPEED,      /* multiplier, e.g. 1.00x */
    SC_UNIT_SEMITONES,
    SC_UNIT_MS,
    SC_UNIT_SECONDS,
    SC_UNIT_PER_SECOND,
    SC_UNIT_INTEGER,
    SC_UNIT_CHOICE,     /* labels via sc_param_choice_label */
    SC_UNIT_MOD_RATE,   /* text via sc_describe_mod_rate */
    SC_UNIT_FILTER,     /* -1 LP … 0 off … +1 HP (DJ type); see sc_comb_hz for the comb type */
    SC_UNIT_PAN,
    SC_UNIT_HZ,
    SC_UNIT_BITS,       /* bit depth; the max value means off */
    SC_UNIT_DB,         /* decibels */
    SC_UNIT_BPM,        /* beats per minute */
    SC_UNIT_NOTE,       /* a note value (1/16, 1/8D, 1/4T…), index into sc_note_quarters; text via sc_param_choice_label */
    SC_UNIT_RATIO       /* a compressor ratio, x:1 */
} SCUnit;

typedef struct {
    const char *name;
    const char *shortName;
    float minValue;
    float maxValue;
    float defaultValue;
    SCUnit unit;
    int32_t isGlobal;
    int32_t isModulatable;
    int32_t isDiscrete;
} SCParamInfo;

/* A take's place on the tempo grid: the tempo (SC_G_TEMPO, quarter notes) and meter (an SC_G_METER value) it was
   recorded at, and how many beats (clicks of that meter) the whole tape holds. A take recorded in whole bars
   (SC_P_REC_BARS not Free) gets one; bpm 0 means none (a Free-length take, pasted audio without one, an empty track).
   Played at SC_P_SPEED s, the tape's tempo is bpm x |s|: the calipers don't change it, only which beats loop. */
typedef struct {
    float bpm;
    int32_t meter;
    int32_t beats;
} SCTake;

typedef struct {
    SCTrackStatus status;
    SCPlayMode mode;
    float playhead;       /* tape head, 0..1 of recorded length */
    float chopPlayhead;   /* chop mode: read position of the sounding slice, 0..1 of recorded length; -1 when silent */
    float grainCenter;    /* grain mode: where new grains spawn (POS, before spray), 0..1 of recorded length */
    float loopStart;      /* 0..1 */
    float loopLength;     /* 0..1, start+length <= 1 */
    float lengthSeconds;  /* recorded length (grows while recording) */
    float peak;           /* output peak, decaying */
    int32_t currentSlice;
    int32_t numSlices;
    float modValues[SC_NUM_MODS]; /* -1..1 (an LFO), 0..1 (an envelope), -1..1 (a sequence: its glided step value) */
    int32_t modSteps[SC_NUM_MODS]; /* a sequence's step now (0…SC_SEQ_STEPS-1); -1 for any other slot */
    float head2Playhead;  /* loop mode with HEAD 2 on: the second head, 0..1 of recorded length; -1 otherwise */
    int32_t countIn;      /* armed (counted in, see SC_G_CLICK): beats left before it starts recording (counting down to 1); else 0 */
    int32_t finishing;    /* 1 while a recording told to stop records on to its bar line (SC_P_REC_BARS) */
    int32_t cued;         /* 1 while PLAY or RETRIGGER waits for its beat or bar (SC_P_LAUNCH) */
    int32_t paused;       /* 1 while SC_TRACK_STOPPED by PLAY (paused where the head was); 0 once STOP sends it back */
    SCTake take;          /* the tape's grid (bpm 0: none), set once a take finishes; kept by overdubs, cleared by CLEAR */
    float compReduction;  /* the compressor's gain reduction now, dB >= 0 (0 while it is off) */
    uint32_t tapeEdits;   /* counts changes to the tape (each block a take or overdub writes in, a clear, a paste
                             landing): unchanged means the tape is as it was, without copying it (unsaved changes) */
} SCTrackState;

/* The shared tempo clock (SC_G_TEMPO, SC_G_METER). It runs while any track plays, records or overdubs, or while
   SC_G_CLICK is 2 (always), starting from bar 0, beat 0, and stops when none of that holds. Every beat is a whole
   number of frames. It also runs while a track is armed for a count-in. The metronome click is added to the output after the master volume (it has its own level), ducked
   along with the loops by the record duck (each click at the duck's level as it starts), and is left out of what tracks
   resample. */
typedef struct {
    int32_t running;
    int32_t clicking;     /* 1 while the click sounds (SC_G_CLICK) */
    int32_t bar;          /* bars since the clock started, from 0 */
    int32_t beat;         /* beat in the bar, from 0 */
    int32_t beatsPerBar;
    float beatPhase;      /* 0..1 through the beat */
} SCClockState;

/* lifecycle */
SCEngine *sc_create(double sampleRate, double maxSecondsPerTrack);
void sc_destroy(SCEngine *engine);
void sc_set_sample_rate(SCEngine *engine, double sampleRate); /* resamples the loops (a recording in progress is lost) */
double sc_sample_rate(const SCEngine *engine);

/* audio thread */
void sc_process_input(SCEngine *engine, const float *left, const float *right /* nullable */, int32_t frames);
void sc_render(SCEngine *engine, float *left, float *right /* nullable */, int32_t frames);

/* control */
/* Queues a command for the next render. Returns 1, or 0 if it was not queued: an invalid track, or the queue full
   (255 commands not yet rendered: the audio isn't running). */
int32_t sc_send_command(SCEngine *engine, int32_t track, SCCommand command);
float sc_set_param(SCEngine *engine, int32_t track, SCParamID param, float value); /* returns clamped value */
float sc_get_param(const SCEngine *engine, int32_t track, SCParamID param);
/* Scrub (only while SC_P_SCRUB is on, any mode). While active, the tape head follows `position`
 * (0..1 of the whole recording, ignoring the loop window) like a hand on the reel: it jumps there
 * when scrubbing starts, then glides after later positions. It sounds even while the track is
 * stopped. Loop and Chop play the tape under the finger at the speed it moves (silent when held
 * still; Chop slice triggers pause); Grain spawns its grains around the finger instead of POS. On release
 * the tape carries on from where it was left (snapping back into the loop window if it was left
 * outside it). Call it on every touch move with the finger's `velocity` (recording fractions per
 * second, e.g. from the gesture): between calls the core keeps the target moving at that speed,
 * so the head runs smoothly instead of stepping once per touch event. Any non-audio thread. */
void sc_scrub(SCEngine *engine, int32_t track, int32_t active, float position, float velocity);
/* Sample clipboard (main thread, like sc_send_command).
 * sc_sample_frames: frames on the track's tape (0 when empty).
 * sc_copy_sample: copies up to maxFrames of the tape into left/right (right nullable); returns frames copied.
 * sc_paste_sample: replaces the track's tape with `frames` of left/right (right nullable = mono; clipped to
 *   the track's capacity, sc_sample_capacity). The track ends up stopped at the loop start, its params kept.
 *   Applied at the next render; returns 0 while an earlier paste is still pending (sc_paste_pending). The tape
 *   has no grid then (SCTrackState.take); sc_paste_take gives it `take` (nullable: none), e.g. a take's own after
 *   an edit that keeps its beats, or a saved project's. */
int32_t sc_sample_frames(const SCEngine *engine, int32_t track);
int32_t sc_sample_capacity(const SCEngine *engine);
int32_t sc_copy_sample(const SCEngine *engine, int32_t track, float *left, float *right, int32_t maxFrames);
int32_t sc_paste_sample(SCEngine *engine, int32_t track, const float *left, const float *right, int32_t frames);
int32_t sc_paste_take(SCEngine *engine, int32_t track, const float *left, const float *right, int32_t frames,
                      const SCTake *take);
int32_t sc_paste_pending(const SCEngine *engine);
/* SC_P_KEEP_PITCH in Loop mode: frames the tape is read ahead of the head for the time stretch (its latency, covered
   so the stretched tape still plays in step with the head). */
int32_t sc_keep_pitch_lookahead(const SCEngine *engine);
/* While SC_G_REC_DUCK_ON is on, duck the whole output by SC_G_REC_DUCK while any track records or overdubs from
 * the mic input (not resample). Turn this on when the output is a loudspeaker the mic can hear: otherwise the
 * other tracks bleed into a new recording at full level, and an overdub writes the loop back on top every pass
 * (acoustic feedback that squeals). Resampling still hears the full mix. Off by default. Any non-audio thread. */
void sc_set_mute_on_mic_overdub(SCEngine *engine, int32_t enabled);
/* The audio round trip, in frames: from a frame leaving sc_render to the same moment's sound arriving through
 * sc_process_input (output and input latency, and buffering). Mic recordings and overdubs are shifted back by it (plus
 * the echo canceller's own delay while it runs), so what is played in time with the output lands in time with it.
 * 0 by default. Any non-audio thread. */
void sc_set_io_latency(SCEngine *engine, int32_t frames);
int32_t sc_output_muted(const SCEngine *engine); /* 1 while that duck is in effect */
/* The same setting also runs the echo canceller (while SC_G_REC_ECHO_CANCEL is on), all the time, not only while
 * recording, so it has learnt the speaker-to-mic path by the time a recording starts. It subtracts its estimate of
 * the playback from the mic (no gating, so what is played into the mic comes through whole) and delays the mic by
 * 64 frames while it runs. While it runs the output is mono (the phone's two speakers would otherwise give the
 * difference between left and right a second path to the mic, which it can't cancel). sc_echo_reduction_db: how far it brings the mic level down, in dB (smoothed), i.e. the
 * echo reduction while nothing is played into the mic; 0 while it isn't running or nothing plays. Any thread. */
float sc_echo_reduction_db(const SCEngine *engine);
/* Times the echo canceller started over because cancelling made the mic louder. Any thread. */
int32_t sc_echo_resets(const SCEngine *engine);
/* The metronome click canceller (runs with the echo canceller): [clicks learnt per accent (3), resets, last click's
   band level over its echo window vs before it (dB), last residue vs the echo expected (dB), clicks not learnt from, what started on the last click and was still
   there at the end of its window vs the window (dB: something played, not learnt from, when well over what was there before and the
   echo expected there)].
   Returns the count written. */
int32_t sc_click_cancel_stats(const SCEngine *engine, float *out, int32_t maxCount);

/* metadata */
SCParamInfo sc_param_info(SCParamID param);
float sc_param_to_norm(SCParamID param, float value);
float sc_norm_to_param(SCParamID param, float norm);
const char *sc_param_choice_label(SCParamID param, int32_t index); /* NULL if none */
SCParamID sc_mod_param(int32_t slot, SCModField field);
int32_t sc_mod_dest_count(void);                 /* destinations are 1...count */
SCParamID sc_mod_dest_param(int32_t destIndex);  /* SC_P_MODE for 0/invalid */
void sc_describe_mod_rate(float rate, int32_t synced, char *out, int32_t maxLen);
/* SC_P_FX_ORDER value ⇄ chain. `order` holds SC_NUM_INSERTS SCInsert values, first in the chain first.
 * encode returns -1 unless `order` names each insert exactly once; decode clamps the value. */
int32_t sc_fx_order_encode(const int32_t *order);
void sc_fx_order_decode(int32_t value, int32_t *order);
/* Comb filter type: the pitch, in Hz, that a SC_P_FILTER value sounds at (the fundamental of the comb's peaks;
 * negative feedback sounds an octave below its delay). 0 counts as positive. */
float sc_comb_hz(float filter);
/* SC_P_FILTER_KEY values. */
typedef enum {
    SC_SCALE_OFF = 0,
    SC_SCALE_CHROMATIC,
    SC_SCALE_MAJOR,
    SC_SCALE_MINOR,
    SC_SCALE_DORIAN,
    SC_SCALE_MIXOLYDIAN,
    SC_SCALE_MAJOR_PENT,
    SC_SCALE_MINOR_PENT,
    SC_SCALE_COUNT
} SCCombScale;
/* The SC_P_FILTER value nearest `filter`, on its side of centre, whose comb pitch (sc_comb_hz) is a note of
 * `scale` (SCCombScale) on `root` (0 = C … 11 = B), in twelve-tone equal temperament (A4 = 440 Hz).
 * SC_SCALE_OFF returns `filter`. */
float sc_comb_snap(float filter, int32_t scale, int32_t root);
/* Notes per octave of a SCCombScale (12 for off and chromatic). */
int32_t sc_comb_scale_notes(int32_t scale);

/* telemetry */
SCTrackState sc_track_state(const SCEngine *engine, int32_t track);
float sc_effective_param(const SCEngine *engine, int32_t track, SCParamID param);
void sc_effective_params(const SCEngine *engine, int32_t track, float *out, int32_t count);
int32_t sc_waveform(const SCEngine *engine, int32_t track, float *out, int32_t bins);
int32_t sc_grain_positions(const SCEngine *engine, int32_t track, float *out, int32_t maxCount);
/* A grain the track started: where it began reading (0..1 of recorded length) and how long it sounds. */
typedef struct {
    float position;
    float seconds;
} SCGrainSpawn;
/* Grains started since `*seen` (a running count of the track's spawns; it wraps): writes the newest of them,
 * up to maxCount (and SC_GRAIN_HISTORY), oldest first, and returns how many. `*seen` becomes the count now, so
 * passing it back next time gives only newer ones; pass maxCount 0 to just catch up. */
int32_t sc_grain_spawns(const SCEngine *engine, int32_t track, uint32_t *seen, SCGrainSpawn *out, int32_t maxCount);
float sc_master_peak(const SCEngine *engine);
/* How hard rendering works: the time sc_render takes over the time its frames last (1 = the deadline; audio
 * breaks up before that, as the system needs some of each buffer too). */
typedef struct {
    float load;       /* smoothed over ~300 ms */
    float peak;       /* the worst single buffer since the last call (the call resets it) */
    int32_t dropouts; /* buffers the system skipped, counted from sc_note_render_time, since the engine was made */
} SCCpuLoad;
/* Main thread (it resets the peak). */
SCCpuLoad sc_cpu_load(SCEngine *engine);
/* Audio thread, just before sc_render: the host's sample time of the buffer (AudioTimeStamp.mSampleTime). A
 * buffer that starts after the previous one ended counts as a dropout (a jump back or of over a second doesn't). */
void sc_note_render_time(SCEngine *engine, double sampleTime, int32_t frames);
SCClockState sc_clock_state(const SCEngine *engine);
/* Live output scope: the last `count` (<= SC_SCOPE_SAMPLES) samples of the track's post-level
 * output, mono (L+R)/2, oldest first. Returns the number of samples written (count, clamped). */
int32_t sc_scope(const SCEngine *engine, int32_t track, float *out, int32_t count);
/* The track's EQ curve as it sounds now (after modulation; flat while the EQ is off): its gain in dB at each of
 * `count` frequencies in Hz. Any non-audio thread. */
void sc_eq_response(const SCEngine *engine, int32_t track, const float *hz, float *db, int32_t count);
/* The curve of an EQ set by `params` (SC_TRACK_PARAM_COUNT plain values, as sc_get_param gives them; SC_P_EQ_ON is
 * ignored), in dB at each of `count` frequencies: the whole EQ for stage -1, else one stage of it alone (0 = high
 * pass, 1..3 = bands, 4 = low pass). For drawing it from the values being set, without waiting for the audio thread. */
#define SC_EQ_STAGE_COUNT 5
void sc_eq_curve(const float *params, double sampleRate, int32_t stage, const float *hz, float *db, int32_t count);
/* The signal into and out of the track's EQ (before level and pan, mono), the last `count` (<= SC_SCOPE_SAMPLES)
 * samples of each, oldest first, sample for sample. Returns the number written to each. */
int32_t sc_eq_scope(const SCEngine *engine, int32_t track, float *pre, float *post, int32_t count);
/* The shared reverb's return as it goes into the master (after RETURN, before the master volume), mono: the last
 * `count` (<= SC_SCOPE_SAMPLES) samples, oldest first. Returns the number written. For the REVERB tab's spectrogram. */
int32_t sc_reverb_scope(const SCEngine *engine, float *out, int32_t count);

#ifdef __cplusplus
}
#endif

#endif /* SAMPLER_CORE_H */
