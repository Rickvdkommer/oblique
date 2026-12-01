// Oblique FX: small inline helpers shared by the effect modules.
// Everything here is header-only and allocation-free, so it is usable from the
// render thread (bodies are visible, so nonblocking is inferred).

#ifndef OB_FX_UTIL_H
#define OB_FX_UTIL_H

#include <math.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#define OB_FX_PI 3.14159265358979323846f
#define OB_FX_HALF_PI 1.57079632679489661923f
#define OB_FX_TWO_PI 6.28318530717958647692f
#define OB_FX_LOG2_10_OVER_20 0.16609640474436813f

static inline float ob_fx_clampf(float x, float lo, float hi) {
  return x < lo ? lo : (x > hi ? hi : x);
}

static inline float ob_fx_minf(float a, float b) { return a < b ? a : b; }
static inline float ob_fx_maxf(float a, float b) { return a > b ? a : b; }

// Denormal / tiny-value guard for recursive state.
static inline float ob_fx_flush(float x) { return fabsf(x) < 1e-20f ? 0.0f : x; }

// xorshift32: deterministic, never rand()/arc4random().
static inline uint32_t ob_fx_rng_next(uint32_t *state) {
  uint32_t x = *state;
  x ^= x << 13;
  x ^= x >> 17;
  x ^= x << 5;
  *state = x;
  return x;
}

// Uniform in [0, 1).
static inline float ob_fx_rng_uniform(uint32_t *state) {
  return (float)(ob_fx_rng_next(state) >> 8) * (1.0f / 16777216.0f);
}

// Uniform in [-1, 1).
static inline float ob_fx_rng_bipolar(uint32_t *state) {
  return ob_fx_rng_uniform(state) * 2.0f - 1.0f;
}

// One-pole smoothing coefficient for a time constant of tau seconds.
static inline float ob_fx_smooth_coef(float tau, float fs) {
  return 1.0f - expf(-1.0f / (tau * fs));
}

// One-pole smoother step that snaps onto the target once within eps, so that
// settled values are exact (needed for exact bypass and cached coefficients).
static inline float ob_fx_smooth(float cur, float target, float coef, float eps) {
  float d = target - cur;
  if (fabsf(d) <= eps) return target;
  return cur + coef * d;
}

static inline float ob_fx_db_to_lin(float db) { return exp2f(db * OB_FX_LOG2_10_OVER_20); }

// 4-point Catmull-Rom / Hermite interpolation, t in [0, 1). Exact at t == 0.
static inline float ob_fx_hermite(float xm1, float x0, float x1, float x2, float t) {
  float c1 = 0.5f * (x1 - xm1);
  float c2 = xm1 - 2.5f * x0 + 2.0f * x1 - 0.5f * x2;
  float c3 = 0.5f * (x2 - xm1) + 1.5f * (x0 - x1);
  return ((c3 * t + c2) * t + c1) * t + x0;
}

// Hermite read from a power-of-two ring at a fractional absolute position.
static inline float ob_fx_ring_read(const float *buf, uint32_t mask, double pos) {
  double fl = floor(pos);
  float t = (float)(pos - fl);
  int64_t i = (int64_t)fl;
  float xm1 = buf[(uint32_t)(i - 1) & mask];
  float x0 = buf[(uint32_t)i & mask];
  float x1 = buf[(uint32_t)(i + 1) & mask];
  float x2 = buf[(uint32_t)(i + 2) & mask];
  return ob_fx_hermite(xm1, x0, x1, x2, t);
}

static inline uint32_t ob_fx_pow2_at_least(double n) {
  uint32_t p = 1;
  while ((double)p < n && p < (1u << 30)) p <<= 1;
  return p;
}

static inline void ob_fx_zero(float *p, size_t n) {
  if (p) memset(p, 0, n * sizeof(float));
}

// Equal-power crossfade gains for x in [0, 1]; exact 1/0 at x == 0.
static inline void ob_fx_equal_power(float x, float *dry, float *wet) {
  if (x <= 0.0f) {
    *dry = 1.0f;
    *wet = 0.0f;
  } else if (x >= 1.0f) {
    *dry = 0.0f;
    *wet = 1.0f;
  } else {
    *dry = cosf(x * OB_FX_HALF_PI);
    *wet = sinf(x * OB_FX_HALF_PI);
  }
}

#endif
