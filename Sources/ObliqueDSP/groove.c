// Groove: synthesized melodic-house drums and a mono bass that follows the chord root.
//
// Timing is a pure function of the cycle's ObClock. Events sit on the absolute 16th grid
// (grid point m is beat m / 4; play_beat is an integer beat, so bar lines are grid points
// too) and fire at ob_clock_frame_at of their swung beat. Each event stream only remembers
// the index of its next grid point, so any cut of the timeline into blocks renders the same
// samples. Events sharing a frame run in a fixed order: stop, bar-line adoption, chord
// change, bass note-off, then kick, clap, hats, shaker, perc, bass.

#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#include "dsp_util.h"

#define P_INT OB_PARAM_INTEGER
#define P_LOG OB_PARAM_LOG

static const ObParamInfo kParams[OB_GROOVE_PARAM_COUNT] = {
  [OB_GROOVE_KICK_ON] = {"kickOn", "Kick", 0.0f, 1.0f, 1.0f, OB_UNIT_BOOL, P_INT},
  [OB_GROOVE_CLAP_ON] = {"clapOn", "Clap", 0.0f, 1.0f, 1.0f, OB_UNIT_BOOL, P_INT},
  [OB_GROOVE_HATS_ON] = {"hatsOn", "Hats", 0.0f, 1.0f, 1.0f, OB_UNIT_BOOL, P_INT},
  [OB_GROOVE_SHAKER_ON] = {"shakerOn", "Shaker", 0.0f, 1.0f, 0.0f, OB_UNIT_BOOL, P_INT},
  [OB_GROOVE_PERC_ON] = {"percOn", "Perc", 0.0f, 1.0f, 0.0f, OB_UNIT_BOOL, P_INT},
  [OB_GROOVE_BASS_ON] = {"bassOn", "Bass", 0.0f, 1.0f, 1.0f, OB_UNIT_BOOL, P_INT},
  [OB_GROOVE_KICK_PATTERN] = {"kickPattern", "Kick Pattern", 0.0f, 3.0f, 0.0f, OB_UNIT_INDEXED, P_INT},
  [OB_GROOVE_CLAP_PATTERN] = {"clapPattern", "Clap Pattern", 0.0f, 2.0f, 0.0f, OB_UNIT_INDEXED, P_INT},
  [OB_GROOVE_HATS_PATTERN] = {"hatsPattern", "Hats Pattern", 0.0f, 3.0f, 0.0f, OB_UNIT_INDEXED, P_INT},
  [OB_GROOVE_SHAKER_PATTERN] = {"shakerPattern", "Shaker Pattern", 0.0f, 1.0f, 0.0f, OB_UNIT_INDEXED, P_INT},
  [OB_GROOVE_PERC_PATTERN] = {"percPattern", "Perc Pattern", 0.0f, 2.0f, 0.0f, OB_UNIT_INDEXED, P_INT},
  [OB_GROOVE_BASS_PATTERN] = {"bassPattern", "Bass Pattern", 0.0f, 3.0f, 0.0f, OB_UNIT_INDEXED, P_INT},
  [OB_GROOVE_SWING] = {"swing", "Swing", 0.5f, 0.75f, 0.55f, OB_UNIT_GENERIC, 0},
  [OB_GROOVE_PUMP] = {"pump", "Pump", 0.0f, 12.0f, 8.0f, OB_UNIT_DB, 0},
  [OB_GROOVE_KICK_TUNE] = {"kickTune", "Kick Tune", 40.0f, 70.0f, 50.0f, OB_UNIT_HZ, 0},
  [OB_GROOVE_KICK_DECAY] = {"kickDecay", "Kick Decay", 0.15f, 0.8f, 0.36f, OB_UNIT_SECONDS, 0},
  [OB_GROOVE_BASS_CUTOFF] = {"bassCutoff", "Bass Cutoff", 60.0f, 2000.0f, 250.0f, OB_UNIT_HZ, P_LOG},
  [OB_GROOVE_BASS_ENV] = {"bassEnv", "Bass Envelope", 0.0f, 4.0f, 2.0f, OB_UNIT_GENERIC, 0},
  [OB_GROOVE_BASS_DECAY] = {"bassDecay", "Bass Decay", 0.05f, 1.5f, 0.15f, OB_UNIT_SECONDS, P_LOG},
  [OB_GROOVE_DRUM_LEVEL] = {"drumLevel", "Drum Level", -24.0f, 6.0f, 0.0f, OB_UNIT_DB, 0},
  [OB_GROOVE_BASS_LEVEL] = {"bassLevel", "Bass Level", -24.0f, 6.0f, 0.0f, OB_UNIT_DB, 0},
};

// ---------------------------------------------------------------------------
// Patterns (steps 0-based; the design review lists them 1-based)

enum { KICK = OB_GROOVE_LAYER_KICK, CLAP, HATS, SHAKER, PERC, BASS };
enum { BASS_ROOT = 0, BASS_FIFTH, BASS_OCTAVE, BASS_NEXT_ROOT, BASS_ROOT_OCTAVE_ODD_BAR };
enum { TOM_ROOT = 0, TOM_OCTAVE, TOM_FIFTH };
enum { BASS_PATTERN_LONG = 3 };
#define BASS_TIE 160  // a Long note: tied over bar lines while the pattern holds

typedef struct {
  const char *name;
  uint8_t a[OB_GROOVE_STEPS];  // velocity (perc: rim)
  uint8_t b[OB_GROOVE_STEPS];  // hats: 1 = open; perc: tom velocity; bass: interval
  uint8_t c[OB_GROOVE_STEPS];  // perc: tom interval; bass: length in tenths of a 16th
} Pattern;

#define X4(a, b, c, d) a, b, c, d, a, b, c, d, a, b, c, d, a, b, c, d

static const Pattern kKick[] = {
  {.name = "Four", .a = {120, 0, 0, 0, 120, 0, 0, 0, 120, 0, 0, 0, 120, 0, 0, 0}},
  {.name = "Four + ghost", .a = {120, 0, 0, 0, 120, 0, 0, 0, 120, 0, 0, 0, 120, 0, 70, 0}},
  {.name = "Half", .a = {120, 0, 0, 0, 0, 0, 0, 0, 120, 0, 0, 0, 0, 0, 0, 0}},
  {.name = "Fill", .a = {120, 0, 0, 0, 120, 0, 0, 0, 120, 0, 0, 0, 0, 0, 0, 0}},
};

static const Pattern kClap[] = {
  {.name = "2 & 4", .a = {0, 0, 0, 0, 110, 0, 0, 0, 0, 0, 0, 0, 110, 0, 0, 0}},
  {.name = "2 & 4 + ghost", .a = {0, 0, 0, 0, 110, 0, 0, 35, 0, 0, 0, 0, 110, 0, 0, 45}},
  {.name = "Roll-in", .a = {0, 0, 0, 0, 110, 0, 0, 0, 0, 0, 0, 0, 110, 50, 70, 90}},
};

static const Pattern kHats[] = {
  {.name = "Offbeat", .a = {X4(0, 0, 100, 0)}, .b = {X4(0, 0, 1, 0)}},
  {.name = "Offbeat + 16ths", .a = {X4(0, 55, 100, 75)}, .b = {X4(0, 0, 1, 0)}},
  {.name = "16ths", .a = {X4(40, 60, 95, 60)}},
  {.name = "Closed offbeat", .a = {X4(0, 0, 80, 0)}},
};

static const Pattern kShaker[] = {
  {.name = "16ths", .a = {X4(50, 35, 80, 45)}},
  {.name = "Offbeat", .a = {X4(0, 0, 85, 50)}},
};

#define RIM_STEPS {0, 0, 0, 80, 0, 0, 0, 0, 0, 70, 0, 0, 0, 85, 0, 0}
#define TOM_STEPS {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 90, 0, 70, 0, 60}
#define TOM_NOTES {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, TOM_OCTAVE, 0, TOM_FIFTH, 0, TOM_ROOT}

static const Pattern kPerc[] = {
  {.name = "Rim", .a = RIM_STEPS},
  {.name = "Tom", .b = TOM_STEPS, .c = TOM_NOTES},
  {.name = "Rim + tom", .a = RIM_STEPS, .b = TOM_STEPS, .c = TOM_NOTES},
};

static const Pattern kBass[] = {
  {.name = "Offbeat",
   .a = {X4(0, 0, 100, 0)},
   .b = {0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, BASS_ROOT_OCTAVE_ODD_BAR, 0},
   .c = {X4(0, 0, 15, 0)}},
  {.name = "Rolling",
   .a = {X4(0, 75, 110, 90)},
   .b = {0, 0, 0, 0, 0, 0, 0, BASS_FIFTH, 0, 0, 0, 0, 0, 0, 0, BASS_OCTAVE},
   .c = {X4(0, 7, 7, 7)}},
  {.name = "Syncopated",
   .a = {0, 0, 100, 0, 0, 100, 0, 100, 0, 0, 100, 0, 0, 100, 0, 100},
   .b = {0, 0, 0, 0, 0, 0, 0, BASS_OCTAVE, 0, 0, 0, 0, 0, BASS_FIFTH, 0, BASS_NEXT_ROOT},
   .c = {0, 0, 20, 0, 0, 10, 0, 10, 0, 0, 20, 0, 0, 10, 0, 10}},
  {.name = "Long", .a = {90}, .b = {BASS_ROOT}, .c = {BASS_TIE}},
};

#define COUNT_OF(a) ((uint32_t)(sizeof(a) / sizeof((a)[0])))

static const struct {
  const Pattern *patterns;
  uint32_t count;
} kLayers[OB_GROOVE_LAYER_COUNT] = {
  {kKick, COUNT_OF(kKick)}, {kClap, COUNT_OF(kClap)}, {kHats, COUNT_OF(kHats)},
  {kShaker, COUNT_OF(kShaker)}, {kPerc, COUNT_OF(kPerc)}, {kBass, COUNT_OF(kBass)},
};

// ---------------------------------------------------------------------------
// Sound constants. Levels: kick peaks at -6 dBFS at velocity 120 with both levels at 0 dB;
// the others are set relative to it (measured, see groove-render).

#define LOG2_10_OVER_20 0.16609640474436813f
#define ENV_FLOOR 1e-5f  // -100 dB: envelopes snap to silence here

#define KICK_SWEEP_HZ 150.0f
#define KICK_DRIVE 2.0f
#define KICK_CLICK 0.126f  // -18 dB
#define KICK_LEVEL 0.4555f

#define CLAP_TAIL 0.32f
#define CLAP_GRIT 1.2f  // soft clip on the unit-RMS band of noise: even claps, a little grit
#define CLAP_LEVEL 0.2134f
#define PLATE_FEEDBACK 0.3f
#define PLATE_WET 0.32f

#define HAT_NOISE 0.15f
#define HAT_CLOSED_LEVEL 0.496f
#define HAT_OPEN_LEVEL 0.579f

#define SHAKER_LEVEL 0.108f
#define RIM_HIGH 0.6f
#define RIM_LOW 0.4f
#define RIM_CLICK 0.5f
#define RIM_LEVEL 0.1666f
#define TOM_LEVEL 0.2016f

#define BASS_SUB 0.6f
#define BASS_SAW 0.33f
#define BASS_K 0.8f     // ladder feedback: resonance 0.2 of self-oscillation (4)
#define BASS_DRIVE 1.5f
#define BASS_LEVEL 0.2225f
#define BASS_LOW_NOTE 28.0f  // E1: roots sit in E1...D#2
#define TIE_OVERLAP 0.125    // beats a tied note overlaps the next bar line

// Equal-power pans scaled so the centre is unity.
#define PAN_GAINS(p) cosf(((p) + 1.0f) * 0.25f * OB_PI) * 1.41421356f, sinf(((p) + 1.0f) * 0.25f * OB_PI) * 1.41421356f
#define HATS_PAN 0.10f
#define SHAKER_PAN 0.25f
#define RIM_PAN (-0.20f)
#define TOM_PAN (-0.10f)

// Plate lines in tenths of a millisecond: two diffusers, the loop delay, left and right taps.
#define PLATE_LINES 5
static const uint32_t kPlateTenthMs[PLATE_LINES] = {31, 47, 173, 89, 113};
#define PLATE_CAP(tenths) ((tenths) * 192u / 10u + 2u)  // up to 192 kHz
#define PLATE_MEM (PLATE_CAP(31u) + PLATE_CAP(47u) + PLATE_CAP(173u) + PLATE_CAP(89u) + PLATE_CAP(113u))

static const float kHatHz[6] = {205.3f, 304.4f, 369.6f, 522.7f, 540.0f, 800.0f};

enum { SALT_KICK = 0x1u, SALT_CLAP = 0x2u, SALT_SHAKER = 0x3u, SALT_SHAKER_TIME = 0x4u, SALT_RIM = 0x5u };

// ---------------------------------------------------------------------------
// Building blocks

typedef struct {
  float k, a1, a2, a3;
} Svf;

typedef struct {
  float s1, s2;
} SvfState;

static Svf svf_make(float hz, float q, float fs) {
  float g = tanf(OB_PI * fminf(hz, 0.45f * fs) / fs);
  Svf s;
  s.k = 1.0f / q;
  s.a1 = 1.0f / (1.0f + g * (g + s.k));
  s.a2 = g * s.a1;
  s.a3 = g * s.a2;
  return s;
}

// Returns the band-pass (unity gain at the centre) and leaves the low-pass in *low.
static inline float svf_run(const Svf *f, SvfState *s, float x, float *low) {
  float v3 = x - s->s2;
  float v1 = f->a1 * s->s1 + f->a2 * v3;
  float v2 = s->s2 + f->a2 * s->s1 + f->a3 * v3;
  s->s1 = 2.0f * v1 - s->s1;
  s->s2 = 2.0f * v2 - s->s2;
  *low = v2;
  return v1;
}

static inline float svf_bp(const Svf *f, SvfState *s, float x) {
  float low;
  return f->k * svf_run(f, s, x, &low);
}

static inline float svf_hp(const Svf *f, SvfState *s, float x) {
  float low;
  float band = svf_run(f, s, x, &low);
  return x - f->k * band - low;
}

static inline float poly_blep(float t, float dt) {
  if (t < dt) {
    t /= dt;
    return t + t - t * t - 1.0f;
  }
  if (t > 1.0f - dt) {
    t = (t - 1.0f) / dt;
    return t * t + t + t + 1.0f;
  }
  return 0.0f;
}

static inline float vel_gain(uint8_t vel) {
  float v = (float)vel * (1.0f / 127.0f);
  return v * sqrtf(v);
}

static uint32_t mix64(uint64_t x) {
  x ^= x >> 33;
  x *= 0xff51afd7ed558ccdull;
  x ^= x >> 33;
  x *= 0xc4ceb9fe1a85ec53ull;
  x ^= x >> 33;
  uint32_t h = (uint32_t)x;
  return h ? h : 0x9E3779B9u;
}

// Every hit draws its randomness from its grid index, so it never depends on history.
static ObRng hit_rng(int64_t m, uint32_t salt) {
  ObRng r = {mix64((uint64_t)m * 0x9E3779B97F4A7C15ull + salt)};
  return r;
}

typedef struct {
  uint32_t off, len, pos;
} Line;

static inline float allpass(float *mem, Line *l, float g, float x) {
  float *buf = mem + l->off;
  float d = buf[l->pos];
  float v = x + g * d;
  buf[l->pos] = v;
  if (++l->pos >= l->len) l->pos = 0;
  return d - g * v;
}

static inline float delay(float *mem, Line *l, float x) {
  float *buf = mem + l->off;
  float d = buf[l->pos];
  buf[l->pos] = x;
  if (++l->pos >= l->len) l->pos = 0;
  return d;
}

// ---------------------------------------------------------------------------
// Voices

typedef struct {
  bool active, fading;
  uint32_t n;
  float phase, sweep, f_end, env, decay, gain, fade;
  ObRng rng;
  SvfState click;
} KickVoice;

typedef struct {
  bool active;
  uint32_t n, t2, t3;
  float tail, gain;
  ObRng rng;
} ClapVoice;

typedef struct {
  bool closed_on, open_on, choking;
  float phase[6];
  float closed_env, closed_gain, open_env, open_gain, open_fade;
  ObRng rng;
  SvfState bp, hp;
} Hats;

typedef struct {
  bool on;
  uint32_t n;
  float env, start, peak;
  ObRng rng;
  SvfState bp, hp;
} Shaker;

typedef struct {
  bool on;
  uint32_t n;
  float p1, p2, env, gain;
  ObRng rng;
  SvfState hp;
} Rim;

typedef struct {
  bool on;
  uint32_t n;
  float phase, inc, note, env, gain;
} Tom;

typedef struct {
  bool active, gate, tie, gliding;
  uint8_t kind;
  double end;  // beat the gate closes
  float pitch, target, glide_step, hz;
  float phase, amp, vel, fenv;
  float s[4];
} Bass;

enum { STREAM_BAR = 0, STREAM_FIRST_LAYER = 1, STREAM_COUNT = 1 + OB_GROOVE_LAYER_COUNT };

struct ObGroove {
  _Atomic float params[OB_GROOVE_PARAM_COUNT];
  _Atomic uint32_t pub_layers;
  _Atomic uint32_t pub_patterns;
  _Atomic int32_t pub_step;
  _Atomic uint32_t pub_bar;

  float fs, inv_fs;

  Svf kick_click_hp, kick_hp, clap_bp, clap_hp, hat_bp, hat_hp, shaker_bp, shaker_hp, rim_click_hp;
  uint32_t kick_attack_n, kick_hold_end, kick_click_n, tail_n;
  float kick_attack_inv, kick_click_inv, kick_sweep_coef, kick_fade_step, kick_norm;
  uint32_t clap_burst_n, clap_hold_n, plate_tail_n;
  float clap_burst_inv, clap_tail_coef, clap_norm, plate_damp_coef;
  float hat_dt[6], hat_closed_coef, hat_open_coef, hat_choke_step;
  uint32_t shaker_attack_n;
  float shaker_attack_inv, shaker_coef;
  uint32_t rim_click_n, tom_fall_n;
  float rim_click_inv, rim_coef, rim_inc1, rim_inc2, tom_fall_inv, tom_coef;
  float bass_attack_step, bass_release_coef, bass_glide_n, bass_norm;
  float bduck_attack_step;
  uint32_t bduck_hold_n;
  float shape_release, gain_coef;
  float pan_hats[2], pan_shaker[2], pan_rim[2], pan_tom[2];
  Line plate_line[PLATE_LINES];
  uint32_t plate_used;

  bool synced;
  int64_t next_m[STREAM_COUNT];
  bool on[OB_GROOVE_LAYER_COUNT];
  uint8_t pattern[OB_GROOVE_LAYER_COUNT];
  int64_t adopted_bar;  // bar of the last bar-line adoption in this run, -1 when adopted at once
  double stop_done;     // stop_beat whose stop has been handled (NAN: none)
  bool chord_silent;
  uint8_t chord_root, chord_fifth, last_root, last_fifth;
  uint32_t bar_shown;

  KickVoice kick[2];
  SvfState kick_hp_s;
  bool kick_bus;
  uint32_t kick_tail;

  ClapVoice clap;
  SvfState clap_bp_s, clap_hp_s;
  bool plate_on;
  uint32_t plate_tail;
  float plate_damp;

  Hats hats;
  Shaker shaker;
  Rim rim;
  Tom tom;
  Bass bass;

  int bduck_stage;  // 0 idle, 1 attack, 2 hold, 3 release
  float bduck;
  uint32_t bduck_hold;

  bool pump_kick;      // a kick's dip is still running
  double pump_since;   // beats since the frame that kick started on
  double pump_next;    // beat of the next kick due (INFINITY: none)
  float pump_shape, pump_fade;

  float drum_gain, bass_gain, pump_db, bass_lc;  // smoothed: levels, pump depth, log2 cutoff
  bool smooth_snap;

  float plate_mem[PLATE_MEM];
};

// Everything a render call derives from its clock and the parameters.
typedef struct {
  double bpf, bps, ms, swing;
  float pump_db, fade_step, bduck_release;
  float kick_tune, kick_decay;
  float bass_lc, bass_env, bass_fenv_coef;
  float drum_gain, bass_gain;
  bool on[OB_GROOVE_LAYER_COUNT];
  uint8_t pattern[OB_GROOVE_LAYER_COUNT];
} Cycle;

// ---------------------------------------------------------------------------
// Parameters and tables

uint32_t ob_groove_param_count(void) { return OB_GROOVE_PARAM_COUNT; }

bool ob_groove_param_info(uint32_t id, ObParamInfo *info) {
  if (id >= OB_GROOVE_PARAM_COUNT || !info) return false;
  *info = kParams[id];
  return true;
}

void ob_groove_set_param(ObGroove *groove, uint32_t id, float value) OB_REALTIME {
  if (!groove || id >= OB_GROOVE_PARAM_COUNT || !isfinite(value)) return;
  const ObParamInfo *info = &kParams[id];
  value = ob_clampf(value, info->min, info->max);
  if (info->flags & OB_PARAM_INTEGER) value = roundf(value);
  atomic_store_explicit(&groove->params[id], value, memory_order_relaxed);
}

float ob_groove_get_param(const ObGroove *groove, uint32_t id) {
  if (!groove || id >= OB_GROOVE_PARAM_COUNT) return 0.0f;
  return atomic_load_explicit((_Atomic float *)&groove->params[id], memory_order_relaxed);
}

uint32_t ob_groove_pattern_count(uint32_t layer) {
  return layer < OB_GROOVE_LAYER_COUNT ? kLayers[layer].count : 0;
}

const char *ob_groove_pattern_name(uint32_t layer, uint32_t index) {
  if (layer >= OB_GROOVE_LAYER_COUNT || index >= kLayers[layer].count) return NULL;
  return kLayers[layer].patterns[index].name;
}

bool ob_groove_pattern_steps(uint32_t layer, uint32_t index, uint8_t steps[OB_GROOVE_STEPS]) {
  if (layer >= OB_GROOVE_LAYER_COUNT || index >= kLayers[layer].count || !steps) return false;
  const Pattern *p = &kLayers[layer].patterns[index];
  for (int i = 0; i < OB_GROOVE_STEPS; i++) {
    uint8_t v = p->a[i];
    if (layer == PERC && p->b[i] > v) v = p->b[i];
    steps[i] = v;
  }
  return true;
}

static void publish(ObGroove *g, int32_t step) {
  uint32_t layers = 0, patterns = 0;
  for (uint32_t l = 0; l < OB_GROOVE_LAYER_COUNT; l++) {
    if (g->on[l]) layers |= 1u << l;
    patterns |= (uint32_t)(g->pattern[l] & 0xF) << (4 * l);
  }
  atomic_store_explicit(&g->pub_layers, layers, memory_order_relaxed);
  atomic_store_explicit(&g->pub_patterns, patterns, memory_order_relaxed);
  atomic_store_explicit(&g->pub_step, step, memory_order_relaxed);
  atomic_store_explicit(&g->pub_bar, g->bar_shown, memory_order_relaxed);
}

void ob_groove_state(const ObGroove *groove, ObGrooveState *state) {
  if (!state) return;
  memset(state, 0, sizeof *state);
  state->step = -1;
  if (!groove) return;
  ObGroove *g = (ObGroove *)groove;
  state->layers = atomic_load_explicit(&g->pub_layers, memory_order_relaxed);
  uint32_t patterns = atomic_load_explicit(&g->pub_patterns, memory_order_relaxed);
  for (uint32_t l = 0; l < OB_GROOVE_LAYER_COUNT; l++) state->patterns[l] = (uint8_t)((patterns >> (4 * l)) & 0xF);
  state->step = atomic_load_explicit(&g->pub_step, memory_order_relaxed);
  state->bar = atomic_load_explicit(&g->pub_bar, memory_order_relaxed);
}

// ---------------------------------------------------------------------------
// Lifecycle

static float t60_coef(float seconds, float fs) { return expf(-6.9077553f / (seconds * fs)); }

static uint32_t to_samples(float seconds, float fs) {
  float n = seconds * fs + 0.5f;
  return n < 1.0f ? 1u : (uint32_t)n;
}

ObGroove *ob_groove_create(void) {
  ObGroove *g = (ObGroove *)calloc(1, sizeof(ObGroove));
  if (!g) return NULL;
  ob_sine_table_init();
  for (uint32_t i = 0; i < OB_GROOVE_PARAM_COUNT; i++) atomic_init(&g->params[i], kParams[i].def);
  atomic_init(&g->pub_layers, 0u);
  atomic_init(&g->pub_patterns, 0u);
  atomic_init(&g->pub_step, -1);
  atomic_init(&g->pub_bar, 0u);
  ob_groove_prepare(g, 48000.0, 4096);
  return g;
}

void ob_groove_destroy(ObGroove *groove) { free(groove); }

void ob_groove_prepare(ObGroove *g, double sample_rate, uint32_t max_frames) {
  if (!g) return;
  float fs = sample_rate >= 8000.0 && sample_rate <= 768000.0 ? (float)sample_rate : 48000.0f;
  (void)max_frames;  // rendering needs no scratch buffers
  g->fs = fs;
  g->inv_fs = 1.0f / fs;

  g->kick_click_hp = svf_make(2000.0f, 0.7071f, fs);
  g->kick_hp = svf_make(28.0f, 0.7071f, fs);
  g->clap_bp = svf_make(1200.0f, 1.2f, fs);
  g->clap_hp = svf_make(350.0f, 0.7071f, fs);
  g->hat_bp = svf_make(9000.0f, 1.2f, fs);
  g->hat_hp = svf_make(7000.0f, 0.7071f, fs);
  g->shaker_bp = svf_make(6000.0f, 1.2f, fs);
  g->shaker_hp = svf_make(3000.0f, 0.7071f, fs);
  g->rim_click_hp = svf_make(3000.0f, 0.7071f, fs);

  g->kick_attack_n = to_samples(0.0005f, fs);
  g->kick_attack_inv = 1.0f / (float)g->kick_attack_n;
  g->kick_hold_end = g->kick_attack_n + to_samples(0.015f, fs);
  g->kick_click_n = to_samples(0.003f, fs);
  g->kick_click_inv = 1.0f / (float)g->kick_click_n;
  g->kick_sweep_coef = expf(-1.0f / (0.030f * fs));
  g->kick_fade_step = 1.0f / (0.002f * fs);
  g->kick_norm = 1.0f / tanhf(KICK_DRIVE);
  g->tail_n = to_samples(0.1f, fs);

  g->clap_hold_n = to_samples(0.0008f, fs);
  g->clap_burst_n = to_samples(0.004f, fs);
  g->clap_burst_inv = 1.0f / (float)(g->clap_burst_n - g->clap_hold_n);
  g->clap_tail_coef = t60_coef(0.2f, fs);
  // RMS of uniform noise through the unity-peak band-pass: variance 1/3 over (pi/2)(fc/Q) Hz of fs/2.
  g->clap_norm = 1.0f / sqrtf((1.0f / 3.0f) * (0.5f * OB_PI * 1200.0f / 1.2f) / (0.5f * fs));
  g->plate_damp_coef = 1.0f - expf(-OB_TWO_PI * fminf(6000.0f, 0.45f * fs) / fs);
  g->plate_tail_n = to_samples(0.4f, fs);
  uint32_t off = 0;
  for (int i = 0; i < PLATE_LINES; i++) {
    uint32_t cap = PLATE_CAP(kPlateTenthMs[i]);
    uint32_t len = to_samples((float)kPlateTenthMs[i] * 0.0001f, fs);
    g->plate_line[i] = (Line){off, len < cap ? len : cap, 0};
    off += cap;
  }
  g->plate_used = off;

  for (int k = 0; k < 6; k++) g->hat_dt[k] = kHatHz[k] / fs;
  g->hat_closed_coef = t60_coef(0.05f, fs);
  g->hat_open_coef = t60_coef(0.3f, fs);
  g->hat_choke_step = 1.0f / (0.004f * fs);

  g->shaker_attack_n = to_samples(0.010f, fs);
  g->shaker_attack_inv = 1.0f / (float)g->shaker_attack_n;
  g->shaker_coef = t60_coef(0.06f, fs);

  g->rim_click_n = to_samples(0.001f, fs);
  g->rim_click_inv = 1.0f / (float)g->rim_click_n;
  g->rim_coef = t60_coef(0.02f, fs);
  g->rim_inc1 = 1700.0f / fs;
  g->rim_inc2 = 500.0f / fs;
  g->tom_fall_n = to_samples(0.02f, fs);
  g->tom_fall_inv = 1.0f / (float)g->tom_fall_n;
  g->tom_coef = t60_coef(0.12f, fs);

  g->bass_attack_step = 1.0f / (0.003f * fs);
  g->bass_release_coef = t60_coef(0.04f, fs);
  g->bass_glide_n = 0.04f * fs;
  g->bass_norm = 1.0f / tanhf(BASS_DRIVE);
  g->bduck_attack_step = 1.0f / (0.001f * fs);
  g->bduck_hold_n = to_samples(0.06f, fs);

  g->shape_release = 1.0f / (0.002f * fs);
  g->gain_coef = 1.0f - expf(-1.0f / (0.01f * fs));

  float pans[4][2] = {{PAN_GAINS(HATS_PAN)}, {PAN_GAINS(SHAKER_PAN)}, {PAN_GAINS(RIM_PAN)}, {PAN_GAINS(TOM_PAN)}};
  memcpy(g->pan_hats, pans[0], sizeof pans[0]);
  memcpy(g->pan_shaker, pans[1], sizeof pans[1]);
  memcpy(g->pan_rim, pans[2], sizeof pans[2]);
  memcpy(g->pan_tom, pans[3], sizeof pans[3]);

  ob_groove_reset(g);
}

static uint8_t pattern_index(uint32_t layer, float value) {
  int i = (int)value;
  int max = (int)kLayers[layer].count - 1;
  return (uint8_t)(i < 0 ? 0 : (i > max ? max : i));
}

void ob_groove_reset(ObGroove *g) {
  if (!g) return;
  g->synced = false;
  for (uint32_t l = 0; l < OB_GROOVE_LAYER_COUNT; l++) {
    g->on[l] = ob_groove_get_param(g, OB_GROOVE_KICK_ON + l) >= 0.5f;
    g->pattern[l] = pattern_index(l, ob_groove_get_param(g, OB_GROOVE_KICK_PATTERN + l));
  }
  g->adopted_bar = -1;
  g->stop_done = NAN;
  g->chord_silent = true;
  g->chord_root = g->last_root = 0;
  g->chord_fifth = g->last_fifth = 7;
  g->bar_shown = 0;

  g->kick[0] = g->kick[1] = (KickVoice){0};
  g->kick_hp_s = (SvfState){0};
  g->kick_bus = false;
  g->kick_tail = 0;
  g->clap = (ClapVoice){0};
  g->clap_bp_s = g->clap_hp_s = (SvfState){0};
  g->plate_on = false;
  g->plate_tail = 0;
  g->plate_damp = 0.0f;
  memset(g->plate_mem, 0, sizeof g->plate_mem);
  for (int i = 0; i < PLATE_LINES; i++) g->plate_line[i].pos = 0;
  g->hats = (Hats){0};
  g->hats.rng.state = 0x2545F491u;
  g->shaker = (Shaker){0};
  g->rim = (Rim){0};
  g->tom = (Tom){0};
  g->bass = (Bass){0};
  g->bduck_stage = 0;
  g->bduck = 0.0f;
  g->bduck_hold = 0;

  g->pump_kick = false;
  g->pump_since = 0.0;
  g->pump_next = INFINITY;
  g->pump_shape = 0.0f;
  g->pump_fade = 0.0f;
  g->smooth_snap = true;
  publish(g, -1);
}

// ---------------------------------------------------------------------------
// Triggers

static void kick_trigger(ObGroove *g, const Cycle *cy, int64_t m, uint8_t vel) {
  int slot = -1;
  for (int v = 0; v < 2; v++) {
    KickVoice *k = &g->kick[v];
    if (!k->active) {
      if (slot < 0) slot = v;
    } else if (!k->fading) {
      k->fading = true;
      k->fade = 1.0f;
    }
  }
  if (slot < 0) slot = g->kick[0].fade <= g->kick[1].fade ? 0 : 1;
  KickVoice *k = &g->kick[slot];
  *k = (KickVoice){0};
  k->active = true;
  k->sweep = 1.0f;
  k->env = 1.0f;
  k->f_end = cy->kick_tune;
  k->decay = t60_coef(cy->kick_decay, g->fs);
  k->gain = KICK_LEVEL * vel_gain(vel);
  k->fade = 1.0f;
  k->rng = hit_rng(m, SALT_KICK);
  g->kick_bus = true;
  g->kick_tail = 0;
}

static void clap_trigger(ObGroove *g, int64_t m, uint8_t vel) {
  ClapVoice *v = &g->clap;
  ObRng r = hit_rng(m, SALT_CLAP);
  float j2 = ob_rng_bipolar(&r) * 0.0015f;
  float j3 = ob_rng_bipolar(&r) * 0.0015f;
  v->active = true;
  v->n = 0;
  v->t2 = to_samples(0.011f + j2, g->fs);
  v->t3 = to_samples(0.022f + j3, g->fs);
  v->tail = CLAP_TAIL;
  v->gain = CLAP_LEVEL * vel_gain(vel);
  v->rng = r;
  g->plate_on = true;
  g->plate_tail = 0;
}

static void hats_trigger(ObGroove *g, uint8_t vel, bool open) {
  Hats *h = &g->hats;
  if (open) {
    h->open_on = true;
    h->choking = false;
    h->open_env = 1.0f;
    h->open_fade = 1.0f;
    h->open_gain = HAT_OPEN_LEVEL * vel_gain(vel);
  } else {
    h->closed_on = true;
    h->closed_env = 1.0f;
    h->closed_gain = HAT_CLOSED_LEVEL * vel_gain(vel);
    if (h->open_on && !h->choking) h->choking = true;
  }
}

static void shaker_trigger(ObGroove *g, int64_t m, uint8_t vel) {
  Shaker *s = &g->shaker;
  ObRng r = hit_rng(m, SALT_SHAKER);
  float human = 1.0f + 0.08f * ob_rng_bipolar(&r);
  s->start = s->on ? s->env : 0.0f;
  s->peak = SHAKER_LEVEL * vel_gain(vel) * human;
  s->n = 0;
  s->on = true;
  s->rng = r;
}

static void rim_trigger(ObGroove *g, int64_t m, uint8_t vel) {
  Rim *r = &g->rim;
  r->on = true;
  r->n = 0;
  r->p1 = r->p2 = 0.0f;
  r->env = 1.0f;
  r->gain = RIM_LEVEL * vel_gain(vel);
  r->rng = hit_rng(m, SALT_RIM);
}

static void tom_trigger(ObGroove *g, const ObChord *chord, uint8_t vel, uint8_t interval) {
  uint8_t root = g->last_root, fifth = g->last_fifth;
  if (chord->tone_count > 0) {
    root = chord->root % 12;
    fifth = chord->fifth % 12;
  }
  float note = 48.0f + (float)root;
  if (interval == TOM_OCTAVE) note += 12.0f;
  else if (interval == TOM_FIFTH) note += (float)((fifth + 12 - root) % 12);
  Tom *t = &g->tom;
  t->on = true;
  t->n = 0;
  t->phase = 0.0f;
  t->note = note;
  t->env = 1.0f;
  t->gain = TOM_LEVEL * vel_gain(vel);
}

static void bduck_trigger(ObGroove *g) { g->bduck_stage = 1; }

static float bass_pitch(uint8_t kind, uint8_t root, uint8_t fifth) {
  float note = BASS_LOW_NOTE + (float)((root + 8) % 12);
  if (kind == BASS_FIFTH) note += (float)((fifth + 12 - root) % 12);
  else if (kind == BASS_OCTAVE) note += 12.0f;
  return note;
}

static void bass_glide(ObGroove *g, float note) {
  Bass *b = &g->bass;
  if (note == b->target) return;
  b->target = note;
  b->glide_step = (note - b->pitch) / g->bass_glide_n;
  b->gliding = true;
}

static void bass_note(ObGroove *g, float note, uint8_t kind, double end, uint8_t vel, bool tie) {
  Bass *b = &g->bass;
  if (b->gate) {
    bass_glide(g, note);
  } else {
    if (!b->active) {
      b->phase = 0.0f;
      b->amp = 0.0f;
      b->s[0] = b->s[1] = b->s[2] = b->s[3] = 0.0f;
    }
    b->pitch = b->target = note;
    b->gliding = false;
    b->hz = ob_note_hz(note);
    b->fenv = 1.0f;
    b->vel = vel_gain(vel);
    b->active = b->gate = true;
  }
  b->kind = kind;
  b->end = end;
  b->tie = tie;
}

static int64_t grid_base(const ObClock *c) { return (int64_t)floor(c->play_beat * 4.0 + 0.5); }

static void bass_step(ObGroove *g, const ObClock *c, const Pattern *p, int step, int64_t bar, double at,
                      uint32_t pos) {
  const ObChord *chord = ob_clock_chord_at(c, pos);
  if (chord->tone_count == 0) return;
  uint8_t kind = p->b[step];
  uint8_t root = chord->root % 12, fifth = chord->fifth % 12;
  if (kind == BASS_ROOT_OCTAVE_ODD_BAR) kind = (bar & 1) ? BASS_OCTAVE : BASS_ROOT;
  if (kind == BASS_NEXT_ROOT) {
    double bar_line = c->play_beat + 4.0 * (double)(bar + 1);
    if (c->has_next && c->next.tone_count > 0 && c->next_beat >= at - 1e-9 && c->next_beat <= bar_line + 1e-3) {
      root = c->next.root % 12;
      fifth = c->next.fifth % 12;
    }
    kind = BASS_ROOT;
  }
  bool tie = p->c[step] >= BASS_TIE;
  double end = at + (tie ? 4.0 + TIE_OVERLAP : 0.025 * (double)p->c[step]);
  bass_note(g, bass_pitch(kind, root, fifth), kind, end, p->a[step], tie);
}

static void adopt(ObGroove *g, const Cycle *cy) {
  for (uint32_t l = 0; l < OB_GROOVE_LAYER_COUNT; l++) {
    g->on[l] = cy->on[l];
    g->pattern[l] = cy->pattern[l];
  }
  Bass *b = &g->bass;
  if (b->gate && (!g->on[BASS] || (b->tie && g->pattern[BASS] != BASS_PATTERN_LONG))) b->gate = false;
}

static void chord_seen(ObGroove *g, const ObClock *c, const ObChord *chord, uint32_t pos) {
  bool silent = chord->tone_count == 0;
  uint8_t root = chord->root % 12, fifth = chord->fifth % 12;
  if (silent == g->chord_silent && (silent || (root == g->chord_root && fifth == g->chord_fifth))) return;
  g->chord_silent = silent;
  g->chord_root = root;
  g->chord_fifth = fifth;
  Bass *b = &g->bass;
  if (silent) {
    b->gate = false;
    return;
  }
  g->last_root = root;
  g->last_fifth = fifth;
  if (b->gate) {
    bass_glide(g, bass_pitch(b->kind, root, fifth));
    return;
  }
  // A held Long bass comes back in with a chord that follows a silence.
  double beat = ob_clock_beat_at(c, (double)pos);
  if (ob_clock_running_at(c, beat) && g->on[BASS] && g->pattern[BASS] == BASS_PATTERN_LONG) {
    double next_bar = c->play_beat + 4.0 * (floor((beat - c->play_beat) * 0.25) + 1.0);
    bass_note(g, bass_pitch(BASS_ROOT, root, fifth), BASS_ROOT, next_bar + TIE_OVERLAP, kBass[BASS_PATTERN_LONG].a[0],
              true);
  }
}

// ---------------------------------------------------------------------------
// Event streams

static double shaker_offset(int64_t m) {
  ObRng r = hit_rng(m, SALT_SHAKER_TIME);
  double t = 0.003 * (double)ob_rng_bipolar(&r);
  return (m & 3) == 0 ? fabs(t) : t;  // never ahead of a beat (or bar line)
}

static double stream_beat(const Cycle *cy, int s, int64_t m) {
  double beat = (double)m * 0.25;
  int layer = s - STREAM_FIRST_LAYER;
  if (m & 1) {
    if (layer == HATS || layer == SHAKER || layer == PERC) beat += cy->swing;
    else if (layer == BASS) beat += 0.5 * cy->swing;
  }
  if (layer == SHAKER) beat += shaker_offset(m) * cy->bps;
  return beat;
}

static void fire(ObGroove *g, const ObClock *c, const Cycle *cy, int s, int64_t m, double at, uint32_t pos) {
  if (!ob_clock_running_at(c, (double)m * 0.25)) return;
  int64_t rel = m - grid_base(c);
  if (rel < 0) return;
  int step = (int)(rel & 15);
  int64_t bar = rel >> 4;
  if (s == STREAM_BAR) {
    if (step == 0) {
      adopt(g, cy);
      g->adopted_bar = bar;
    }
    return;
  }
  int layer = s - STREAM_FIRST_LAYER;
  if (!g->on[layer]) return;
  const Pattern *p = &kLayers[layer].patterns[g->pattern[layer]];
  uint8_t vel = p->a[step];
  switch (layer) {
    case KICK:
      if (vel) {
        kick_trigger(g, cy, m, vel);
        g->pump_kick = true;
        g->pump_since = 0.0;
        bduck_trigger(g);
      }
      break;
    case CLAP:
      if (vel) clap_trigger(g, m, vel);
      break;
    case HATS:
      if (vel) hats_trigger(g, vel, p->b[step] != 0);
      break;
    case SHAKER:
      if (vel) shaker_trigger(g, m, vel);
      break;
    case PERC:
      if (vel) rim_trigger(g, m, vel);
      if (p->b[step]) tom_trigger(g, ob_clock_chord_at(c, pos), p->b[step], p->c[step]);
      break;
    case BASS:
      if (vel) bass_step(g, c, p, step, bar, at, pos);
      break;
  }
}

static void drain(ObGroove *g, const ObClock *c, const Cycle *cy, int s, uint32_t pos) {
  for (;;) {
    int64_t m = g->next_m[s];
    double at = stream_beat(cy, s, m);
    if (ob_clock_frame_at(c, at) > pos) return;
    g->next_m[s] = m + 1;
    fire(g, c, cy, s, m, at, pos);
  }
}

static void sync_streams(ObGroove *g, const ObClock *c, const Cycle *cy) {
  int64_t first = (int64_t)floor(c->beat * 4.0) - 1;
  for (int s = 0; s < STREAM_COUNT; s++) {
    int64_t m = first;
    while (stream_beat(cy, s, m) < c->beat) m++;
    g->next_m[s] = m;
  }
  g->synced = true;
}

// Events more than a 16th overdue mean the beat jumped forward: skip them.
static void skip_overdue(ObGroove *g, const ObClock *c, const Cycle *cy) {
  double late = c->beat - 0.25;
  for (int s = 0; s < STREAM_COUNT; s++) {
    if (stream_beat(cy, s, g->next_m[s]) >= late) continue;
    int64_t m = (int64_t)floor(late * 4.0) - 1;
    if (m < g->next_m[s]) m = g->next_m[s];
    while (stream_beat(cy, s, m) < late) m++;
    g->next_m[s] = m;
  }
}

// The next kick the schedule will play: the adopted bar from the adopted state, later bars
// from the settings they will adopt.
static double predict_kick(const ObGroove *g, const ObClock *c, const Cycle *cy) {
  if (!isfinite(c->play_beat)) return INFINITY;
  int64_t base = grid_base(c);
  int64_t m = g->next_m[STREAM_FIRST_LAYER + KICK];
  for (int i = 0; i < 24; i++, m++) {
    double beat = (double)m * 0.25;
    if (beat >= c->stop_beat) return INFINITY;
    if (beat < c->play_beat) continue;
    int64_t rel = m - base;
    bool adopted = (rel >> 4) <= g->adopted_bar;
    bool on = adopted ? g->on[KICK] : cy->on[KICK];
    uint8_t pattern = adopted ? g->pattern[KICK] : cy->pattern[KICK];
    if (on && kKick[pattern].a[rel & 15]) return beat;
  }
  return INFINITY;
}

// Per render call: the first-frame work has been done / the queued chord has taken over.
typedef struct {
  bool started, next_done;
} Call;

static void events(ObGroove *g, const ObClock *c, const Cycle *cy, uint32_t pos, Call *call) {
  if (isfinite(c->stop_beat) && c->stop_beat != g->stop_done && ob_clock_frame_at(c, c->stop_beat) <= pos) {
    g->stop_done = c->stop_beat;
    g->bass.gate = false;
    adopt(g, cy);
    g->adopted_bar = -1;
  }
  bool first = !call->started;
  call->started = true;
  if (first && !ob_clock_running_at(c, c->beat)) {
    adopt(g, cy);
    g->adopted_bar = -1;
  }
  drain(g, c, cy, STREAM_BAR, pos);
  if (first) chord_seen(g, c, &c->chord, 0);
  if (c->has_next && !call->next_done && ob_clock_change_frame(c) <= pos) {
    call->next_done = true;
    chord_seen(g, c, &c->next, pos);
  }
  if (g->bass.gate && ob_clock_frame_at(c, g->bass.end) <= pos) g->bass.gate = false;
  for (int s = STREAM_FIRST_LAYER; s < STREAM_COUNT; s++) drain(g, c, cy, s, pos);
}

static uint32_t next_event(const ObGroove *g, const ObClock *c, const Cycle *cy, uint32_t limit, bool next_done) {
  uint32_t f = limit;
  for (int s = 0; s < STREAM_COUNT; s++) {
    uint32_t e = ob_clock_frame_at(c, stream_beat(cy, s, g->next_m[s]));
    if (e < f) f = e;
  }
  if (isfinite(c->stop_beat) && c->stop_beat != g->stop_done) {
    uint32_t e = ob_clock_frame_at(c, c->stop_beat);
    if (e < f) f = e;
  }
  if (c->has_next && !next_done) {
    uint32_t e = ob_clock_change_frame(c);
    if (e < f) f = e;
  }
  if (g->bass.gate) {
    uint32_t e = ob_clock_frame_at(c, g->bass.end);
    if (e < f) f = e;
  }
  return f;
}

// ---------------------------------------------------------------------------
// Per-sample voices

static inline float kick_voice(ObGroove *g, KickVoice *k) {
  uint32_t n = k->n++;
  float env;
  if (n < g->kick_attack_n) env = (float)n * g->kick_attack_inv;
  else if (n < g->kick_hold_end) env = 1.0f;
  else env = (k->env *= k->decay);
  float x = ob_sine(k->phase) * env;
  k->phase += (k->f_end + KICK_SWEEP_HZ * k->sweep) * g->inv_fs;
  if (k->phase >= 1.0f) k->phase -= 1.0f;
  k->sweep *= g->kick_sweep_coef;
  if (n < g->kick_click_n) {
    float u = 1.0f - (float)n * g->kick_click_inv;
    x += svf_hp(&g->kick_click_hp, &k->click, ob_rng_bipolar(&k->rng)) * (u * u * KICK_CLICK);
  }
  float y = tanhf(KICK_DRIVE * x) * (k->gain * g->kick_norm);
  if (k->fading) {
    y *= k->fade;
    k->fade -= g->kick_fade_step;
    if (k->fade <= 0.0f) k->active = false;
  }
  if (n >= g->kick_hold_end && k->env < ENV_FLOOR) k->active = false;
  return y;
}

static inline float kick_tick(ObGroove *g) {
  float x = 0.0f;
  bool any = false;
  for (int v = 0; v < 2; v++) {
    if (g->kick[v].active) {
      any = true;
      x += kick_voice(g, &g->kick[v]);
    }
  }
  float y = svf_hp(&g->kick_hp, &g->kick_hp_s, x);
  if (any) {
    g->kick_tail = 0;
  } else if (++g->kick_tail >= g->tail_n) {
    g->kick_hp_s = (SvfState){0};
    g->kick_bus = false;
    return 0.0f;
  }
  return y;
}

static inline float clap_env(const ObGroove *g, ClapVoice *v) {
  uint32_t n = v->n++;
  const uint32_t starts[3] = {0, v->t2, v->t3};
  float e = 0.0f;
  for (int k = 0; k < 3; k++) {
    uint32_t t = n - starts[k];
    if (n >= starts[k] && t < g->clap_burst_n) {
      float u = t < g->clap_hold_n ? 1.0f : 1.0f - (float)(t - g->clap_hold_n) * g->clap_burst_inv;
      if (u * u > e) e = u * u;
    }
  }
  if (n >= v->t3) {
    if (v->tail > e) e = v->tail;
    v->tail *= g->clap_tail_coef;
    if (v->tail < ENV_FLOOR && n - v->t3 >= g->clap_burst_n) v->active = false;
  }
  return e;
}

static inline void plate_clear(ObGroove *g) {
  memset(g->plate_mem, 0, g->plate_used * sizeof(float));
  for (int i = 0; i < PLATE_LINES; i++) g->plate_line[i].pos = 0;
  g->plate_damp = 0.0f;
  g->plate_on = false;
}

// Dry clap (centred) plus the stereo plate in *wl / *wr.
static inline float clap_tick(ObGroove *g, float *wl, float *wr) {
  float dry = 0.0f;
  ClapVoice *v = &g->clap;
  if (v->active) {
    float s = svf_bp(&g->clap_bp, &g->clap_bp_s, ob_rng_bipolar(&v->rng)) * g->clap_norm;
    s = svf_hp(&g->clap_hp, &g->clap_hp_s, tanhf(CLAP_GRIT * s));
    dry = s * clap_env(g, v) * v->gain;
    g->plate_tail = 0;
  } else if (++g->plate_tail >= g->plate_tail_n) {
    plate_clear(g);
    *wl = *wr = 0.0f;
    return 0.0f;
  }
  float *mem = g->plate_mem;
  float a = allpass(mem, &g->plate_line[0], 0.6f, dry + g->plate_damp * PLATE_FEEDBACK);
  a = allpass(mem, &g->plate_line[1], 0.6f, a);
  float loop = delay(mem, &g->plate_line[2], a);
  g->plate_damp += (loop - g->plate_damp) * g->plate_damp_coef;
  *wl = allpass(mem, &g->plate_line[3], 0.5f, a) * PLATE_WET;
  *wr = allpass(mem, &g->plate_line[4], 0.5f, a) * PLATE_WET;
  return dry;
}

static inline float hats_tick(ObGroove *g) {
  Hats *h = &g->hats;
  float metal = 0.0f;
  for (int k = 0; k < 6; k++) {
    float p = h->phase[k], dt = g->hat_dt[k];
    float q = p + 0.5f;
    if (q >= 1.0f) q -= 1.0f;
    metal += (p < 0.5f ? 1.0f : -1.0f) + poly_blep(p, dt) - poly_blep(q, dt);
    p += dt;
    if (p >= 1.0f) p -= 1.0f;
    h->phase[k] = p;
  }
  metal = metal * (1.0f / 6.0f) + ob_rng_bipolar(&h->rng) * HAT_NOISE;
  float s = svf_hp(&g->hat_hp, &h->hp, svf_bp(&g->hat_bp, &h->bp, metal));
  float amp = 0.0f;
  if (h->closed_on) {
    amp += h->closed_env * h->closed_gain;
    h->closed_env *= g->hat_closed_coef;
    if (h->closed_env < ENV_FLOOR) h->closed_on = false;
  }
  if (h->open_on) {
    amp += h->open_env * h->open_gain * h->open_fade;
    h->open_env *= g->hat_open_coef;
    if (h->choking) {
      h->open_fade -= g->hat_choke_step;
      if (h->open_fade <= 0.0f) h->open_on = false;
    }
    if (h->open_env < ENV_FLOOR) h->open_on = false;
  }
  return s * amp;
}

static inline float shaker_tick(ObGroove *g) {
  Shaker *s = &g->shaker;
  uint32_t n = s->n++;
  if (n < g->shaker_attack_n) {
    s->env = s->start + (s->peak - s->start) * ((float)(n + 1) * g->shaker_attack_inv);
  } else {
    s->env *= g->shaker_coef;
    if (s->env < s->peak * ENV_FLOOR) s->on = false;
  }
  float x = svf_bp(&g->shaker_bp, &s->bp, ob_rng_bipolar(&s->rng));
  return svf_hp(&g->shaker_hp, &s->hp, x) * s->env;
}

static inline float rim_tick(ObGroove *g) {
  Rim *r = &g->rim;
  uint32_t n = r->n++;
  float x = (RIM_HIGH * ob_sine(r->p1) + RIM_LOW * ob_sine(r->p2)) * r->env;
  r->p1 += g->rim_inc1;
  if (r->p1 >= 1.0f) r->p1 -= 1.0f;
  r->p2 += g->rim_inc2;
  if (r->p2 >= 1.0f) r->p2 -= 1.0f;
  r->env *= g->rim_coef;
  if (n < g->rim_click_n) {
    float u = 1.0f - (float)n * g->rim_click_inv;
    x += svf_hp(&g->rim_click_hp, &r->hp, ob_rng_bipolar(&r->rng)) * (u * u * RIM_CLICK);
  } else if (r->env < ENV_FLOOR) {
    r->on = false;
  }
  return x * r->gain;
}

static inline float tom_tick(ObGroove *g) {
  Tom *t = &g->tom;
  uint32_t n = t->n++;
  if (n < g->tom_fall_n) t->inc = ob_note_hz(t->note + 4.0f * (1.0f - (float)n * g->tom_fall_inv)) * g->inv_fs;
  else if (n == g->tom_fall_n) t->inc = ob_note_hz(t->note) * g->inv_fs;
  float x = ob_sine(t->phase) * t->env * t->gain;
  t->phase += t->inc;
  if (t->phase >= 1.0f) t->phase -= 1.0f;
  t->env *= g->tom_coef;
  if (t->env < ENV_FLOOR) t->on = false;
  return x;
}

static inline float bduck_tick(ObGroove *g, const Cycle *cy) {
  switch (g->bduck_stage) {
    case 1:
      g->bduck += g->bduck_attack_step;
      if (g->bduck >= 1.0f) {
        g->bduck = 1.0f;
        g->bduck_stage = 2;
        g->bduck_hold = g->bduck_hold_n;
      }
      break;
    case 2:
      if (g->bduck_hold == 0) g->bduck_stage = 3;
      else g->bduck_hold--;
      break;
    case 3:
      g->bduck -= cy->bduck_release;
      if (g->bduck <= 0.0f) {
        g->bduck = 0.0f;
        g->bduck_stage = 0;
      }
      break;
    default:
      break;
  }
  return g->bduck;
}

static inline float bass_tick(ObGroove *g, const Cycle *cy, float duck) {
  Bass *b = &g->bass;
  if (b->gliding) {
    b->pitch += b->glide_step;
    if ((b->glide_step >= 0.0f && b->pitch >= b->target) || (b->glide_step <= 0.0f && b->pitch <= b->target)) {
      b->pitch = b->target;
      b->gliding = false;
    }
    b->hz = ob_note_hz(b->pitch);
  }
  float dt = b->hz * g->inv_fs;
  float p = b->phase;
  float sub = ob_sine(p);
  float saw = 1.0f - 2.0f * p + poly_blep(p, dt);
  p += dt;
  if (p >= 1.0f) p -= 1.0f;
  b->phase = p;
  float sub_gain = BASS_SUB, saw_gain = BASS_SAW;
  if (duck > 0.0f) {
    sub_gain *= exp2f(-18.0f * LOG2_10_OVER_20 * duck);
    saw_gain *= exp2f(-6.0f * LOG2_10_OVER_20 * duck);
  }
  float x = sub * sub_gain + saw * saw_gain;

  float fc = ob_clampf(exp2f(g->bass_lc + cy->bass_env * b->fenv), 20.0f, 0.45f * g->fs);
  b->fenv *= cy->bass_fenv_coef;
  float wc = tanf(OB_PI * fc * g->inv_fs);
  float G = wc / (1.0f + wc);
  float beta = 1.0f / (1.0f + wc);
  float *s = b->s;
  float sigma = beta * (G * (G * (G * s[0] + s[1]) + s[2]) + s[3]);
  float G4 = (G * G) * (G * G);
  float u = (x * (1.0f + BASS_K) - BASS_K * sigma) / (1.0f + BASS_K * G4);
  for (int i = 0; i < 4; i++) {
    float v = (u - s[i]) * G;
    float y = v + s[i];
    s[i] = y + v;
    u = y;
  }
  float y = tanhf(BASS_DRIVE * u) * g->bass_norm;

  if (b->gate) {
    if (b->amp < 1.0f) {
      b->amp += g->bass_attack_step;
      if (b->amp > 1.0f) b->amp = 1.0f;
    }
  } else {
    b->amp *= g->bass_release_coef;
    if (b->amp < ENV_FLOOR) {
      b->amp = 0.0f;
      b->active = false;
      b->s[0] = b->s[1] = b->s[2] = b->s[3] = 0.0f;
    }
  }
  return y * b->amp * b->vel * BASS_LEVEL;
}

// Frame-exact view of the run and the next kick within one span of a render call, so the duck
// curve never depends on how the timeline was cut into blocks.
typedef struct {
  double next_frame;  // frame (of this cycle, may lie beyond it) the next kick starts on
  uint32_t run_from, run_to;
} PumpSpan;

static PumpSpan pump_span(const ObGroove *g, const ObClock *c) {
  PumpSpan p;
  p.next_frame = INFINITY;
  if (isfinite(g->pump_next)) p.next_frame = fmax(0.0, ceil((g->pump_next - c->beat) / c->beats_per_frame - 1e-6));
  uint32_t from = isfinite(c->play_beat) ? ob_clock_frame_at(c, c->play_beat) : c->frames;
  uint32_t to = isfinite(c->stop_beat) ? ob_clock_frame_at(c, c->stop_beat) : c->frames;
  p.run_from = from < c->frames ? from : UINT32_MAX;
  p.run_to = to < c->frames ? to : UINT32_MAX;
  return p;
}

static inline float pump_tick(ObGroove *g, const Cycle *cy, const PumpSpan *span, uint32_t i) {
  bool running = i >= span->run_from && i < span->run_to;
  float target = g->on[KICK] && running ? 1.0f : 0.0f;
  if (g->pump_fade < target) g->pump_fade = fminf(target, g->pump_fade + cy->fade_step);
  else if (g->pump_fade > target) g->pump_fade = fmaxf(target, g->pump_fade - cy->fade_step);

  // Shape in 0...1 (scaled to -PUMP dB): a 2 ms ramp centred on the kick, a 0.03-beat hold,
  // then (1 - x)^2 over 0.65 beat.
  double ms = cy->ms;
  float shape = 0.0f;
  if (g->pump_kick) {
    double since = g->pump_since;
    if (since < ms) {
      shape = (float)((since + ms) / (2.0 * ms));
    } else if (since < ms + 0.03) {
      shape = 1.0f;
    } else {
      double x = (since - ms - 0.03) * (1.0 / 0.65);
      if (x < 1.0) shape = (float)((1.0 - x) * (1.0 - x));
      else g->pump_kick = false;
    }
    g->pump_since += cy->bpf;
  }
  double until = (span->next_frame - (double)i) * cy->bpf;
  if (until > 0.0 && until < ms) {
    float pre = (float)((ms - until) / (2.0 * ms));
    if (pre > shape) shape = pre;
  }
  float floor_ = g->pump_shape - g->shape_release;  // a predicted kick that never came
  if (shape < floor_) shape = floor_;
  if (shape < 0.0f) shape = 0.0f;
  g->pump_shape = shape;
  float depth = g->pump_db * g->pump_fade * shape;
  return depth > 0.0f ? exp2f(-depth * LOG2_10_OVER_20) : 1.0f;
}

static inline float smooth(float cur, float target, float coef) {
  float d = target - cur;
  return fabsf(d) < 1e-6f ? target : cur + d * coef;
}

static inline float finite_or_zero(float x) { return x == x && fabsf(x) <= 4.0f ? x : (x == x ? copysignf(4.0f, x) : 0.0f); }

static void render_span(ObGroove *g, const ObClock *c, const Cycle *cy, float *left, float *right, float *duck,
                        uint32_t from, uint32_t to) {
  PumpSpan span = pump_span(g, c);
  for (uint32_t i = from; i < to; i++) {
    float mid = 0.0f, l = 0.0f, r = 0.0f;
    if (g->kick_bus) mid += kick_tick(g);
    if (g->clap.active || g->plate_on) {
      float wl = 0.0f, wr = 0.0f;
      mid += clap_tick(g, &wl, &wr);
      l += wl;
      r += wr;
    }
    if (g->hats.closed_on || g->hats.open_on) {
      float h = hats_tick(g);
      l += h * g->pan_hats[0];
      r += h * g->pan_hats[1];
    }
    if (g->shaker.on) {
      float s = shaker_tick(g);
      l += s * g->pan_shaker[0];
      r += s * g->pan_shaker[1];
    }
    if (g->rim.on) {
      float s = rim_tick(g);
      l += s * g->pan_rim[0];
      r += s * g->pan_rim[1];
    }
    if (g->tom.on) {
      float s = tom_tick(g);
      l += s * g->pan_tom[0];
      r += s * g->pan_tom[1];
    }
    float bd = bduck_tick(g, cy);
    float bass = g->bass.active ? bass_tick(g, cy, bd) : 0.0f;

    g->drum_gain = smooth(g->drum_gain, cy->drum_gain, g->gain_coef);
    g->bass_gain = smooth(g->bass_gain, cy->bass_gain, g->gain_coef);
    g->pump_db = smooth(g->pump_db, cy->pump_db, g->gain_coef);
    g->bass_lc = smooth(g->bass_lc, cy->bass_lc, g->gain_coef);
    float centre = mid * g->drum_gain + bass * g->bass_gain;
    left[i] = finite_or_zero(centre + l * g->drum_gain);
    right[i] = finite_or_zero(centre + r * g->drum_gain);
    float d = pump_tick(g, cy, &span, i);
    if (duck) duck[i] = d;
  }
}

// ---------------------------------------------------------------------------
// Render

static void load_cycle(ObGroove *g, const ObClock *c, Cycle *cy) {
  float p[OB_GROOVE_PARAM_COUNT];
  for (uint32_t i = 0; i < OB_GROOVE_PARAM_COUNT; i++) {
    p[i] = atomic_load_explicit(&g->params[i], memory_order_relaxed);
  }
  for (uint32_t l = 0; l < OB_GROOVE_LAYER_COUNT; l++) {
    cy->on[l] = p[OB_GROOVE_KICK_ON + l] >= 0.5f;
    cy->pattern[l] = pattern_index(l, p[OB_GROOVE_KICK_PATTERN + l]);
  }
  cy->bpf = c->beats_per_frame;
  cy->bps = c->beats_per_frame * (double)g->fs;
  cy->ms = 0.001 * cy->bps;
  cy->swing = ((double)p[OB_GROOVE_SWING] - 0.5) * 0.5;
  cy->pump_db = p[OB_GROOVE_PUMP];
  cy->fade_step = (float)(cy->bpf * 0.25);
  cy->bduck_release = (float)(cy->bpf * 4.0);
  cy->kick_tune = p[OB_GROOVE_KICK_TUNE];
  cy->kick_decay = p[OB_GROOVE_KICK_DECAY];
  cy->bass_lc = log2f(p[OB_GROOVE_BASS_CUTOFF]);
  cy->bass_env = p[OB_GROOVE_BASS_ENV];
  cy->bass_fenv_coef = 1.0f - ob_approach_coef(p[OB_GROOVE_BASS_DECAY], g->fs);
  cy->drum_gain = ob_db_to_gain(p[OB_GROOVE_DRUM_LEVEL]);
  cy->bass_gain = ob_db_to_gain(p[OB_GROOVE_BASS_LEVEL]);
}

void ob_groove_render(ObGroove *groove, float *left, float *right, float *duck, uint32_t frames,
                      const ObClock *clock) OB_REALTIME {
  if (!groove || !left || !right || frames == 0) return;
  ObGroove *g = groove;
  const ObClock *c = clock;
  if (!c || !(c->beats_per_frame > 0.0) || !isfinite(c->beat)) {
    for (uint32_t i = 0; i < frames; i++) {
      left[i] = right[i] = 0.0f;
      if (duck) duck[i] = 1.0f;
    }
    return;
  }
  uint64_t fpcr = ob_ftz_begin();
  Cycle cy;
  load_cycle(g, c, &cy);
  if (!g->synced) sync_streams(g, c, &cy);
  else skip_overdue(g, c, &cy);
  if (g->smooth_snap) {
    g->drum_gain = cy.drum_gain;
    g->bass_gain = cy.bass_gain;
    g->pump_db = cy.pump_db;
    g->bass_lc = cy.bass_lc;
    g->smooth_snap = false;
  }

  uint32_t limit = frames < c->frames ? frames : c->frames;
  Call call = {false, false};
  uint32_t pos = 0;
  while (pos < limit) {
    events(g, c, &cy, pos, &call);
    g->pump_next = predict_kick(g, c, &cy);
    uint32_t end = next_event(g, c, &cy, limit, call.next_done);
    if (end > pos) {
      render_span(g, c, &cy, left, right, duck, pos, end);
      pos = end;
    }
  }
  if (limit < frames) render_span(g, c, &cy, left, right, duck, limit, frames);

  double last = ob_clock_beat_at(c, (double)(limit - 1));
  int32_t step = -1;
  g->bar_shown = 0;
  if (ob_clock_running_at(c, last)) {
    int64_t rel = (int64_t)floor((last - c->play_beat) * 4.0);
    step = (int32_t)(rel & 15);
    g->bar_shown = (uint32_t)(rel >> 4);
  }
  publish(g, step);
  ob_ftz_end(fpcr);
}
