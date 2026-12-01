// Oblique FX: public API, parameter table, tempo clock, chain, meters, safety.
//
// Chain: ladder filter -> stutter -> grain cloud -> tape echo -> reverb
//        -> output gain -> limiter -> hard clamp -> NaN/Inf guard.

#include "fx_internal.h"
#include "fx_util.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

const float ob_fx_stutter_div_beats[5] = {2.0f, 1.0f, 0.5f, 0.25f, 0.125f};
const float ob_fx_echo_div_beats[8] = {0.25f, 1.0f / 3.0f, 0.5f, 0.75f,
                                       2.0f / 3.0f, 1.0f, 1.5f, 2.0f};

#define P_INT OB_PARAM_INTEGER
#define P_LOG OB_PARAM_LOG

static const ObParamInfo kParams[OB_FX_PARAM_COUNT] = {
  [OB_FX_FILTER_CUTOFF] = {"filterCutoff", "Filter Cutoff", 40.0f, 20000.0f, 20000.0f, OB_UNIT_HZ, P_LOG},
  [OB_FX_FILTER_RESONANCE] = {"filterResonance", "Resonance", 0.0f, 1.0f, 0.2f, OB_UNIT_GENERIC, 0},
  [OB_FX_FILTER_DRIVE] = {"filterDrive", "Drive", 0.0f, 1.0f, 0.1f, OB_UNIT_GENERIC, 0},
  [OB_FX_STUTTER_ACTIVE] = {"stutterActive", "Stutter", 0.0f, 1.0f, 0.0f, OB_UNIT_BOOL, P_INT},
  [OB_FX_STUTTER_START_DIV] = {"stutterStartDiv", "Stutter Start", 0.0f, 4.0f, 2.0f, OB_UNIT_INDEXED, P_INT},
  [OB_FX_STUTTER_END_DIV] = {"stutterEndDiv", "Stutter End", 0.0f, 4.0f, 4.0f, OB_UNIT_INDEXED, P_INT},
  [OB_FX_STUTTER_TIGHTEN] = {"stutterTighten", "Tighten", 0.0f, 1.0f, 1.0f, OB_UNIT_BOOL, P_INT},
  [OB_FX_STUTTER_MIX] = {"stutterMix", "Stutter Mix", 0.0f, 1.0f, 1.0f, OB_UNIT_GENERIC, 0},
  [OB_FX_GRAIN_AMOUNT] = {"grainAmount", "Grains", 0.0f, 1.0f, 0.0f, OB_UNIT_GENERIC, 0},
  [OB_FX_GRAIN_SIZE] = {"grainSize", "Grain Size", 40.0f, 400.0f, 160.0f, OB_UNIT_MS, 0},
  [OB_FX_GRAIN_DENSITY] = {"grainDensity", "Density", 2.0f, 40.0f, 14.0f, OB_UNIT_GENERIC, 0},
  [OB_FX_GRAIN_SPREAD] = {"grainSpread", "Spread", 0.0f, 2.0f, 0.8f, OB_UNIT_SECONDS, 0},
  [OB_FX_GRAIN_PITCH] = {"grainPitch", "Octave Jumps", 0.0f, 1.0f, 0.35f, OB_UNIT_GENERIC, 0},
  [OB_FX_ECHO_TIME] = {"echoTime", "Echo Time", 20.0f, 2000.0f, 500.0f, OB_UNIT_MS, P_LOG},
  [OB_FX_ECHO_SYNC] = {"echoSync", "Echo Sync", 0.0f, 1.0f, 1.0f, OB_UNIT_BOOL, P_INT},
  [OB_FX_ECHO_DIVISION] = {"echoDivision", "Echo Division", 0.0f, 7.0f, 6.0f, OB_UNIT_INDEXED, P_INT},
  [OB_FX_ECHO_FEEDBACK] = {"echoFeedback", "Echo Feedback", 0.0f, 1.15f, 0.35f, OB_UNIT_GENERIC, 0},
  [OB_FX_ECHO_TONE] = {"echoTone", "Echo Tone", 1000.0f, 8000.0f, 3800.0f, OB_UNIT_HZ, P_LOG},
  [OB_FX_ECHO_WOW] = {"echoWow", "Wow & Flutter", 0.0f, 1.0f, 0.3f, OB_UNIT_GENERIC, 0},
  [OB_FX_ECHO_MIX] = {"echoMix", "Echo Mix", 0.0f, 1.0f, 0.25f, OB_UNIT_GENERIC, 0},
  [OB_FX_REVERB_SIZE] = {"reverbSize", "Size", 0.0f, 1.0f, 0.75f, OB_UNIT_GENERIC, 0},
  [OB_FX_REVERB_DECAY] = {"reverbDecay", "Decay", 1.0f, 60.0f, 9.0f, OB_UNIT_SECONDS, P_LOG},
  [OB_FX_REVERB_DAMPING] = {"reverbDamping", "Damping", 0.0f, 1.0f, 0.35f, OB_UNIT_GENERIC, 0},
  [OB_FX_REVERB_MOD] = {"reverbMod", "Modulation", 0.0f, 1.0f, 0.3f, OB_UNIT_GENERIC, 0},
  [OB_FX_REVERB_MIX] = {"reverbMix", "Reverb Mix", 0.0f, 1.0f, 0.3f, OB_UNIT_GENERIC, 0},
  [OB_FX_REVERB_SHIMMER] = {"reverbShimmer", "Shimmer", 0.0f, 1.0f, 0.0f, OB_UNIT_GENERIC, 0},
  [OB_FX_REVERB_FREEZE] = {"reverbFreeze", "Freeze", 0.0f, 1.0f, 0.0f, OB_UNIT_BOOL, P_INT},
  [OB_FX_OUTPUT_GAIN] = {"outputGain", "Output", -24.0f, 6.0f, 0.0f, OB_UNIT_DB, 0},
};

// ---------------------------------------------------------------------------
// Parameters

uint32_t ob_fx_param_count(void) { return OB_FX_PARAM_COUNT; }

bool ob_fx_param_info(uint32_t id, ObParamInfo *info) {
  if (id >= OB_FX_PARAM_COUNT || !info) return false;
  *info = kParams[id];
  return true;
}

void ob_fx_set_param(ObFX *fx, uint32_t id, float value) OB_REALTIME {
  if (!fx || id >= OB_FX_PARAM_COUNT || !isfinite(value)) return;
  const ObParamInfo *info = &kParams[id];
  value = ob_fx_clampf(value, info->min, info->max);
  if (info->flags & OB_PARAM_INTEGER) value = roundf(value);
  atomic_store_explicit(&fx->target[id], value, memory_order_relaxed);
}

float ob_fx_get_param(const ObFX *fx, uint32_t id) {
  if (!fx || id >= OB_FX_PARAM_COUNT) return 0.0f;
  return atomic_load_explicit((_Atomic float *)&fx->target[id], memory_order_relaxed);
}

static void read_targets(const ObFX *fx, float *p) OB_REALTIME {
  for (uint32_t i = 0; i < OB_FX_PARAM_COUNT; ++i)
    p[i] = atomic_load_explicit((_Atomic float *)&fx->target[i], memory_order_relaxed);
}

float ob_fx_meter(const ObFX *fx, uint32_t meter) {
  if (!fx || meter >= OB_FX_METER_COUNT) return 0.0f;
  return atomic_load_explicit((_Atomic float *)&fx->meter[meter], memory_order_relaxed);
}

static void set_meter(ObFX *fx, uint32_t meter, float value) OB_REALTIME {
  atomic_store_explicit(&fx->meter[meter], value, memory_order_relaxed);
}

// ---------------------------------------------------------------------------
// Lifecycle

ObFX *ob_fx_create(void) {
  ObFX *fx = (ObFX *)calloc(1, sizeof(ObFX));
  if (!fx) return NULL;
  for (uint32_t i = 0; i < OB_FX_PARAM_COUNT; ++i) atomic_init(&fx->target[i], kParams[i].def);
  for (uint32_t i = 0; i < OB_FX_METER_COUNT; ++i) atomic_init(&fx->meter[i], 0.0f);
  atomic_init(&fx->panic, 0u);
  atomic_init(&fx->tempo, 120.0f);
  fx->fs = 48000.0;
  return fx;
}

static void free_buffers(ObFX *fx) {
  ob_fx_stutter_free(&fx->stutter);
  ob_fx_grains_free(&fx->grains);
  ob_fx_echo_free(&fx->echo);
  ob_fx_reverb_free(&fx->reverb);
  ob_fx_limiter_free(&fx->limiter);
  fx->prepared = 0;
}

void ob_fx_destroy(ObFX *fx) {
  if (!fx) return;
  free_buffers(fx);
  free(fx);
}

// The FX keep their own sample counter; each block re-anchors their clock to the engine's.
static void clock_follow(ObFXClock *c, const ObClock *clock, uint64_t now) OB_REALTIME {
  c->anchor_sample = now;
  c->anchor_beat = clock->beat;
  c->tempo = clock->tempo;
  c->beats_per_sample = clock->beats_per_frame;
  c->samples_per_beat = 1.0 / clock->beats_per_frame;
}

static void clear_all(ObFX *fx, const float *p) OB_REALTIME {
  ob_fx_filter_clear(&fx->filter, p);
  ob_fx_stutter_clear(&fx->stutter, p, &fx->clock, fx->sample);
  ob_fx_grains_clear(&fx->grains, p);
  ob_fx_echo_clear(&fx->echo, p, &fx->clock);
  ob_fx_reverb_clear(&fx->reverb, p);
  ob_fx_limiter_clear(&fx->limiter, p);
  fx->peak[0] = fx->peak[1] = 0.0f;
}

void ob_fx_prepare(ObFX *fx, double sample_rate, uint32_t max_frames) {
  if (!fx) return;
  if (!(sample_rate >= 8000.0 && sample_rate <= 768000.0)) sample_rate = 48000.0;
  free_buffers(fx);
  fx->fs = sample_rate;
  fx->max_frames = max_frames;
  float fs = (float)sample_rate;
  ob_fx_filter_init(&fx->filter, fs);
  int ok = ob_fx_stutter_alloc(&fx->stutter, fs) && ob_fx_grains_alloc(&fx->grains, fs) &&
           ob_fx_echo_alloc(&fx->echo, fs) && ob_fx_reverb_alloc(&fx->reverb, fs) &&
           ob_fx_limiter_alloc(&fx->limiter, fs);
  if (!ok) {
    free_buffers(fx);
    return;
  }
  fx->prepared = 1;
  fx->fade_len = (uint32_t)(0.05 * sample_rate);
  fx->safety_trips = 0;
  ob_fx_reset(fx);
}

uint32_t ob_fx_latency_frames(const ObFX *fx) {
  return fx && fx->prepared ? fx->limiter.la : 0;
}

void ob_fx_reset(ObFX *fx) {
  if (!fx) return;
  float p[OB_FX_PARAM_COUNT];
  read_targets(fx, p);
  fx->sample = 0;
  ObClock idle;
  ob_clock_init(&idle, 120.0f, fx->fs, 0);
  clock_follow(&fx->clock, &idle, 0);
  atomic_store_explicit(&fx->tempo, 120.0f, memory_order_relaxed);
  fx->fade_pos = fx->fade_len;
  atomic_store_explicit(&fx->panic, 0u, memory_order_relaxed);
  for (uint32_t i = 0; i < OB_FX_METER_COUNT; ++i) set_meter(fx, i, 0.0f);
  set_meter(fx, OB_FX_METER_SAFETY_TRIPS, (float)fx->safety_trips);
  if (!fx->prepared) return;
  clear_all(fx, p);
}

void ob_fx_panic(ObFX *fx) {
  if (!fx) return;
  atomic_store_explicit(&fx->panic, 1u, memory_order_relaxed);
}

// ---------------------------------------------------------------------------
// Tail

double ob_fx_tail_seconds(const ObFX *fx) {
  if (!fx) return 0.0;
  float p[OB_FX_PARAM_COUNT];
  read_targets(fx, p);
  if (p[OB_FX_REVERB_FREEZE] >= 0.5f || p[OB_FX_STUTTER_ACTIVE] >= 0.5f) return 60.0;
  double t = 0.1;
  if (p[OB_FX_GRAIN_AMOUNT] > 0.0f)
    t += (double)p[OB_FX_GRAIN_SPREAD] + 2.0 * (double)p[OB_FX_GRAIN_SIZE] * 0.001;
  if (p[OB_FX_ECHO_MIX] > 0.0f) {
    double fb = p[OB_FX_ECHO_FEEDBACK];
    if (fb >= 0.98) return 60.0;
    float tempo = atomic_load_explicit((_Atomic float *)&fx->tempo, memory_order_relaxed);
    double delay = ob_fx_echo_target_seconds(p, tempo);
    double repeats = 1.0;
    if (fb > 1e-3) repeats += 140.0 / (-20.0 * log10(fb));
    t += repeats * delay + 4.1;  // + the echo gate's hold time
  }
  if (p[OB_FX_REVERB_MIX] > 0.0f) t += (double)p[OB_FX_REVERB_DECAY] * (140.0 / 60.0) + 0.5;
  return t < 60.0 ? t : 60.0;
}

// ---------------------------------------------------------------------------
// Render

static int state_is_finite(const ObFX *fx) OB_REALTIME {
  float acc = 0.0f;
  for (int c = 0; c < 2; ++c)
    for (int k = 0; k < 4; ++k) acc += fx->filter.s[c][k];
  acc += fx->echo.hp_s[0] + fx->echo.hp_s[1] + fx->echo.lp_s[0] + fx->echo.lp_s[1];
  acc += (float)fx->echo.d2;
  for (int i = 0; i < OB_FX_REV_LINES; ++i) acc += fx->reverb.damp_s[i];
  acc += fx->reverb.sh_fb + fx->reverb.sh_svf_s1 + fx->reverb.sh_svf_s2;
  acc += fx->limiter.env;
  return isfinite(acc);
}

static void update_meters(ObFX *fx, const float *left, const float *right, uint32_t n,
                          const float *p) OB_REALTIME {
  float ml = 0.0f, mr = 0.0f;
  for (uint32_t i = 0; i < n; ++i) {
    float a = fabsf(left[i]), b = fabsf(right[i]);
    ml = a > ml ? a : ml;
    mr = b > mr ? b : mr;
  }
  float decay = expf(-(float)n / (0.3f * (float)fx->fs));
  fx->peak[0] = ob_fx_maxf(ml, fx->peak[0] * decay);
  fx->peak[1] = ob_fx_maxf(mr, fx->peak[1] * decay);
  set_meter(fx, OB_FX_METER_PEAK_L, fx->peak[0]);
  set_meter(fx, OB_FX_METER_PEAK_R, fx->peak[1]);
  set_meter(fx, OB_FX_METER_LIMITER_GR, fx->limiter.gr_peak);
  set_meter(fx, OB_FX_METER_STUTTER, (float)fx->stutter.state);
  set_meter(fx, OB_FX_METER_STUTTER_DIV,
            fx->stutter.state == 2 ? (float)fx->stutter.div : p[OB_FX_STUTTER_START_DIV]);
  set_meter(fx, OB_FX_METER_FREEZE, fx->reverb.fz);
  double beat = ob_fx_clock_beat(&fx->clock, fx->sample);
  double whole = floor(beat);
  set_meter(fx, OB_FX_METER_BEAT_PHASE, (float)(beat - whole));
  set_meter(fx, OB_FX_METER_BEAT, (float)fmod(whole, 16.0));
  set_meter(fx, OB_FX_METER_GRAINS, (float)fx->grains.n);
  set_meter(fx, OB_FX_METER_SAFETY_TRIPS, (float)fx->safety_trips);
}

void ob_fx_process(ObFX *fx, float *left, float *right, uint32_t frames, const ObClock *clock) OB_REALTIME {
  if (!fx || !left || !right || frames == 0) return;
  if (!fx->prepared) {
    for (uint32_t i = 0; i < frames; ++i) {
      float l = left[i], r = right[i];
      left[i] = isfinite(l) ? ob_fx_clampf(l, -1.0f, 1.0f) : 0.0f;
      right[i] = isfinite(r) ? ob_fx_clampf(r, -1.0f, 1.0f) : 0.0f;
    }
    return;
  }

#if defined(__aarch64__)
  uint64_t fpcr = __builtin_arm_rsr64("fpcr");
  __builtin_arm_wsr64("fpcr", fpcr | (1ull << 24));
#endif

  float p[OB_FX_PARAM_COUNT];
  read_targets(fx, p);

  if (atomic_exchange_explicit(&fx->panic, 0u, memory_order_relaxed)) {
    clear_all(fx, p);
    fx->fade_pos = fx->fade_len;
  }
  if (clock) {
    clock_follow(&fx->clock, clock, fx->sample);
    atomic_store_explicit(&fx->tempo, clock->tempo, memory_order_relaxed);
  }

  ObFXContext ctx = {p, &fx->clock, fx->sample};
  ob_fx_filter_process(&fx->filter, left, right, frames, &ctx);
  ob_fx_stutter_process(&fx->stutter, left, right, frames, &ctx);
  ob_fx_grains_process(&fx->grains, left, right, frames, &ctx);
  ob_fx_echo_process(&fx->echo, left, right, frames, &ctx);
  ob_fx_reverb_process(&fx->reverb, left, right, frames, &ctx);
  ob_fx_limiter_process(&fx->limiter, left, right, frames, &ctx);

  // Hard clamp + NaN/Inf guard (the finiteness test runs before the clamp,
  // because comparisons would let a NaN slip through a min/max clamp).
  int bad = 0;
  for (uint32_t i = 0; i < frames; ++i) {
    float l = left[i], r = right[i];
    if (!isfinite(l + r)) bad = 1;
    left[i] = l > 1.0f ? 1.0f : (l < -1.0f ? -1.0f : l);
    right[i] = r > 1.0f ? 1.0f : (r < -1.0f ? -1.0f : r);
  }
  if (!bad && !state_is_finite(fx)) bad = 1;

  if (bad) {
    memset(left, 0, frames * sizeof(float));
    memset(right, 0, frames * sizeof(float));
    clear_all(fx, p);
    fx->fade_pos = 0;
    fx->safety_trips++;
  } else if (fx->fade_pos < fx->fade_len) {
    float inv = 1.0f / (float)fx->fade_len;
    for (uint32_t i = 0; i < frames; ++i) {
      if (fx->fade_pos >= fx->fade_len) break;
      float g = (float)fx->fade_pos * inv;
      left[i] *= g;
      right[i] *= g;
      fx->fade_pos++;
    }
  }

  fx->sample += frames;
  update_meters(fx, left, right, frames, p);

#if defined(__aarch64__)
  __builtin_arm_wsr64("fpcr", fpcr);
#endif
}
