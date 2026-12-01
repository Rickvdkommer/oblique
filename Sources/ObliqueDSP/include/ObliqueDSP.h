#ifndef OBLIQUE_DSP_H
#define OBLIQUE_DSP_H

#include <math.h>
#include <stdbool.h>
#include <stdint.h>

#if defined(__has_attribute) && __has_attribute(nonblocking)
#  define OB_REALTIME __attribute__((nonblocking))
#else
#  define OB_REALTIME
#endif

#ifdef __cplusplus
extern "C" {
#endif

// Threading contract
// - create/destroy/prepare/reset: control thread, never while rendering.
// - set_param/get_param/meter/note_state: any thread (relaxed atomics); set_param is also
//   callable from the render thread (it is lock-free), hence OB_REALTIME.
// - Everything marked OB_REALTIME: the audio render thread only.

// ---------------------------------------------------------------------------
// Parameter metadata

enum {
  OB_UNIT_GENERIC = 0,
  OB_UNIT_HZ,
  OB_UNIT_SECONDS,
  OB_UNIT_MS,
  OB_UNIT_CENTS,
  OB_UNIT_SEMITONES,
  OB_UNIT_BPM,
  OB_UNIT_DB,
  OB_UNIT_BOOL,
  OB_UNIT_INDEXED,
  OB_UNIT_RATIO,
  OB_UNIT_PERCENT,
};

enum {
  OB_PARAM_LOG = 1u << 0,
  OB_PARAM_INTEGER = 1u << 1,
};

typedef struct ObParamInfo {
  const char *identifier;
  const char *name;
  float min;
  float max;
  float def;
  uint32_t unit;
  uint32_t flags;
} ObParamInfo;

// ---------------------------------------------------------------------------
// Packed MIDI messages
// bits 31..24 source (0..30 = MIDI sources, 31 = the app itself)
// bits 23..16 status byte, bits 15..8 data1, bits 7..0 data2
// Status OB_MSG_COMMAND carries app commands in data1 (argument in data2).

#define OB_SOURCE_APP 31u
// Chords played by the left hand: never latched by Hold.
#define OB_SOURCE_HANDS 29u
#define OB_MSG_COMMAND 0xF9u

enum {
  OB_CMD_HOLD_TAP = 1,
  OB_CMD_PANIC = 2,
  OB_CMD_RELEASE_SOURCE = 3,
};

static inline uint32_t ob_pack(uint32_t source, uint32_t status, uint32_t d1, uint32_t d2) {
  return ((source & 0x1Fu) << 24) | ((status & 0xFFu) << 16) | ((d1 & 0x7Fu) << 8) | (d2 & 0x7Fu);
}
static inline uint32_t ob_msg_source(uint32_t m) { return (m >> 24) & 0x1Fu; }
static inline uint32_t ob_msg_status(uint32_t m) { return (m >> 16) & 0xFFu; }
static inline uint32_t ob_msg_data1(uint32_t m) { return (m >> 8) & 0x7Fu; }
static inline uint32_t ob_msg_data2(uint32_t m) { return m & 0x7Fu; }

// ---------------------------------------------------------------------------
// Lock-free single-producer / single-consumer ring of packed messages

typedef struct ObRing ObRing;

ObRing *ob_ring_create(uint32_t capacity);
void ob_ring_destroy(ObRing *ring);
bool ob_ring_push(ObRing *ring, uint32_t value) OB_REALTIME;
bool ob_ring_pop(ObRing *ring, uint32_t *value) OB_REALTIME;

// ---------------------------------------------------------------------------
// Note router: turns the raw key stream into the played stream (Hold/latch)
//
// Capture mode (default): tapping Hold while keys are down latches exactly those
// keys (replacing any previous latch); tapping with no keys down releases the
// latch. Latched notes ignore key-up, other keys play normally on top.
// Replace mode: tapping Hold toggles hold-on; while on, every played note is
// latched and the first note after all keys are up replaces the latch.
// The hold CC (default 64) is consumed on its rising edge (value >= 64).
// CC120/CC123 and OB_CMD_PANIC release everything. Other messages pass through.
// Notes from OB_SOURCE_HANDS play and release normally but are never latched.

typedef struct ObNoteRouter ObNoteRouter;
typedef void (*ObMidiSink)(void *context, uint32_t packed) OB_REALTIME;

enum {
  OB_HOLD_CAPTURE = 0,
  OB_HOLD_REPLACE = 1,
};

ObNoteRouter *ob_router_create(void);
void ob_router_destroy(ObNoteRouter *router);
void ob_router_reset(ObNoteRouter *router);
void ob_router_configure(ObNoteRouter *router, uint32_t hold_mode, uint32_t hold_cc) OB_REALTIME;
void ob_router_handle(ObNoteRouter *router, uint32_t packed, ObMidiSink sink, void *context) OB_REALTIME;
void ob_router_state(const ObNoteRouter *router, uint64_t held[2], uint64_t latched[2]) OB_REALTIME;

// ---------------------------------------------------------------------------
// Chords and musical time
//
// One transport keeps a single continuous beat for the whole engine. Once per render cycle
// the master render block calls ob_transport_cycle (before it pulls its input), which applies
// pending requests and returns that cycle's ObClock. Every kernel rendered in the cycle reads
// the same clock, so synth, FX and groove agree on beats, the groove's start and stop, and
// chord changes, to the frame. Kernels are pure functions of the clock.

#define OB_CHORD_MAX_NOTES 8

// A chord as the left hand plays it. Silence = no notes and no tones.
typedef struct ObChord {
  uint32_t serial;                       // set by the transport: changes with every new chord
  uint8_t degree;                        // scale degree it was played as (1...7), 0 = none
  uint8_t root;                          // pitch class of the chord root (valid when tone_count > 0)
  uint8_t fifth;                         // pitch class of its fifth (diminished in half-diminished chords)
  uint8_t note_count;
  uint8_t tone_count;
  uint8_t notes[OB_CHORD_MAX_NOTES];     // voiced MIDI notes for the pad, low to high
  uint8_t velocities[OB_CHORD_MAX_NOTES];
  uint8_t tones[OB_CHORD_MAX_NOTES];     // pitch classes, root first (Sparkle draws from these)
} ObChord;

// Fills a chord (root = tones[0], fifth = tones[2], or root + 7 with fewer than three tones).
void ob_chord_set(ObChord *chord, uint8_t degree, const uint8_t *notes, const uint8_t *velocities,
                  uint32_t note_count, const uint8_t *tones, uint32_t tone_count);
// Same notes, velocities and tones (serial and degree ignored).
bool ob_chord_same(const ObChord *a, const ObChord *b) OB_REALTIME;

typedef struct ObClock {
  double beat;                // beat at the cycle's first frame; continuous, never jumps back
  double beats_per_frame;
  float tempo;                // BPM
  uint32_t frames;            // frames in this cycle
  double play_beat;           // downbeat of bar 1 of the groove's current (or last) run; +INF before any
  double stop_beat;           // the groove stops at this beat; +INF while it runs on
  ObChord chord;              // sounding at frame 0
  ObChord next;               // queued: takes over at next_beat (valid when has_next)
  double next_beat;
  bool has_next;
} ObClock;

static inline double ob_clock_beat_at(const ObClock *c, double frame) {
  return c->beat + frame * c->beats_per_frame;
}

// The groove runs at `beat`.
static inline bool ob_clock_running_at(const ObClock *c, double beat) {
  return beat >= c->play_beat && beat < c->stop_beat;
}

// First frame of this cycle at or after `beat`; c->frames when it lies beyond the cycle.
static inline uint32_t ob_clock_frame_at(const ObClock *c, double beat) {
  if (beat <= c->beat) return 0;
  double frame = ceil((beat - c->beat) / c->beats_per_frame - 1e-6);
  return frame >= (double)c->frames ? c->frames : (uint32_t)frame;
}

// Frame at which `next` takes over in this cycle (c->frames when not in this cycle).
static inline uint32_t ob_clock_change_frame(const ObClock *c) {
  return c->has_next ? ob_clock_frame_at(c, c->next_beat) : c->frames;
}

// The chord sounding at `frame` of this cycle.
static inline const ObChord *ob_clock_chord_at(const ObClock *c, uint32_t frame) {
  return c->has_next && frame >= ob_clock_change_frame(c) ? &c->next : &c->chord;
}

// A free-running clock for tests and offline renders: beat 0, groove stopped, silence.
void ob_clock_init(ObClock *clock, float tempo, double sample_rate, uint32_t frames);
// Moves the clock on to the following block of `frames` (adopting `next` once it has passed).
void ob_clock_step(ObClock *clock, uint32_t frames);

enum {
  OB_TIMING_FREE = 0,         // a new chord sounds at once
  OB_TIMING_BEAT = 1,         // ... on the next beat while the groove runs
  OB_TIMING_BAR = 2,          // ... on the next bar line while the groove runs
};

typedef struct ObTransport ObTransport;

typedef struct ObTransportState {
  double beat;                // at the end of the last rendered cycle
  float tempo;
  double play_beat;
  double stop_beat;
  uint8_t chord_degree;       // the sounding chord (0 = none)
  uint8_t next_degree;        // the queued chord (when has_next)
  bool has_next;
  double next_beat;
  uint64_t cycles;            // render cycles so far
} ObTransportState;

ObTransport *ob_transport_create(void);
void ob_transport_destroy(ObTransport *transport);
// Control thread, not while rendering. Keeps the musical state (beat, tempo, groove, chords).
void ob_transport_prepare(ObTransport *transport, double sample_rate);
// Requests from any thread, applied at the start of the next render cycle.
void ob_transport_set_tempo(ObTransport *transport, float bpm);
// Starts the groove on the next beat (that beat is bar 1). `immediate` starts it right away
// and moves the beat grid forward to meet it (for when nothing tempo-synced is audible).
// While running, a play request just cancels a pending stop.
void ob_transport_play(ObTransport *transport, bool immediate);
// Stops the groove on the next beat (cancels a run that has not started yet).
void ob_transport_stop(ObTransport *transport);
// The chord to play and when (OB_TIMING_*): the latest call wins. Non-real-time threads;
// callers serialise their calls. A chord equal to the sounding one cancels a queued change.
void ob_transport_set_chord(ObTransport *transport, const ObChord *chord, uint32_t timing);
// Render thread: once per cycle, by the master render block before it pulls its input.
// A negative sample_time means the host gave none (the transport counts frames itself).
const ObClock *ob_transport_cycle(ObTransport *transport, double sample_time, uint32_t frames) OB_REALTIME;
// Render thread: the clock of the cycle in progress (for kernels rendered inside that pull).
const ObClock *ob_transport_clock(const ObTransport *transport) OB_REALTIME;
// Any thread: a consistent snapshot.
void ob_transport_state(const ObTransport *transport, ObTransportState *state);

// ---------------------------------------------------------------------------
// Synth: 32-voice instrument

#define OB_SYNTH_MAX_INPUTS 4

enum {
  OB_SYNTH_OSC1_WAVE = 0,   // 0 sine, 1 triangle, 2 saw, 3 pulse
  OB_SYNTH_OSC1_LEVEL,
  OB_SYNTH_OSC2_WAVE,
  OB_SYNTH_OSC2_LEVEL,
  OB_SYNTH_OSC2_OCTAVE,     // -2..2
  OB_SYNTH_OSC2_DETUNE,     // cents
  OB_SYNTH_PULSE_WIDTH,
  OB_SYNTH_SUB_LEVEL,
  OB_SYNTH_NOISE_LEVEL,
  OB_SYNTH_STEREO_SPREAD,
  OB_SYNTH_DRIFT,
  OB_SYNTH_FM_ON,           // replaces osc1/osc2 with a 2-operator FM pair
  OB_SYNTH_FM_RATIO,
  OB_SYNTH_FM_INDEX,
  OB_SYNTH_FM_ENV,
  OB_SYNTH_FM_DECAY,
  OB_SYNTH_FILTER_CUTOFF,
  OB_SYNTH_FILTER_RESONANCE,
  OB_SYNTH_FILTER_ENV,      // octaves
  OB_SYNTH_FILTER_KEYTRACK,
  OB_SYNTH_AMP_ATTACK,
  OB_SYNTH_AMP_DECAY,
  OB_SYNTH_AMP_SUSTAIN,
  OB_SYNTH_AMP_RELEASE,
  OB_SYNTH_FILT_ATTACK,
  OB_SYNTH_FILT_DECAY,
  OB_SYNTH_FILT_SUSTAIN,
  OB_SYNTH_FILT_RELEASE,
  OB_SYNTH_LFO_RATE,
  OB_SYNTH_LFO_PITCH,       // cents
  OB_SYNTH_LFO_FILTER,      // octaves
  OB_SYNTH_LFO_AMP,
  OB_SYNTH_VELOCITY,
  OB_SYNTH_BEND_RANGE,      // semitones
  OB_SYNTH_LEVEL,           // dB
  OB_SYNTH_HOLD_MODE,       // OB_HOLD_CAPTURE / OB_HOLD_REPLACE
  OB_SYNTH_HOLD_CC,
  OB_SYNTH_ARP_DENSITY,     // Sparkle: chance each step plays a note, 0 = off
  OB_SYNTH_ARP_RANGE,       // Sparkle: octaves of spread above C3
  OB_SYNTH_ARP_GATE,        // Sparkle: note length in beats
  OB_SYNTH_ARP_MODE,        // Sparkle: OB_ARP_*
  OB_SYNTH_ARP_RATE,        // Sparkle: 0 = 1/8, 1 = 1/16, 2 = 1/8 triplets
  OB_SYNTH_ARP_DECAY,       // Sparkle: seconds of its own pluck envelope
  OB_SYNTH_UNISON,          // 0..1: four detuned copies of osc 1 per voice, wider as it rises
  OB_SYNTH_PARAM_COUNT
};

enum {
  OB_ARP_HOP = 0,           // random chord tones, hopping between low and high octaves
  OB_ARP_UP,
  OB_ARP_DOWN,
  OB_ARP_UP_DOWN,
  OB_ARP_LEAP,              // up through the chord, alternating a low and a high octave
  OB_ARP_MODE_COUNT
};

typedef struct ObSynth ObSynth;

ObSynth *ob_synth_create(void);
void ob_synth_destroy(ObSynth *synth);
void ob_synth_prepare(ObSynth *synth, double sample_rate, uint32_t max_frames);
void ob_synth_reset(ObSynth *synth);
void ob_synth_attach_input(ObSynth *synth, uint32_t slot, ObRing *ring);
void ob_synth_set_param(ObSynth *synth, uint32_t id, float value) OB_REALTIME;
float ob_synth_get_param(const ObSynth *synth, uint32_t id);
void ob_synth_handle(ObSynth *synth, uint32_t packed) OB_REALTIME;
// Drains the attached input rings, then renders `frames` (<= max_frames) of stereo audio
// starting at frame `offset` of the clock's cycle. The pad plays the clock's chord (notes
// from OB_SOURCE_HANDS) and Sparkle draws from its tones.
void ob_synth_render(ObSynth *synth, float *left, float *right, uint32_t frames,
                     const ObClock *clock, uint32_t offset) OB_REALTIME;
void ob_synth_note_state(const ObSynth *synth, uint64_t held[2], uint64_t latched[2], uint64_t sounding[2]);
uint32_t ob_synth_active_voices(const ObSynth *synth);
// Sparkle notes currently sounding (bitmask like note_state) and the total fired since prepare.
void ob_synth_sparkle_state(const ObSynth *synth, uint64_t notes[2]);
uint32_t ob_synth_sparkle_fired(const ObSynth *synth);
uint32_t ob_synth_param_count(void);
bool ob_synth_param_info(uint32_t id, ObParamInfo *info);

// ---------------------------------------------------------------------------
// FX: ladder filter -> stutter -> grain cloud -> tape echo -> reverb (shimmer, freeze)
//     -> output gain -> limiter -> clamp

enum {
  OB_FX_FILTER_CUTOFF = 0,  // Hz, log
  OB_FX_FILTER_RESONANCE,
  OB_FX_FILTER_DRIVE,
  OB_FX_STUTTER_ACTIVE,     // gate: engages on the next 1/16 of the tempo grid
  OB_FX_STUTTER_START_DIV,  // index into 1/2, 1/4, 1/8, 1/16, 1/32
  OB_FX_STUTTER_END_DIV,
  OB_FX_STUTTER_TIGHTEN,    // 1 = one division shorter per beat held, down to END_DIV
  OB_FX_STUTTER_MIX,
  OB_FX_GRAIN_AMOUNT,
  OB_FX_GRAIN_SIZE,         // ms
  OB_FX_GRAIN_DENSITY,      // grains per second
  OB_FX_GRAIN_SPREAD,       // seconds of position jitter
  OB_FX_GRAIN_PITCH,        // probability of octave jumps
  OB_FX_ECHO_TIME,          // ms, used when sync is off
  OB_FX_ECHO_SYNC,
  OB_FX_ECHO_DIVISION,      // index into 1/16, 1/8T, 1/8, 1/8D, 1/4T, 1/4, 1/4D, 1/2
  OB_FX_ECHO_FEEDBACK,      // up to 1.15 (saturation bounds the runaway)
  OB_FX_ECHO_TONE,          // Hz, low-pass in the feedback loop
  OB_FX_ECHO_WOW,
  OB_FX_ECHO_MIX,
  OB_FX_REVERB_SIZE,
  OB_FX_REVERB_DECAY,       // seconds
  OB_FX_REVERB_DAMPING,
  OB_FX_REVERB_MOD,
  OB_FX_REVERB_MIX,
  OB_FX_REVERB_SHIMMER,
  OB_FX_REVERB_FREEZE,
  OB_FX_OUTPUT_GAIN,        // dB
  OB_FX_PARAM_COUNT
};

enum {
  OB_FX_METER_PEAK_L = 0,   // linear, decaying peak
  OB_FX_METER_PEAK_R,
  OB_FX_METER_LIMITER_GR,   // dB of gain reduction, >= 0
  OB_FX_METER_STUTTER,      // 0 idle, 1 waiting for the grid, 2 repeating
  OB_FX_METER_STUTTER_DIV,  // current division index
  OB_FX_METER_FREEZE,       // freeze crossfade 0..1
  OB_FX_METER_BEAT_PHASE,   // 0..1 within the current beat
  OB_FX_METER_BEAT,         // beat counter modulo 16
  OB_FX_METER_GRAINS,       // active grains
  OB_FX_METER_SAFETY_TRIPS, // NaN/Inf resets since prepare
  OB_FX_METER_COUNT
};

typedef struct ObFX ObFX;

ObFX *ob_fx_create(void);
void ob_fx_destroy(ObFX *fx);
void ob_fx_prepare(ObFX *fx, double sample_rate, uint32_t max_frames);
void ob_fx_reset(ObFX *fx);
void ob_fx_set_param(ObFX *fx, uint32_t id, float value) OB_REALTIME;
float ob_fx_get_param(const ObFX *fx, uint32_t id);
// Processes `frames` (<= max_frames, the whole cycle of `clock`) of stereo audio in place.
void ob_fx_process(ObFX *fx, float *left, float *right, uint32_t frames, const ObClock *clock) OB_REALTIME;
float ob_fx_meter(const ObFX *fx, uint32_t meter);
// Any thread: clears all effect state at the start of the next process call.
void ob_fx_panic(ObFX *fx);
double ob_fx_tail_seconds(const ObFX *fx);
// Fixed latency of the limiter's look-ahead, in frames at the prepared sample rate.
uint32_t ob_fx_latency_frames(const ObFX *fx);
uint32_t ob_fx_param_count(void);
bool ob_fx_param_info(uint32_t id, ObParamInfo *info);

// ---------------------------------------------------------------------------
// Groove: synthesized house drums and a mono bass that follows the chord root.
// 16 steps per bar counted from the clock's play_beat. Layer on/off and pattern changes are
// adopted at the next bar line while the groove runs, at once while it is stopped.

enum {
  OB_GROOVE_LAYER_KICK = 0,
  OB_GROOVE_LAYER_CLAP,
  OB_GROOVE_LAYER_HATS,
  OB_GROOVE_LAYER_SHAKER,
  OB_GROOVE_LAYER_PERC,
  OB_GROOVE_LAYER_BASS,
  OB_GROOVE_LAYER_COUNT
};

enum {
  OB_GROOVE_KICK_ON = 0,    // layer on/off, in OB_GROOVE_LAYER_* order
  OB_GROOVE_CLAP_ON,
  OB_GROOVE_HATS_ON,
  OB_GROOVE_SHAKER_ON,
  OB_GROOVE_PERC_ON,
  OB_GROOVE_BASS_ON,
  OB_GROOVE_KICK_PATTERN,   // index into the layer's pattern table, same order
  OB_GROOVE_CLAP_PATTERN,
  OB_GROOVE_HATS_PATTERN,
  OB_GROOVE_SHAKER_PATTERN,
  OB_GROOVE_PERC_PATTERN,
  OB_GROOVE_BASS_PATTERN,
  OB_GROOVE_SWING,          // 0.5 straight ... 0.75; hats/shaker/perc fully, bass half, kick/clap straight
  OB_GROOVE_PUMP,           // dB the melodic bus ducks under each kick, 0 = off
  OB_GROOVE_KICK_TUNE,      // Hz the kick settles at
  OB_GROOVE_KICK_DECAY,     // seconds
  OB_GROOVE_BASS_CUTOFF,    // Hz
  OB_GROOVE_BASS_ENV,       // octaves of filter envelope
  OB_GROOVE_BASS_DECAY,     // seconds
  OB_GROOVE_DRUM_LEVEL,     // dB
  OB_GROOVE_BASS_LEVEL,     // dB
  OB_GROOVE_PARAM_COUNT
};

#define OB_GROOVE_STEPS 16

typedef struct ObGrooveState {
  uint32_t layers;                              // bit per layer: playing now (adopted)
  uint8_t patterns[OB_GROOVE_LAYER_COUNT];      // pattern playing now, per layer
  int32_t step;                                 // 0...15 while running, -1 while stopped
  uint32_t bar;                                 // bars since the run started (0-based)
} ObGrooveState;

typedef struct ObGroove ObGroove;

ObGroove *ob_groove_create(void);
void ob_groove_destroy(ObGroove *groove);
void ob_groove_prepare(ObGroove *groove, double sample_rate, uint32_t max_frames);
void ob_groove_reset(ObGroove *groove);
void ob_groove_set_param(ObGroove *groove, uint32_t id, float value) OB_REALTIME;
float ob_groove_get_param(const ObGroove *groove, uint32_t id);
uint32_t ob_groove_param_count(void);
bool ob_groove_param_info(uint32_t id, ObParamInfo *info);
// Renders one cycle of drums + bass into left/right (overwriting them) and `duck`: the gain
// (1 = none) for the melodic bus at each frame, dipping by OB_GROOVE_PUMP dB under each kick.
void ob_groove_render(ObGroove *groove, float *left, float *right, float *duck, uint32_t frames,
                      const ObClock *clock) OB_REALTIME;
void ob_groove_state(const ObGroove *groove, ObGrooveState *state);
uint32_t ob_groove_pattern_count(uint32_t layer);
const char *ob_groove_pattern_name(uint32_t layer, uint32_t index);
// Velocity (0 = rest) of each of a pattern's 16 steps, for the step display.
bool ob_groove_pattern_steps(uint32_t layer, uint32_t index, uint8_t steps[OB_GROOVE_STEPS]);

// ---------------------------------------------------------------------------
// Master: melodic bus (high-passed, trimmed and pumped while the groove runs) + groove bus
//         -> low-pass filter over the whole mix -> output gain -> look-ahead limiter -> clamp

enum {
  OB_MASTER_FILTER_CUTOFF = 0,  // Hz, log; 20 kHz = open
  OB_MASTER_FILTER_RESONANCE,
  OB_MASTER_PAD_HIGHPASS,       // Hz: the melodic bus is high-passed here while the groove runs
  OB_MASTER_PAD_TRIM,           // dB on the melodic bus while the groove runs
  OB_MASTER_OUTPUT_GAIN,        // dB
  OB_MASTER_PARAM_COUNT
};

enum {
  OB_MASTER_METER_PEAK_L = 0,   // linear, decaying peak
  OB_MASTER_METER_PEAK_R,
  OB_MASTER_METER_LIMITER_GR,   // dB of gain reduction, >= 0
  OB_MASTER_METER_SAFETY_TRIPS,
  OB_MASTER_METER_COUNT
};

typedef struct ObMaster ObMaster;

ObMaster *ob_master_create(void);
void ob_master_destroy(ObMaster *master);
void ob_master_prepare(ObMaster *master, double sample_rate, uint32_t max_frames);
void ob_master_reset(ObMaster *master);
void ob_master_set_param(ObMaster *master, uint32_t id, float value) OB_REALTIME;
float ob_master_get_param(const ObMaster *master, uint32_t id);
uint32_t ob_master_param_count(void);
bool ob_master_param_info(uint32_t id, ObParamInfo *info);
float ob_master_meter(const ObMaster *master, uint32_t meter);
// Any thread: how many frames late the melodic bus arrives (the FX look-ahead); the groove
// bus and its duck curve are delayed to match.
void ob_master_set_input_latency(ObMaster *master, uint32_t frames);
// Mixes one cycle: left/right hold the melodic bus on entry and the master output on return.
// The groove buffers may be NULL (no groove).
void ob_master_process(ObMaster *master, float *left, float *right, const float *groove_left,
                       const float *groove_right, const float *duck, uint32_t frames,
                       const ObClock *clock) OB_REALTIME;
// Latency the master adds (its limiter's look-ahead), in frames.
uint32_t ob_master_latency_frames(const ObMaster *master);

#ifdef __cplusplus
}
#endif

#endif
