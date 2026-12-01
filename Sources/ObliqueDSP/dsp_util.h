#ifndef OB_DSP_UTIL_H
#define OB_DSP_UTIL_H

#include <math.h>
#include <stdint.h>
#include "ObliqueDSP.h"

#define OB_PI 3.14159265358979323846f
#define OB_TWO_PI 6.28318530717958647692f

static inline float ob_clampf(float x, float lo, float hi) { return x < lo ? lo : (x > hi ? hi : x); }
static inline float ob_db_to_gain(float db) { return powf(10.0f, db * 0.05f); }
static inline float ob_note_hz(float note) { return 440.0f * exp2f((note - 69.0f) * (1.0f / 12.0f)); }
static inline float ob_flush(float x) { return fabsf(x) < 1e-20f ? 0.0f : x; }

// Seconds of an exponential approach -> per-sample coefficient reaching ~-43 dB after `seconds`.
static inline float ob_approach_coef(float seconds, float sample_rate) {
  float samples = seconds * sample_rate;
  return samples < 1.0f ? 1.0f : 1.0f - expf(-5.0f / samples);
}

typedef struct {
  uint32_t state;
} ObRng;

static inline uint32_t ob_rng_next(ObRng *rng) {
  uint32_t x = rng->state;
  x ^= x << 13;
  x ^= x >> 17;
  x ^= x << 5;
  rng->state = x;
  return x;
}

static inline float ob_rng_uniform(ObRng *rng) { return (float)(ob_rng_next(rng) >> 8) * (1.0f / 16777216.0f); }
static inline float ob_rng_bipolar(ObRng *rng) { return ob_rng_uniform(rng) * 2.0f - 1.0f; }

// macOS arm64 does not flush denormals by default; set FZ for the duration of a render call.
static inline uint64_t ob_ftz_begin(void) {
#if defined(__aarch64__)
  uint64_t old = __builtin_arm_rsr64("fpcr");
  __builtin_arm_wsr64("fpcr", old | (1ull << 24));
  return old;
#else
  return 0;
#endif
}

static inline void ob_ftz_end(uint64_t old) {
#if defined(__aarch64__)
  __builtin_arm_wsr64("fpcr", old);
#else
  (void)old;
#endif
}

#define OB_SINE_TABLE_SIZE 4096

extern float ob_sine_table[OB_SINE_TABLE_SIZE + 1];
void ob_sine_table_init(void);

// phase in cycles, any real value
static inline float ob_sine(float phase) {
  float p = phase - floorf(phase);
  float index = p * (float)OB_SINE_TABLE_SIZE;
  int i = (int)index;
  float frac = index - (float)i;
  return ob_sine_table[i] + (ob_sine_table[i + 1] - ob_sine_table[i]) * frac;
}

#endif
