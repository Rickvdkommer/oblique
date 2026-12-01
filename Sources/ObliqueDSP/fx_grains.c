// Oblique FX: grain cloud.
//
// A 6 s (power-of-two) stereo ring records the stutter output continuously.
// A fixed pool of 64 grains is scheduled per sample with jittered,
// exponential (Poisson-like) inter-onset times. Each grain has a Hann window,
// a random length around GRAIN_SIZE, a random start behind the write head
// (never allowing a 2x grain to overtake the write head), an optional octave
// jump (rate 2 or 0.5) and a random pan. GRAIN_AMOUNT is an equal-power
// dry/wet crossfade; at exactly 0 the stage is an exact bypass.

#include "fx_internal.h"
#include "fx_util.h"

#include <stdlib.h>

#define GRAIN_RING_SECONDS 6.0
#define GRAIN_MAKEUP 1.5f
#define GRAIN_PAN_WIDTH 0.8f
#define GRAIN_OCTAVE_UP_WEIGHT 0.6f

enum { MODE_UNITY = 0, MODE_UP = 1, MODE_DOWN = 2 };

int ob_fx_grains_alloc(ObFXGrains *g, float fs) {
  memset(g, 0, sizeof *g);
  g->fs = fs;
  uint32_t ring = ob_fx_pow2_at_least(GRAIN_RING_SECONDS * fs);
  g->mask = ring - 1u;
  for (int c = 0; c < 2; ++c) {
    g->ring[c] = (float *)calloc(ring, sizeof(float));
    if (!g->ring[c]) return 0;
  }
  for (int i = 0; i < OB_FX_HANN_SIZE + 2; ++i)
    g->hann[i] = 0.5f - 0.5f * cosf(OB_FX_TWO_PI * (float)i / (float)OB_FX_HANN_SIZE);
  g->hann[OB_FX_HANN_SIZE] = 0.0f;
  g->a_amount = ob_fx_smooth_coef(0.2f, fs);
  g->a_norm = ob_fx_smooth_coef(0.1f, fs);
  return 1;
}

void ob_fx_grains_free(ObFXGrains *g) {
  for (int c = 0; c < 2; ++c) {
    free(g->ring[c]);
    g->ring[c] = NULL;
  }
}

static float target_norm(const float *p) {
  float overlap = p[OB_FX_GRAIN_DENSITY] * p[OB_FX_GRAIN_SIZE] * 0.001f;
  return GRAIN_MAKEUP / sqrtf(overlap > 1.0f ? overlap : 1.0f);
}

void ob_fx_grains_clear(ObFXGrains *g, const float *p) OB_REALTIME {
  for (int c = 0; c < 2; ++c) ob_fx_zero(g->ring[c], (size_t)g->mask + 1u);
  g->n = 0;
  g->countdown = 0.0f;
  g->amount = p[OB_FX_GRAIN_AMOUNT];
  g->norm = target_norm(p);
  g->rng = 0x9E3779B9u;
  g->key_amount = g->amount;
  ob_fx_equal_power(g->amount, &g->dry_g, &g->wet_g);
}

static void spawn(ObFXGrains *g, uint64_t now, float size_s, float spread, float pitch) {
  if (g->n >= OB_FX_MAX_GRAINS) return;  // pool full: drop
  uint32_t *rng = &g->rng;
  float len_f = size_s * g->fs * (0.85f + 0.3f * ob_fx_rng_uniform(rng));
  uint32_t len = len_f > 16.0f ? (uint32_t)len_f : 16u;
  uint32_t mode = MODE_UNITY;
  float rate = 1.0f;
  if (ob_fx_rng_uniform(rng) < pitch) {
    if (ob_fx_rng_uniform(rng) < GRAIN_OCTAVE_UP_WEIGHT) {
      mode = MODE_UP;
      rate = 2.0f;
    } else {
      mode = MODE_DOWN;
      rate = 0.5f;
    }
  }
  // Distance behind the write head: grain length * rate keeps a 2x grain
  // behind the write head for its whole life; spread adds position jitter.
  float back = (float)len * rate + ob_fx_rng_uniform(rng) * spread * g->fs + 4.0f;
  ObFXGrain *gr = &g->g[g->n++];
  gr->ipos = (int64_t)now - (int64_t)back;
  gr->half = 0;
  gr->mode = mode;
  gr->len = len;
  gr->age = 0;
  gr->winc = (float)OB_FX_HANN_SIZE / (float)len;
  float pan = ob_fx_rng_bipolar(rng) * GRAIN_PAN_WIDTH;
  float th = (pan + 1.0f) * (OB_FX_PI * 0.25f);
  gr->gl = cosf(th) * 1.41421356f;
  gr->gr = sinf(th) * 1.41421356f;
}

void ob_fx_grains_process(ObFXGrains *g, float *left, float *right, uint32_t n,
                          const ObFXContext *ctx) OB_REALTIME {
  const float *p = ctx->p;
  const float t_amount = p[OB_FX_GRAIN_AMOUNT];
  const float size_s = p[OB_FX_GRAIN_SIZE] * 0.001f;
  const float density = p[OB_FX_GRAIN_DENSITY];
  const float spread = p[OB_FX_GRAIN_SPREAD];
  const float pitch = p[OB_FX_GRAIN_PITCH];
  const float t_norm = target_norm(p);
  const float mean_interval = g->fs / density;
  const uint32_t mask = g->mask;
  const float *rl = g->ring[0];
  const float *rr = g->ring[1];

  for (uint32_t i = 0; i < n; ++i) {
    const uint64_t now = ctx->start + i;
    const float xl = left[i], xr = right[i];
    g->ring[0][(uint32_t)now & mask] = xl;
    g->ring[1][(uint32_t)now & mask] = xr;

    g->amount = ob_fx_smooth(g->amount, t_amount, g->a_amount, 2e-4f);
    if (g->amount <= 0.0f && g->n == 0u) continue;  // exact bypass
    g->norm = ob_fx_smooth(g->norm, t_norm, g->a_norm, 1e-6f);

    if (g->amount > 0.0f) {
      g->countdown -= 1.0f;
      if (g->countdown <= 0.0f) {
        spawn(g, now, size_s, spread, pitch);
        // Exponential inter-onset time with a floor: irregular, never buzzing.
        float u = ob_fx_rng_uniform(&g->rng);
        float e = -logf(1.0f - u);
        g->countdown += mean_interval * (0.25f + 0.75f * e);
      }
    }

    float wl = 0.0f, wr = 0.0f;
    uint32_t k = 0;
    while (k < g->n) {
      ObFXGrain *gr = &g->g[k];
      float wp = (float)gr->age * gr->winc;
      uint32_t wi = (uint32_t)wp;
      if (wi > OB_FX_HANN_SIZE - 1u) wi = OB_FX_HANN_SIZE - 1u;
      float wf = wp - (float)wi;
      float w = g->hann[wi] + wf * (g->hann[wi + 1u] - g->hann[wi]);

      const int64_t ip = gr->ipos;
      float sl, sr;
      if (gr->mode == MODE_UNITY) {
        uint32_t a = (uint32_t)ip & mask;
        sl = rl[a];
        sr = rr[a];
        gr->ipos += 1;
      } else if (gr->mode == MODE_UP) {
        // 2x read with a [1 2 1]/4 kernel against aliasing.
        uint32_t a0 = (uint32_t)(ip - 1) & mask, a1 = (uint32_t)ip & mask,
                 a2 = (uint32_t)(ip + 1) & mask;
        sl = 0.25f * (rl[a0] + 2.0f * rl[a1] + rl[a2]);
        sr = 0.25f * (rr[a0] + 2.0f * rr[a1] + rr[a2]);
        gr->ipos += 2;
      } else {
        uint32_t a1 = (uint32_t)ip & mask;
        if (gr->half) {
          uint32_t a0 = (uint32_t)(ip - 1) & mask, a2 = (uint32_t)(ip + 1) & mask,
                   a3 = (uint32_t)(ip + 2) & mask;
          sl = (9.0f * (rl[a1] + rl[a2]) - (rl[a0] + rl[a3])) * (1.0f / 16.0f);
          sr = (9.0f * (rr[a1] + rr[a2]) - (rr[a0] + rr[a3])) * (1.0f / 16.0f);
          gr->half = 0;
          gr->ipos += 1;
        } else {
          sl = rl[a1];
          sr = rr[a1];
          gr->half = 1;
        }
      }
      wl += w * gr->gl * sl;
      wr += w * gr->gr * sr;
      if (++gr->age >= gr->len) {
        g->g[k] = g->g[--g->n];  // swap-remove; re-examine slot k
        continue;
      }
      ++k;
    }

    if (g->amount != g->key_amount) {
      ob_fx_equal_power(g->amount, &g->dry_g, &g->wet_g);
      g->key_amount = g->amount;
    }
    const float wg = g->wet_g * g->norm;
    left[i] = xl * g->dry_g + wl * wg;
    right[i] = xr * g->dry_g + wr * wg;
  }
}
