// Oblique FX: tempo-synced stutter.
//
// The filter output is recorded continuously into an 8 s (power-of-two) ring.
// Turning STUTTER_ACTIVE on arms the stutter; at the next 1/16 grid crossing
// the last START_DIV slice (ending at that crossing) is latched and looped.
// A latched slice is copied into the voice's private buffer a few samples per
// frame, so a stutter can be held forever while the ring keeps recording.
// Seams use a pre-roll crossfade (the audio just before the slice start fades
// in while the slice end fades out), so the loop period is exactly the slice.

#include "fx_internal.h"
#include "fx_util.h"

#include <stdlib.h>

#define STUTTER_RING_SECONDS 8.0
#define STUTTER_MAX_SLICE_SECONDS 3.0   // 2 beats at 40 BPM
#define STUTTER_FADE_SECONDS 0.008f     // engage / exit crossfade
#define STUTTER_SEAM_SECONDS 0.004f     // loop seam crossfade
#define STUTTER_COPY_PER_SAMPLE 4u

int ob_fx_stutter_alloc(ObFXStutter *s, float fs) {
  memset(s, 0, sizeof *s);
  s->fs = fs;
  uint32_t ring = ob_fx_pow2_at_least(STUTTER_RING_SECONDS * fs);
  s->ring_mask = ring - 1u;
  s->seam = (uint32_t)(STUTTER_SEAM_SECONDS * fs + 0.5f);
  if (s->seam < 8u) s->seam = 8u;
  s->buf_cap = (uint32_t)(STUTTER_MAX_SLICE_SECONDS * fs) + s->seam + 16u;
  s->fade_inc = 1.0f / (STUTTER_FADE_SECONDS * fs);
  s->a_mix = ob_fx_smooth_coef(0.15f, fs);
  for (int c = 0; c < 2; ++c) {
    s->ring[c] = (float *)calloc(ring, sizeof(float));
    if (!s->ring[c]) return 0;
    for (int k = 0; k < OB_FX_STUTTER_VOICES; ++k) {
      s->v[k].buf[c] = (float *)calloc(s->buf_cap, sizeof(float));
      if (!s->v[k].buf[c]) return 0;
    }
  }
  return 1;
}

void ob_fx_stutter_free(ObFXStutter *s) {
  for (int c = 0; c < 2; ++c) {
    free(s->ring[c]);
    s->ring[c] = NULL;
    for (int k = 0; k < OB_FX_STUTTER_VOICES; ++k) {
      free(s->v[k].buf[c]);
      s->v[k].buf[c] = NULL;
    }
  }
}

void ob_fx_stutter_clear(ObFXStutter *s, const float *p, const ObFXClock *clock,
                         uint64_t now) OB_REALTIME {
  for (int c = 0; c < 2; ++c) {
    ob_fx_zero(s->ring[c], (size_t)s->ring_mask + 1u);
    for (int k = 0; k < OB_FX_STUTTER_VOICES; ++k) ob_fx_zero(s->v[k].buf[c], s->buf_cap);
  }
  for (int k = 0; k < OB_FX_STUTTER_VOICES; ++k) {
    ObFXStutterVoice *v = &s->v[k];
    v->origin = 0;
    v->pre = v->len = v->pos = v->copied = v->total = 0;
    v->gain = v->target = 0.0f;
  }
  s->cur = 0;
  s->state = 0;
  // A gate that is already held does not retrigger after a reset/panic.
  s->param_on = p[OB_FX_STUTTER_ACTIVE] >= 0.5f;
  s->last_grid = (int64_t)floor(4.0 * ob_fx_clock_beat(clock, now) + 1e-7);
  s->div = (int)p[OB_FX_STUTTER_START_DIV];
  s->steps = 0;
  s->engage_beat = 0.0;
  s->mix = p[OB_FX_STUTTER_MIX];
}

static inline float voice_read(const ObFXStutter *s, const ObFXStutterVoice *v, int c,
                               uint32_t rel) {
  if (rel < v->copied) return v->buf[c][rel];
  return s->ring[c][(uint32_t)(v->origin + rel) & s->ring_mask];
}

static inline void voice_sample(const ObFXStutter *s, const ObFXStutterVoice *v, float *ol,
                                float *orr) {
  const uint32_t pre = v->pre, len = v->len, pos = v->pos;
  uint32_t rel = pre + pos;
  float l = voice_read(s, v, 0, rel);
  float r = voice_read(s, v, 1, rel);
  uint32_t xf = len / 4u;
  if (xf > pre) xf = pre;
  if (xf > 0u && pos + xf >= len) {
    uint32_t j = pos - (len - xf);
    float t = ((float)j + 0.5f) / (float)xf;
    float w_in = 0.5f - 0.5f * cosf(OB_FX_PI * t);
    uint32_t rin = pre + pos - len;  // in [pre - xf, pre): audio just before the slice
    float li = voice_read(s, v, 0, rin);
    float ri = voice_read(s, v, 1, rin);
    l += w_in * (li - l);
    r += w_in * (ri - r);
  }
  *ol = l;
  *orr = r;
}

static void engage(ObFXStutter *s, uint64_t now, int div, double beat, const ObFXClock *clock) {
  int vi = s->cur;
  if (s->v[vi].gain > 0.0f || s->v[vi].target > 0.0f) vi = 1 - vi;
  if (s->v[vi].gain > 0.0f && s->v[1 - vi].gain < s->v[vi].gain) vi = 1 - vi;
  for (int k = 0; k < OB_FX_STUTTER_VOICES; ++k) s->v[k].target = 0.0f;

  ObFXStutterVoice *v = &s->v[vi];
  double want = (double)ob_fx_stutter_div_beats[div] * clock->samples_per_beat;
  uint32_t len = (uint32_t)(want + 0.5);
  uint32_t max_len = s->buf_cap - s->seam - 1u;
  if (len > max_len) len = max_len;
  if (len < 4u * s->seam) len = 4u * s->seam;
  v->pre = s->seam;
  v->len = len;
  v->pos = 0;
  v->origin = now - (uint64_t)len - (uint64_t)v->pre;
  v->copied = 0;
  v->total = v->pre + len;
  v->target = 1.0f;
  s->cur = vi;
  s->state = 2;
  s->div = div;
  s->steps = 0;
  s->engage_beat = beat;
}

static void exit_all(ObFXStutter *s) {
  for (int k = 0; k < OB_FX_STUTTER_VOICES; ++k) s->v[k].target = 0.0f;
}

void ob_fx_stutter_process(ObFXStutter *s, float *left, float *right, uint32_t n,
                           const ObFXContext *ctx) OB_REALTIME {
  const float *p = ctx->p;
  const int on = p[OB_FX_STUTTER_ACTIVE] >= 0.5f;
  const int start_div = (int)p[OB_FX_STUTTER_START_DIV];
  const int end_div = (int)p[OB_FX_STUTTER_END_DIV];
  const int tighten = p[OB_FX_STUTTER_TIGHTEN] >= 0.5f;
  const float t_mix = p[OB_FX_STUTTER_MIX];
  const uint32_t mask = s->ring_mask;

  if (on && !s->param_on && s->state == 0) s->state = 1;
  if (!on && s->param_on) {
    if (s->state == 2) exit_all(s);
    s->state = 0;
  }
  s->param_on = on;

  for (uint32_t i = 0; i < n; ++i) {
    const uint64_t now = ctx->start + i;
    const float xl = left[i], xr = right[i];
    s->ring[0][(uint32_t)now & mask] = xl;
    s->ring[1][(uint32_t)now & mask] = xr;

    double beat = ob_fx_clock_beat(ctx->clock, now);
    int64_t grid = (int64_t)floor(beat * 4.0 + 1e-7);
    int crossed = grid != s->last_grid;
    s->last_grid = grid;
    if (s->state == 1 && crossed) engage(s, now, start_div, beat, ctx->clock);

    s->mix = ob_fx_smooth(s->mix, t_mix, s->a_mix, 1e-6f);

    float loop_l = 0.0f, loop_r = 0.0f, gsum = 0.0f;
    for (int k = 0; k < OB_FX_STUTTER_VOICES; ++k) {
      ObFXStutterVoice *v = &s->v[k];
      if (v->len == 0u) continue;
      if (v->gain < v->target) {
        v->gain += s->fade_inc;
        if (v->gain > v->target) v->gain = v->target;
      } else if (v->gain > v->target) {
        v->gain -= s->fade_inc;
        if (v->gain < v->target) v->gain = v->target;
      }
      for (uint32_t c = 0; c < STUTTER_COPY_PER_SAMPLE && v->copied < v->total; ++c) {
        uint32_t idx = (uint32_t)(v->origin + v->copied) & mask;
        v->buf[0][v->copied] = s->ring[0][idx];
        v->buf[1][v->copied] = s->ring[1][idx];
        v->copied++;
      }
      float vl, vr;
      voice_sample(s, v, &vl, &vr);
      float g = v->gain;
      float gs = g * g * (3.0f - 2.0f * g);
      loop_l += gs * vl;
      loop_r += gs * vr;
      gsum += gs;

      if (++v->pos >= v->len) {
        v->pos = 0;
        if (k == s->cur && s->state == 2 && tighten && s->div < end_div && s->div < 4 &&
            (v->len >> 1) >= 4u * v->pre) {
          double elapsed = ob_fx_clock_beat(ctx->clock, now + 1u) - s->engage_beat;
          uint32_t beats = (uint32_t)floor(elapsed + 1e-6);
          if (s->steps < beats) {
            s->steps++;
            s->div++;
            v->len >>= 1;  // new slice = the first half of the current slice
          }
        }
      }
      if (v->gain <= 0.0f && v->target <= 0.0f) v->len = 0u;  // voice finished
    }

    if (gsum > 0.0f) {
      const float mix = s->mix;
      const float m = mix * (gsum < 1.0f ? gsum : 1.0f);
      left[i] = xl * (1.0f - m) + loop_l * mix;
      right[i] = xr * (1.0f - m) + loop_r * mix;
    }
  }
}
