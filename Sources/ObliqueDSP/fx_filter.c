// Oblique FX: master filter.
// Zavalishin TPT 4-pole ladder (zero-delay feedback) with tanh in the feedback
// path, a gentle tanh drive stage in front, mild passband compensation, and a
// crossfade to the (driven) input over the top of the cutoff range so that the
// filter is exactly transparent at its default of 20 kHz.

#include "fx_internal.h"
#include "fx_util.h"

#define LADDER_K_MAX 3.85f            // just below self-oscillation (4)
#define BYPASS_LO 13.9657843f         // log2(16000): ladder fully in below this
#define BYPASS_HI 14.2732120f         // log2(19800): ladder fully out above this

void ob_fx_filter_init(ObFXFilter *f, float fs) {
  memset(f, 0, sizeof *f);
  f->fs = fs;
  f->a_fc = ob_fx_smooth_coef(0.030f, fs);
  f->a_rd = ob_fx_smooth_coef(0.050f, fs);
  f->lfc_max = log2f(0.45f * fs);
}

static void update_coefs(ObFXFilter *f) {
  float lfc = f->lfc < f->lfc_max ? f->lfc : f->lfc_max;
  float fc = exp2f(lfc);
  float g = tanf(OB_FX_PI * fc / f->fs);
  f->beta = 1.0f / (1.0f + g);
  f->G = g * f->beta;
  f->G2 = f->G * f->G;
  f->G3 = f->G2 * f->G;
  f->G4 = f->G2 * f->G2;
  float x = (f->lfc - BYPASS_LO) * (1.0f / (BYPASS_HI - BYPASS_LO));
  x = ob_fx_clampf(x, 0.0f, 1.0f);
  x = x * x * (3.0f - 2.0f * x);
  f->wet = 1.0f - x;
  f->key_lfc = f->lfc;
}

static void update_drive(ObFXFilter *f) {
  // Unity small-signal gain while pre <= 1: drive 0 -> tanh(0.25x)/0.25 (clean,
  // -0.14 dB on a 0.9 sine), default 0.1 -> gentle (-0.3 dB), 0.5 -> warm,
  // 1 -> 8x into tanh with sqrt makeup (about +9 dB, heavy saturation).
  float pre = 0.25f * exp2f(5.0f * f->drive);
  float makeup = pre > 1.0f ? sqrtf(pre) : 1.0f;
  f->pre = pre;
  f->post = makeup / pre;
  f->key_drive = f->drive;
}

void ob_fx_filter_clear(ObFXFilter *f, const float *p) OB_REALTIME {
  memset(f->s, 0, sizeof f->s);
  f->lfc = log2f(p[OB_FX_FILTER_CUTOFF]);
  f->res = p[OB_FX_FILTER_RESONANCE];
  f->drive = p[OB_FX_FILTER_DRIVE];
  update_coefs(f);
  update_drive(f);
  f->ladder_live = 0;
}

// One ladder sample. The feedback tanh is linearised around the linear
// zero-delay estimate (tanh(y) ~= t * y), which keeps the solve explicit and
// unconditionally stable because 0 < t <= 1.
static inline float ladder_tick(float *s, float x, float k, const ObFXFilter *f) {
  const float G = f->G;
  const float G4 = f->G4;
  float S = f->beta * (f->G3 * s[0] + f->G2 * s[1] + G * s[2] + s[3]);
  float num = G4 * x + S;
  float lin = num / (1.0f + k * G4);
  float t = 1.0f;
  if (fabsf(lin) > 1e-4f) t = tanhf(lin) / lin;
  float kt = k * t;
  float y4 = num / (1.0f + kt * G4);
  float u = x - kt * y4;
  float v = G * (u - s[0]);
  float y = v + s[0];
  s[0] = y + v;
  v = G * (y - s[1]);
  y = v + s[1];
  s[1] = y + v;
  v = G * (y - s[2]);
  y = v + s[2];
  s[2] = y + v;
  v = G * (y - s[3]);
  y = v + s[3];
  s[3] = y + v;
  return y;
}

void ob_fx_filter_process(ObFXFilter *f, float *left, float *right, uint32_t n,
                          const ObFXContext *ctx) OB_REALTIME {
  const float *p = ctx->p;
  const float t_lfc = log2f(p[OB_FX_FILTER_CUTOFF]);
  const float t_res = p[OB_FX_FILTER_RESONANCE];
  const float t_drive = p[OB_FX_FILTER_DRIVE];

  for (uint32_t i = 0; i < n; ++i) {
    f->lfc = ob_fx_smooth(f->lfc, t_lfc, f->a_fc, 1e-5f);
    f->res = ob_fx_smooth(f->res, t_res, f->a_rd, 1e-6f);
    f->drive = ob_fx_smooth(f->drive, t_drive, f->a_rd, 1e-6f);
    if (f->lfc != f->key_lfc) update_coefs(f);
    if (f->drive != f->key_drive) update_drive(f);

    float xl = tanhf(f->pre * left[i]) * f->post;
    float xr = tanhf(f->pre * right[i]) * f->post;
    const float wet = f->wet;
    if (wet <= 0.0f) {
      if (f->ladder_live) {
        memset(f->s, 0, sizeof f->s);
        f->ladder_live = 0;
      }
      left[i] = xl;
      right[i] = xr;
      continue;
    }
    f->ladder_live = 1;
    float k = LADDER_K_MAX * f->res;
    float comp = 1.0f + k * (1.0f - 0.35f * k * (1.0f / LADDER_K_MAX));
    float yl = ladder_tick(f->s[0], xl * comp, k, f);
    float yr = ladder_tick(f->s[1], xr * comp, k, f);
    left[i] = xl + wet * (yl - xl);
    right[i] = xr + wet * (yr - xr);

    // Tiny-state flush on an absolute-time grid (block-size independent).
    if (((ctx->start + i) & 63u) == 0) {
      for (int c = 0; c < 2; ++c)
        for (int j = 0; j < 4; ++j) f->s[c][j] = ob_fx_flush(f->s[c][j]);
    }
  }
}
