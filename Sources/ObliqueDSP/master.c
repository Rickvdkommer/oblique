// Oblique master: where the melodic bus (synth + FX) meets the groove.
//
//   melodic bus -> while the groove runs: high-pass + trim -> x duck (the pump)
//   groove bus  -> delayed by the FX look-ahead so the two line up
//   sum -> low-pass over the whole mix -> output gain -> look-ahead limiter (-1 dBFS) -> clamp
//
// "While the groove runs" fades in and out over a bar, so starting and stopping never jumps.
// The filter and limiter are the FX modules, fed a parameter array of their own.

#include "fx_internal.h"
#include "fx_util.h"

#include <math.h>
#include <stdlib.h>
#include <string.h>

#define MASTER_DELAY 1024u            // power of two; the FX look-ahead is ~72 frames at 48 kHz
#define MASTER_CEILING_DB -1.0f

static const ObParamInfo kMasterParams[OB_MASTER_PARAM_COUNT] = {
  [OB_MASTER_FILTER_CUTOFF] = {"mixCutoff", "Mix Filter", 40.0f, 20000.0f, 20000.0f, OB_UNIT_HZ, OB_PARAM_LOG},
  [OB_MASTER_FILTER_RESONANCE] = {"mixResonance", "Mix Resonance", 0.0f, 1.0f, 0.25f, OB_UNIT_GENERIC, 0},
  [OB_MASTER_PAD_HIGHPASS] = {"padHighpass", "Pad High-pass", 20.0f, 400.0f, 130.0f, OB_UNIT_HZ, OB_PARAM_LOG},
  [OB_MASTER_PAD_TRIM] = {"padTrim", "Pad Trim", -18.0f, 0.0f, 0.0f, OB_UNIT_DB, 0},
  [OB_MASTER_OUTPUT_GAIN] = {"outputGain", "Output", -24.0f, 6.0f, 0.0f, OB_UNIT_DB, 0},
};

struct ObMaster {
  _Atomic float target[OB_MASTER_PARAM_COUNT];
  _Atomic float meter[OB_MASTER_METER_COUNT];
  _Atomic uint32_t input_latency;
  double fs;
  uint32_t max_frames;
  int prepared;
  uint64_t sample;
  ObFXFilter filter;
  ObFXLimiter limiter;
  float hp_ic1[2], hp_ic2[2];
  float groove_amount;                // 0...1, how far the "groove runs" treatment is faded in
  float trim_db;                      // smoothed pad trim target
  float delay[3][MASTER_DELAY];       // groove left, right, duck
  uint32_t delay_pos;
  float peak[2];
  uint32_t safety_trips;
};

uint32_t ob_master_param_count(void) { return OB_MASTER_PARAM_COUNT; }

bool ob_master_param_info(uint32_t id, ObParamInfo *info) {
  if (id >= OB_MASTER_PARAM_COUNT || !info) return false;
  *info = kMasterParams[id];
  return true;
}

void ob_master_set_param(ObMaster *master, uint32_t id, float value) OB_REALTIME {
  if (!master || id >= OB_MASTER_PARAM_COUNT || !isfinite(value)) return;
  const ObParamInfo *info = &kMasterParams[id];
  value = ob_fx_clampf(value, info->min, info->max);
  atomic_store_explicit(&master->target[id], value, memory_order_relaxed);
}

float ob_master_get_param(const ObMaster *master, uint32_t id) {
  if (!master || id >= OB_MASTER_PARAM_COUNT) return 0.0f;
  return atomic_load_explicit((_Atomic float *)&master->target[id], memory_order_relaxed);
}

float ob_master_meter(const ObMaster *master, uint32_t meter) {
  if (!master || meter >= OB_MASTER_METER_COUNT) return 0.0f;
  return atomic_load_explicit((_Atomic float *)&master->meter[meter], memory_order_relaxed);
}

void ob_master_set_input_latency(ObMaster *master, uint32_t frames) {
  if (frames >= MASTER_DELAY) frames = MASTER_DELAY - 1u;
  atomic_store_explicit(&master->input_latency, frames, memory_order_relaxed);
}

uint32_t ob_master_latency_frames(const ObMaster *master) {
  return master && master->prepared ? master->limiter.la : 0;
}

ObMaster *ob_master_create(void) {
  ObMaster *m = calloc(1, sizeof(ObMaster));
  if (!m) return NULL;
  for (uint32_t i = 0; i < OB_MASTER_PARAM_COUNT; ++i) atomic_init(&m->target[i], kMasterParams[i].def);
  for (uint32_t i = 0; i < OB_MASTER_METER_COUNT; ++i) atomic_init(&m->meter[i], 0.0f);
  atomic_init(&m->input_latency, 0u);
  m->fs = 48000.0;
  return m;
}

void ob_master_destroy(ObMaster *master) {
  if (!master) return;
  ob_fx_limiter_free(&master->limiter);
  free(master);
}

// The FX modules read FX parameter slots; give them the master's values in those slots.
static void module_params(const float *mp, float *p) OB_REALTIME {
  memset(p, 0, sizeof(float) * OB_FX_PARAM_COUNT);
  p[OB_FX_FILTER_CUTOFF] = mp[OB_MASTER_FILTER_CUTOFF];
  p[OB_FX_FILTER_RESONANCE] = mp[OB_MASTER_FILTER_RESONANCE];
  p[OB_FX_FILTER_DRIVE] = 0.0f;
  p[OB_FX_OUTPUT_GAIN] = mp[OB_MASTER_OUTPUT_GAIN];
}

static void read_targets(const ObMaster *m, float *mp) OB_REALTIME {
  for (uint32_t i = 0; i < OB_MASTER_PARAM_COUNT; ++i)
    mp[i] = atomic_load_explicit((_Atomic float *)&m->target[i], memory_order_relaxed);
}

static void clear_state(ObMaster *m, const float *mp) OB_REALTIME {
  float p[OB_FX_PARAM_COUNT];
  module_params(mp, p);
  ob_fx_filter_clear(&m->filter, p);
  ob_fx_limiter_clear(&m->limiter, p);
  m->hp_ic1[0] = m->hp_ic1[1] = m->hp_ic2[0] = m->hp_ic2[1] = 0.0f;
  for (uint32_t i = 0; i < MASTER_DELAY; ++i) {
    m->delay[0][i] = 0.0f;
    m->delay[1][i] = 0.0f;
    m->delay[2][i] = 1.0f;
  }
  m->delay_pos = 0;
  m->peak[0] = m->peak[1] = 0.0f;
}

void ob_master_prepare(ObMaster *master, double sample_rate, uint32_t max_frames) {
  if (!master) return;
  if (!(sample_rate >= 8000.0 && sample_rate <= 768000.0)) sample_rate = 48000.0;
  ob_fx_limiter_free(&master->limiter);
  master->prepared = 0;
  master->fs = sample_rate;
  master->max_frames = max_frames;
  ob_fx_filter_init(&master->filter, (float)sample_rate);
  if (!ob_fx_limiter_alloc(&master->limiter, (float)sample_rate)) {
    ob_fx_limiter_free(&master->limiter);
    return;
  }
  master->limiter.ceiling = ob_fx_db_to_lin(MASTER_CEILING_DB);
  master->prepared = 1;
  master->safety_trips = 0;
  ob_master_reset(master);
}

void ob_master_reset(ObMaster *master) {
  if (!master) return;
  float mp[OB_MASTER_PARAM_COUNT];
  read_targets(master, mp);
  master->sample = 0;
  master->groove_amount = 0.0f;
  master->trim_db = mp[OB_MASTER_PAD_TRIM];
  for (uint32_t i = 0; i < OB_MASTER_METER_COUNT; ++i)
    atomic_store_explicit(&master->meter[i], 0.0f, memory_order_relaxed);
  if (master->prepared) clear_state(master, mp);
}

void ob_master_process(ObMaster *master, float *left, float *right, const float *groove_left,
                       const float *groove_right, const float *duck, uint32_t frames,
                       const ObClock *clock) OB_REALTIME {
  ObMaster *m = master;
  if (!m || !left || !right || frames == 0) return;
  if (!m->prepared) {
    for (uint32_t i = 0; i < frames; ++i) {
      float l = left[i], r = right[i];
      left[i] = isfinite(l) ? ob_fx_clampf(l, -1.0f, 1.0f) : 0.0f;
      right[i] = isfinite(r) ? ob_fx_clampf(r, -1.0f, 1.0f) : 0.0f;
    }
    return;
  }
  uint64_t fpcr = 0;
#if defined(__aarch64__)
  fpcr = __builtin_arm_rsr64("fpcr");
  __builtin_arm_wsr64("fpcr", fpcr | (1ull << 24));
#endif

  float mp[OB_MASTER_PARAM_COUNT];
  read_targets(m, mp);
  float p[OB_FX_PARAM_COUNT];
  module_params(mp, p);
  const float fs = (float)m->fs;

  // Pad high-pass: a 2-pole (Butterworth) state-variable filter, crossfaded in with the groove.
  float hp_hz = ob_fx_clampf(mp[OB_MASTER_PAD_HIGHPASS], 20.0f, 0.45f * fs);
  float g = tanf(OB_FX_PI * hp_hz / fs);
  const float k = 1.41421356f;
  float a1 = 1.0f / (1.0f + g * (g + k));
  float a2 = g * a1;
  float a3 = g * a2;
  // The "groove runs" treatment fades over one bar.
  float fade = clock ? (float)(clock->beats_per_frame * 0.25) : 1.0f / (2.0f * fs);
  const uint32_t latency = atomic_load_explicit(&m->input_latency, memory_order_relaxed);
  const float trim_target = mp[OB_MASTER_PAD_TRIM];

  for (uint32_t i = 0; i < frames; ++i) {
    bool runs = clock && ob_clock_running_at(clock, ob_clock_beat_at(clock, (double)i));
    if (runs) m->groove_amount = m->groove_amount + fade < 1.0f ? m->groove_amount + fade : 1.0f;
    else m->groove_amount = m->groove_amount - fade > 0.0f ? m->groove_amount - fade : 0.0f;
    float amount = m->groove_amount;
    m->trim_db += (trim_target - m->trim_db) * 0.0005f;
    float trim = amount > 0.0f ? ob_fx_db_to_lin(m->trim_db * amount) : 1.0f;

    // Groove bus and its duck curve, delayed to meet the melodic bus.
    uint32_t pos = m->delay_pos;
    m->delay[0][pos] = groove_left ? groove_left[i] : 0.0f;
    m->delay[1][pos] = groove_right ? groove_right[i] : 0.0f;
    m->delay[2][pos] = duck ? duck[i] : 1.0f;
    uint32_t read = (pos - latency) & (MASTER_DELAY - 1u);
    float gl = m->delay[0][read];
    float gr = m->delay[1][read];
    float gain = m->delay[2][read] * trim;
    m->delay_pos = (pos + 1u) & (MASTER_DELAY - 1u);

    float x[2] = {left[i], right[i]};
    for (int c = 0; c < 2; ++c) {
      float v3 = x[c] - m->hp_ic2[c];
      float v1 = a1 * m->hp_ic1[c] + a2 * v3;
      float v2 = m->hp_ic2[c] + a2 * m->hp_ic1[c] + a3 * v3;
      m->hp_ic1[c] = ob_fx_flush(2.0f * v1 - m->hp_ic1[c]);
      m->hp_ic2[c] = ob_fx_flush(2.0f * v2 - m->hp_ic2[c]);
      float high = x[c] - k * v1 - v2;
      x[c] = (x[c] + amount * (high - x[c])) * gain;
    }
    left[i] = x[0] + gl;
    right[i] = x[1] + gr;
  }

  ObFXClock idle = {m->sample, 0.0, 0.0, 0.0, 120.0f};
  ObFXContext ctx = {p, &idle, m->sample};
  ob_fx_filter_process(&m->filter, left, right, frames, &ctx);
  ob_fx_limiter_process(&m->limiter, left, right, frames, &ctx);

  int bad = 0;
  float ml = 0.0f, mr = 0.0f;
  for (uint32_t i = 0; i < frames; ++i) {
    float l = left[i], r = right[i];
    if (!isfinite(l + r)) bad = 1;
    l = l > 1.0f ? 1.0f : (l < -1.0f ? -1.0f : l);
    r = r > 1.0f ? 1.0f : (r < -1.0f ? -1.0f : r);
    left[i] = l;
    right[i] = r;
    ml = fabsf(l) > ml ? fabsf(l) : ml;
    mr = fabsf(r) > mr ? fabsf(r) : mr;
  }
  if (bad || !isfinite(m->hp_ic1[0] + m->hp_ic1[1] + m->hp_ic2[0] + m->hp_ic2[1] + m->limiter.env)) {
    memset(left, 0, frames * sizeof(float));
    memset(right, 0, frames * sizeof(float));
    clear_state(m, mp);
    m->safety_trips++;
    ml = mr = 0.0f;
  }

  float decay = expf(-(float)frames / (0.3f * fs));
  m->peak[0] = ob_fx_maxf(ml, m->peak[0] * decay);
  m->peak[1] = ob_fx_maxf(mr, m->peak[1] * decay);
  atomic_store_explicit(&m->meter[OB_MASTER_METER_PEAK_L], m->peak[0], memory_order_relaxed);
  atomic_store_explicit(&m->meter[OB_MASTER_METER_PEAK_R], m->peak[1], memory_order_relaxed);
  atomic_store_explicit(&m->meter[OB_MASTER_METER_LIMITER_GR], m->limiter.gr_peak, memory_order_relaxed);
  atomic_store_explicit(&m->meter[OB_MASTER_METER_SAFETY_TRIPS], (float)m->safety_trips, memory_order_relaxed);
  m->sample += frames;

#if defined(__aarch64__)
  __builtin_arm_wsr64("fpcr", fpcr);
#else
  (void)fpcr;
#endif
}
