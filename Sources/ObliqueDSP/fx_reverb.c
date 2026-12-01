// Oblique FX: reverb.
//
// 4 input allpass diffusers per channel (decorrelated L/R lengths) feed an
// 8-line FDN with a Householder feedback matrix. Line lengths scale with
// REVERB_SIZE through a slewed read position (no clicks, a gentle Doppler
// glide while the size moves). Every line has slow fractional modulation at
// its own rate, a short lossless allpass inside the loop (denser modes, no
// metallic ringing even at small sizes), a one-pole damping low-pass and an
// RT60-derived gain (computed over the line + allpass delay).
//
// Freeze fades the input, damping, modulation and shimmer out over ~100 ms and
// glides every line onto an integer length; once fully frozen the loop is
// integer delays + orthogonal matrix + gain 1.0 exactly, i.e. lossless.
//
// Shimmer: tank output -> 300 Hz high-pass -> 7 kHz low-pass (3 poles, before
// the shifter so the 2x read does not alias) -> octave-up two-tap shifter with
// complementary sin^2/cos^2 windows and jittered tap positions -> soft clip
// -> back into the tank input. Its gain is scaled by the tank's steady-state
// gain so each octave generation is quieter than the last, even at decay 60.

#include "fx_internal.h"
#include "fx_util.h"

#include <stdlib.h>

static const float kBaseMs[OB_FX_REV_LINES] = {47.3f, 59.9f, 71.3f, 83.7f,
                                               97.1f, 113.9f, 131.3f, 157.7f};
static const float kApMs[2][OB_FX_REV_AP] = {{4.771f, 3.595f, 12.735f, 9.307f},
                                             {4.993f, 3.793f, 13.137f, 8.887f}};
static const float kLapMs[OB_FX_REV_LINES] = {7.3f, 11.1f, 5.9f, 13.7f,
                                              8.9f, 6.7f, 12.3f, 9.7f};
#define REV_LAP_G 0.5f                  // in-loop allpass coefficient
static const float kApGain[OB_FX_REV_AP] = {0.75f, 0.75f, 0.625f, 0.625f};
static const float kModHz[OB_FX_REV_MODS] = {0.23f, 0.31f, 0.37f, 0.43f,
                                             0.53f, 0.61f, 0.71f, 0.83f};
static const float kInSign[OB_FX_REV_LINES] = {1, -1, 1, -1, 1, -1, 1, -1};
static const float kOutL[OB_FX_REV_LINES] = {1, -1, 1, -1, 1, -1, 1, -1};
static const float kOutR[OB_FX_REV_LINES] = {1, 1, -1, -1, 1, 1, -1, -1};

#define REV_MOD_DEPTH_S 0.0020f        // peak modulation at REVERB_MOD = 1 (0.6 ms at 0.3)
#define REV_FREEZE_SECONDS 0.1f
#define REV_SCALE_MIN 0.25f             // size 0 -> 25 % of the base lengths
#define REV_SCALE_SLEW 0.15f            // size-scale units per second (<= ~2.4 % pitch glide)
#define REV_WET_EXP 0.35f               // partial steady-state level compensation
#define REV_SHIMMER_MAX 0.5f
#define REV_SHIMMER_K 3.0f              // shimmer gain = 0.5 * shimmer * min(1, K * sqrt(tank loss))
#define REV_SH_HP_HZ 300.0f
#define REV_SH_LP_HZ 7000.0f
#define REV_PS_WINDOW_S 0.1f
#define REV_PS_JITTER_S 0.008f
#define REV_CTL_MASK 15u

int ob_fx_reverb_alloc(ObFXReverb *r, float fs) {
  memset(r, 0, sizeof *r);
  r->fs = fs;
  for (int c = 0; c < 2; ++c) {
    for (int k = 0; k < OB_FX_REV_AP; ++k) {
      uint32_t len = (uint32_t)(kApMs[c][k] * 0.001f * fs + 0.5f);
      if (len < 1u) len = 1u;
      r->ap_len[c][k] = len;
      r->ap[c][k] = (float *)calloc(len, sizeof(float));
      if (!r->ap[c][k]) return 0;
    }
  }
  float max_ms = kBaseMs[OB_FX_REV_LINES - 1] + REV_MOD_DEPTH_S * 1000.0f + 2.0f;
  uint32_t line_len = ob_fx_pow2_at_least(max_ms * 0.001 * fs + 8.0);
  r->line_mask = line_len - 1u;
  for (int i = 0; i < OB_FX_REV_LINES; ++i) {
    r->line[i] = (float *)calloc(line_len, sizeof(float));
    if (!r->line[i]) return 0;
    r->base[i] = kBaseMs[i] * 0.001f * fs;
    r->lap_len[i] = (uint32_t)(kLapMs[i] * 0.001f * fs + 0.5f);
    r->lap[i] = (float *)calloc(r->lap_len[i], sizeof(float));
    if (!r->lap[i]) return 0;
  }
  uint32_t half = (uint32_t)(REV_PS_WINDOW_S * 0.5f * fs + 0.5f);
  r->ps_win = 2u * (half > 8u ? half : 8u);
  r->ps_jmax = (uint32_t)(REV_PS_JITTER_S * fs);
  uint32_t ps_len = ob_fx_pow2_at_least((double)(r->ps_win + r->ps_jmax) + 16.0);
  r->ps_mask = ps_len - 1u;
  r->ps = (float *)calloc(ps_len, sizeof(float));
  if (!r->ps) return 0;

  r->a_scale = ob_fx_smooth_coef(0.6f, fs);
  r->scale_slew = REV_SCALE_SLEW / fs;
  r->a_ctl = ob_fx_smooth_coef(0.1f, fs);
  r->a_mod = ob_fx_smooth_coef(0.2f, fs);
  r->a_mix = ob_fx_smooth_coef(0.2f, fs);
  r->fz_step = 1.0f / (REV_FREEZE_SECONDS * fs);
  for (int m = 0; m < OB_FX_REV_MODS; ++m) r->mod_inc[m] = kModHz[m] / fs;

  r->sh_hp_c = 1.0f - expf(-OB_FX_TWO_PI * REV_SH_HP_HZ / fs);
  float lp_hz = ob_fx_minf(REV_SH_LP_HZ, 0.2f * fs);
  r->sh_svf_g = tanf(OB_FX_PI * lp_hz / fs);
  r->sh_svf_k = 1.41421356f;
  r->sh_lp_c = 1.0f - expf(-OB_FX_TWO_PI * lp_hz / fs);
  r->hold = line_len + ps_len + (uint32_t)(0.05f * fs);
  return 1;
}

void ob_fx_reverb_free(ObFXReverb *r) {
  for (int c = 0; c < 2; ++c)
    for (int k = 0; k < OB_FX_REV_AP; ++k) {
      free(r->ap[c][k]);
      r->ap[c][k] = NULL;
    }
  for (int i = 0; i < OB_FX_REV_LINES; ++i) {
    free(r->line[i]);
    r->line[i] = NULL;
    free(r->lap[i]);
    r->lap[i] = NULL;
  }
  free(r->ps);
  r->ps = NULL;
}

static float size_to_scale(float size) { return REV_SCALE_MIN + (1.0f - REV_SCALE_MIN) * size; }

// Control-rate update of line gains, damping coefficients and output levels.
static void update_control(ObFXReverb *r) {
  if (r->scale == r->key_scale && r->decay == r->key_decay && r->damping == r->key_damping) return;
  r->key_scale = r->scale;
  r->key_decay = r->decay;
  r->key_damping = r->damping;
  const float fs = r->fs;
  float sum = 0.0f;
  for (int i = 0; i < OB_FX_REV_LINES; ++i) sum += r->base[i];
  const float lref = sum * (1.0f / OB_FX_REV_LINES) * r->scale;
  const float k = -6.90775528f / (r->decay * fs);  // ln(10^-3) per sample of RT60
  const float fc = 20000.0f * powf(1200.0f / 20000.0f, r->damping);
  const float flat = ob_fx_maxf(0.0f, 1.0f - r->damping * 10.0f);
  for (int i = 0; i < OB_FX_REV_LINES; ++i) {
    const float len = r->base[i] * r->scale;
    r->gain[i] = expf(k * (len + (float)r->lap_len[i]));
    float fci = fc * sqrtf(lref / len);
    float c = 1.0f - expf(-OB_FX_TWO_PI * ob_fx_minf(fci, 0.49f * fs) / fs);
    r->damp_c[i] = c + (1.0f - c) * flat;
  }
  const float gref = expf(k * lref);
  const float loss = ob_fx_maxf(1.0f - gref * gref, 1e-6f);
  r->wet_norm = powf(loss, REV_WET_EXP);                // == E^-0.35, E = 1/loss
  r->sh_norm = ob_fx_minf(1.0f, REV_SHIMMER_K * sqrtf(loss));
}

static void capture_freeze(ObFXReverb *r) {
  for (int i = 0; i < OB_FX_REV_LINES; ++i) {
    float len = r->base[i] * r->scale;
    int n = (int)lrintf(len);
    r->frozen_len[i] = n;
    r->frozen_off[i] = (float)n - len;
  }
}

void ob_fx_reverb_clear(ObFXReverb *r, const float *p) OB_REALTIME {
  for (int c = 0; c < 2; ++c)
    for (int k = 0; k < OB_FX_REV_AP; ++k) {
      ob_fx_zero(r->ap[c][k], r->ap_len[c][k]);
      r->ap_idx[c][k] = 0;
    }
  for (int i = 0; i < OB_FX_REV_LINES; ++i) {
    ob_fx_zero(r->line[i], (size_t)r->line_mask + 1u);
    ob_fx_zero(r->lap[i], r->lap_len[i]);
    r->lap_idx[i] = 0;
    r->damp_s[i] = 0.0f;
  }
  ob_fx_zero(r->ps, (size_t)r->ps_mask + 1u);
  r->w = 0;
  r->ps_w = 0;
  r->ps_cnt = 0;
  r->ps_jit[0] = r->ps_jit[1] = 0;
  r->sh_hp_s = r->sh_svf_s1 = r->sh_svf_s2 = r->sh_lp_s = r->sh_fb = 0.0f;
  for (int m = 0; m < OB_FX_REV_MODS; ++m) r->mod_ph[m] = 0.125f * (float)m;
  r->scale = size_to_scale(p[OB_FX_REVERB_SIZE]);
  r->decay = p[OB_FX_REVERB_DECAY];
  r->damping = p[OB_FX_REVERB_DAMPING];
  r->mod = p[OB_FX_REVERB_MOD];
  r->mix = p[OB_FX_REVERB_MIX];
  r->shimmer = p[OB_FX_REVERB_SHIMMER];
  r->fz = p[OB_FX_REVERB_FREEZE] >= 0.5f ? 1.0f : 0.0f;
  capture_freeze(r);
  r->key_scale = -1.0f;
  update_control(r);
  r->rng = 0x7F4A7C15u;
  r->quiet = r->hold;
  r->open = 0;
  r->key_mix = r->mix;
  ob_fx_equal_power(r->mix, &r->dry_g, &r->wet_g);
}

static inline float line_read_frac(const float *buf, uint32_t mask, uint64_t w, float delay) {
  return ob_fx_ring_read(buf, mask, (double)w - (double)delay);
}

void ob_fx_reverb_process(ObFXReverb *r, float *left, float *right, uint32_t n,
                          const ObFXContext *ctx) OB_REALTIME {
  const float *p = ctx->p;
  const float t_scale = size_to_scale(p[OB_FX_REVERB_SIZE]);
  const float t_decay = p[OB_FX_REVERB_DECAY];
  const float t_damping = p[OB_FX_REVERB_DAMPING];
  const float t_mod = p[OB_FX_REVERB_MOD];
  const float t_mix = p[OB_FX_REVERB_MIX];
  const float t_shimmer = p[OB_FX_REVERB_SHIMMER];
  const float t_fz = p[OB_FX_REVERB_FREEZE] >= 0.5f ? 1.0f : 0.0f;
  const uint32_t lmask = r->line_mask;
  const uint32_t pmask = r->ps_mask;
  const float mod_depth_s = REV_MOD_DEPTH_S * r->fs;
  const float out_scale = 0.35355339f;  // 1/sqrt(8)

  for (uint32_t i = 0; i < n; ++i) {
    const float xl = left[i], xr = right[i];

    // --- smoothing / control -------------------------------------------------
    r->decay = ob_fx_smooth(r->decay, t_decay, r->a_ctl, 1e-4f);
    r->damping = ob_fx_smooth(r->damping, t_damping, r->a_ctl, 1e-5f);
    r->mod = ob_fx_smooth(r->mod, t_mod, r->a_mod, 1e-6f);
    r->mix = ob_fx_smooth(r->mix, t_mix, r->a_mix, 1e-6f);
    r->shimmer = ob_fx_smooth(r->shimmer, t_shimmer, r->a_mix, 1e-6f);
    const float fz_prev = r->fz;
    if (r->fz < t_fz) {
      r->fz = ob_fx_minf(t_fz, r->fz + r->fz_step);
    } else if (r->fz > t_fz) {
      r->fz = ob_fx_maxf(t_fz, r->fz - r->fz_step);
    }
    if (fz_prev <= 0.0f && r->fz > 0.0f) capture_freeze(r);
    if (r->fz <= 0.0f && r->scale != t_scale) {
      float d = r->a_scale * (t_scale - r->scale);
      d = ob_fx_clampf(d, -r->scale_slew, r->scale_slew);
      r->scale += d;
      if (fabsf(t_scale - r->scale) < 1e-6f) r->scale = t_scale;
    }
    if (((ctx->start + i) & REV_CTL_MASK) == 0u) update_control(r);
    if (r->mix != r->key_mix) {
      ob_fx_equal_power(r->mix, &r->dry_g, &r->wet_g);
      r->key_mix = r->mix;
    }

    // --- gate ----------------------------------------------------------------
    const float in_lvl = ob_fx_maxf(ob_fx_maxf(fabsf(xl), fabsf(xr)), fabsf(r->sh_fb));
    if (!(in_lvl <= OB_FX_SILENCE)) {
      r->quiet = 0;
      r->open = 1;
    }
    if (!r->open) {
      left[i] = xl * r->dry_g;
      right[i] = xr * r->dry_g;
      continue;
    }

    const float fz = r->fz;
    const float live = 1.0f - fz;
    const int frozen = fz >= 1.0f;

    // --- input + diffusion ---------------------------------------------------
    float dl = xl + r->sh_fb;
    float dr = xr + r->sh_fb;
    for (int k = 0; k < OB_FX_REV_AP; ++k) {
      const float g = kApGain[k];
      float *bl = r->ap[0][k];
      uint32_t il = r->ap_idx[0][k];
      float zl = bl[il];
      float vl = dl + g * zl;
      dl = zl - g * vl;
      bl[il] = vl;
      r->ap_idx[0][k] = (il + 1u == r->ap_len[0][k]) ? 0u : il + 1u;
      float *br = r->ap[1][k];
      uint32_t ir = r->ap_idx[1][k];
      float zr = br[ir];
      float vr = dr + g * zr;
      dr = zr - g * vr;
      br[ir] = vr;
      r->ap_idx[1][k] = (ir + 1u == r->ap_len[1][k]) ? 0u : ir + 1u;
    }

    // --- FDN -----------------------------------------------------------------
    float out[OB_FX_REV_LINES];
    if (frozen) {
      for (int j = 0; j < OB_FX_REV_LINES; ++j)
        out[j] = r->line[j][(uint32_t)(r->w - (uint64_t)r->frozen_len[j]) & lmask];
    } else {
      float mod[OB_FX_REV_LINES] = {0};
      const float depth = r->mod * mod_depth_s * live;
      if (depth > 0.0f) {
        for (int m = 0; m < OB_FX_REV_MODS; ++m) {
          r->mod_ph[m] += r->mod_inc[m];
          if (r->mod_ph[m] >= 1.0f) r->mod_ph[m] -= 1.0f;
          mod[m] = depth * sinf(OB_FX_TWO_PI * r->mod_ph[m]);
        }
      }
      for (int j = 0; j < OB_FX_REV_LINES; ++j) {
        float len = r->base[j] * r->scale + r->frozen_off[j] * fz + mod[j];
        out[j] = line_read_frac(r->line[j], lmask, r->w, len);
      }
    }

    float y[OB_FX_REV_LINES];
    float sum = 0.0f;
    float tank_lvl = 0.0f;
    for (int j = 0; j < OB_FX_REV_LINES; ++j) {
      float *ab = r->lap[j];
      uint32_t ai = r->lap_idx[j];
      float z = ab[ai];
      float vv = out[j] + REV_LAP_G * z;
      out[j] = z - REV_LAP_G * vv;
      ab[ai] = vv;
      r->lap_idx[j] = (ai + 1u == r->lap_len[j]) ? 0u : ai + 1u;
    }
    for (int j = 0; j < OB_FX_REV_LINES; ++j) {
      float o = out[j];
      tank_lvl = ob_fx_maxf(tank_lvl, fabsf(o));
      float v;
      if (frozen) {
        v = o;
      } else {
        float c = r->damp_c[j] + (1.0f - r->damp_c[j]) * fz;
        r->damp_s[j] += c * (o - r->damp_s[j]);
        float g = r->gain[j] + (1.0f - r->gain[j]) * fz;
        v = r->damp_s[j] * g;
      }
      y[j] = v;
      sum += v;
    }
    const float h = 0.25f * sum;  // Householder: I - (2/N) 1 1^T
    const uint32_t wi = (uint32_t)r->w & lmask;
    for (int j = 0; j < OB_FX_REV_LINES; ++j) {
      float in = kInSign[j] * 0.5f * live * (j < 4 ? dl : dr);
      r->line[j][wi] = (y[j] - h) + in;
    }
    r->w++;

    float tl = 0.0f, tr = 0.0f;
    for (int j = 0; j < OB_FX_REV_LINES; ++j) {
      tl += kOutL[j] * out[j];
      tr += kOutR[j] * out[j];
    }
    tl *= out_scale;
    tr *= out_scale;

    // --- shimmer -------------------------------------------------------------
    const float sh_gain = REV_SHIMMER_MAX * r->shimmer * r->sh_norm * live;
    {
      float s = 0.70710678f * (tl + tr);  // energy-preserving mono sum
      r->sh_hp_s += r->sh_hp_c * (s - r->sh_hp_s);
      s -= r->sh_hp_s;
      const float g = r->sh_svf_g, kq = r->sh_svf_k;
      const float a1 = 1.0f / (1.0f + g * (g + kq));
      const float a2 = g * a1, a3 = g * a2;
      const float v3 = s - r->sh_svf_s2;
      const float v1 = a1 * r->sh_svf_s1 + a2 * v3;
      const float v2 = r->sh_svf_s2 + a2 * r->sh_svf_s1 + a3 * v3;
      r->sh_svf_s1 = 2.0f * v1 - r->sh_svf_s1;
      r->sh_svf_s2 = 2.0f * v2 - r->sh_svf_s2;
      r->sh_lp_s += r->sh_lp_c * (v2 - r->sh_lp_s);
      r->ps[(uint32_t)r->ps_w & pmask] = r->sh_lp_s;
      const uint64_t newest = r->ps_w;
      r->ps_w++;

      const uint32_t W = r->ps_win;
      const uint32_t ca = r->ps_cnt;
      float fb = 0.0f;
      if (sh_gain > 0.0f) {
        const uint32_t cb = (ca + W / 2u) % W;
        const uint32_t da = 2u + r->ps_jit[0] + (W - ca);
        const uint32_t db = 2u + r->ps_jit[1] + (W - cb);
        const float xa = r->ps[(uint32_t)(newest - da) & pmask];
        const float xb = r->ps[(uint32_t)(newest - db) & pmask];
        const float sa = sinf(OB_FX_PI * (float)ca / (float)W);
        const float wa = sa * sa;  // tap B gets 1 - wa (== cos^2)
        const float shifted = wa * xa + (1.0f - wa) * xb;
        fb = 0.5f * tanhf(2.0f * shifted) * sh_gain;
      }
      // A tap's jitter only changes where its window weight is zero.
      if (++r->ps_cnt >= W) {
        r->ps_cnt = 0;
        r->ps_jit[0] = (uint32_t)(ob_fx_rng_uniform(&r->rng) * (float)r->ps_jmax);
      }
      if (r->ps_cnt == W / 2u) r->ps_jit[1] = (uint32_t)(ob_fx_rng_uniform(&r->rng) * (float)r->ps_jmax);
      r->sh_fb = ob_fx_flush(fb);
    }

    const float wg = r->wet_g * r->wet_norm;
    left[i] = xl * r->dry_g + tl * wg;
    right[i] = xr * r->dry_g + tr * wg;

    // --- tail gate bookkeeping ----------------------------------------------
    if (!(ob_fx_maxf(tank_lvl, in_lvl) <= OB_FX_SILENCE)) {
      r->quiet = 0;
    } else if (++r->quiet >= r->hold) {
      r->open = 0;
      for (int j = 0; j < OB_FX_REV_LINES; ++j) r->damp_s[j] = 0.0f;
      r->sh_hp_s = r->sh_svf_s1 = r->sh_svf_s2 = r->sh_lp_s = r->sh_fb = 0.0f;
    }
  }
}
