// Oblique FX: output gain + stereo-linked look-ahead limiter (ceiling -0.3 dBFS).
//
// The required gain per sample (ceiling / peak) goes through a sliding minimum
// over the look-ahead window and then a box average of the same length. That
// pair guarantees the gain has fully arrived when a peak leaves the delay line,
// with a smooth ~1.5 ms attack ramp. Release is a 100 ms one-pole.

#include "fx_internal.h"
#include "fx_util.h"

#include <stdlib.h>

#define LIM_CEILING_DB -0.3f
#define LIM_LOOKAHEAD_S 0.0015f
#define LIM_RELEASE_S 0.1f
#define LIM_GAIN_TAU 0.05f

int ob_fx_limiter_alloc(ObFXLimiter *l, float fs) {
  memset(l, 0, sizeof *l);
  l->fs = fs;
  l->la = (uint32_t)(LIM_LOOKAHEAD_S * fs + 0.5f);
  if (l->la < 1u) l->la = 1u;
  l->dl_len = l->la;
  l->dq_cap = l->la + 2u;
  for (int c = 0; c < 2; ++c) {
    l->dl[c] = (float *)calloc(l->dl_len, sizeof(float));
    if (!l->dl[c]) return 0;
  }
  l->dq_val = (float *)calloc(l->dq_cap, sizeof(float));
  l->dq_idx = (uint64_t *)calloc(l->dq_cap, sizeof(uint64_t));
  l->box = (float *)calloc(l->la, sizeof(float));
  if (!l->dq_val || !l->dq_idx || !l->box) return 0;
  l->rel_c = ob_fx_smooth_coef(LIM_RELEASE_S, fs);
  l->ceiling = ob_fx_db_to_lin(LIM_CEILING_DB);
  l->a_gain = ob_fx_smooth_coef(LIM_GAIN_TAU, fs);
  return 1;
}

void ob_fx_limiter_free(ObFXLimiter *l) {
  for (int c = 0; c < 2; ++c) {
    free(l->dl[c]);
    l->dl[c] = NULL;
  }
  free(l->dq_val);
  free(l->dq_idx);
  free(l->box);
  l->dq_val = NULL;
  l->dq_idx = NULL;
  l->box = NULL;
}

void ob_fx_limiter_clear(ObFXLimiter *l, const float *p) OB_REALTIME {
  for (int c = 0; c < 2; ++c) ob_fx_zero(l->dl[c], l->dl_len);
  l->dl_idx = 0;
  l->dq_head = 0;
  l->dq_count = 0;
  for (uint32_t i = 0; i < l->la; ++i) l->box[i] = 1.0f;
  l->box_idx = 0;
  l->box_sum = (double)l->la;
  l->n = 0;
  l->env = 1.0f;
  l->gain_db = p[OB_FX_OUTPUT_GAIN];
  l->key_gain_db = l->gain_db;
  l->gain_lin = ob_fx_db_to_lin(l->gain_db);
  l->gr_peak = 0.0f;
}

void ob_fx_limiter_process(ObFXLimiter *l, float *left, float *right, uint32_t n,
                           const ObFXContext *ctx) OB_REALTIME {
  const float t_gain = ctx->p[OB_FX_OUTPUT_GAIN];
  const float ceiling = l->ceiling;
  const uint32_t la = l->la;
  const uint32_t cap = l->dq_cap;
  const double inv_la = 1.0 / (double)la;
  float min_g = 1.0f;

  for (uint32_t i = 0; i < n; ++i) {
    l->gain_db = ob_fx_smooth(l->gain_db, t_gain, l->a_gain, 1e-4f);
    if (l->gain_db != l->key_gain_db) {
      l->gain_lin = ob_fx_db_to_lin(l->gain_db);
      l->key_gain_db = l->gain_db;
    }
    const float il = left[i] * l->gain_lin;
    const float ir = right[i] * l->gain_lin;
    const float pk = ob_fx_maxf(fabsf(il), fabsf(ir));
    const float greq = pk > ceiling ? ceiling / pk : 1.0f;

    // Sliding minimum over [n - la, n] (monotonic deque).
    const uint64_t now = l->n;
    while (l->dq_count > 0u) {
      uint32_t back = (l->dq_head + l->dq_count - 1u) % cap;
      if (l->dq_val[back] >= greq) l->dq_count--;
      else break;
    }
    {
      uint32_t slot = (l->dq_head + l->dq_count) % cap;
      l->dq_val[slot] = greq;
      l->dq_idx[slot] = now;
      l->dq_count++;
    }
    while (l->dq_idx[l->dq_head] + la < now) {
      l->dq_head = (l->dq_head + 1u) % cap;
      l->dq_count--;
    }
    const float m = l->dq_val[l->dq_head];

    // Box average of the minimum over la samples (exact re-sum once per lap).
    l->box_sum += (double)m - (double)l->box[l->box_idx];
    l->box[l->box_idx] = m;
    if (++l->box_idx >= la) {
      l->box_idx = 0;
      double s = 0.0;
      for (uint32_t k = 0; k < la; ++k) s += (double)l->box[k];
      l->box_sum = s;
    }
    const float b = (float)(l->box_sum * inv_la);
    if (b < l->env) l->env = b;
    else l->env += l->rel_c * (b - l->env);
    if (l->env > 1.0f) l->env = 1.0f;

    // Delay the audio by the look-ahead.
    const uint32_t di = l->dl_idx;
    const float dl = l->dl[0][di];
    const float dr = l->dl[1][di];
    l->dl[0][di] = il;
    l->dl[1][di] = ir;
    l->dl_idx = (di + 1u == l->dl_len) ? 0u : di + 1u;

    float g = l->env;
    const float a = ob_fx_maxf(fabsf(dl), fabsf(dr));
    if (a * g > ceiling) g = ceiling / a;
    left[i] = dl * g;
    right[i] = dr * g;
    if (g < min_g) min_g = g;
    l->n++;
  }
  l->gr_peak = min_g < 1.0f ? -20.0f * log10f(min_g) : 0.0f;
}
