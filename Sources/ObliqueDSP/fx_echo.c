// Oblique FX: tape echo.
//
// Stereo delay (up to 4 s at any sample rate) read with Hermite interpolation.
// The delay time glides like tape (two cascaded one-poles plus a slew limit on
// the read-head speed), wow (~0.5 Hz, with slow random drift) and flutter
// (~6 Hz) modulate the read position. The feedback path runs through a slight
// stereo cross-feed (a small rotation), a ~100 Hz high-pass (DC block), the
// ECHO_TONE low-pass and tanh saturation, so feedback up to 1.15 stays bounded.

#include "fx_internal.h"
#include "fx_util.h"

#include <stdlib.h>

#define ECHO_MAX_SECONDS 4.0
#define ECHO_MIN_SECONDS 0.02
#define ECHO_WOW_HZ 0.5f
#define ECHO_FLUTTER_HZ 6.0f
#define ECHO_WOW_DEPTH_S 0.0018f       // peak delay deviation at ECHO_WOW = 1
#define ECHO_FLUTTER_DEPTH_S 0.00008f
// Cross-feed as a small rotation of the (L, R) vector per pass: orthogonal, so
// the loop gain does not depend on how correlated the channels are (a plain
// L/R blend would lose ~1.7 dB per pass on decorrelated material and stop
// feedback > 1 from ever running away). Repeats slowly swirl across the field.
#define ECHO_XFEED_C 0.99500417f       // cos(0.1)
#define ECHO_XFEED_S 0.09983342f       // sin(0.1)
#define ECHO_SAT 1.5f                  // tanh headroom
#define ECHO_HP_HZ 100.0f
#define ECHO_HOLD_SECONDS 4.06         // longer than any readable delay
#define ECHO_TIME_TAU 0.12f            // per smoothing stage
#define ECHO_MAX_SLEW 0.4f             // read-head speed stays within 0.6x..1.4x

double ob_fx_echo_target_seconds(const float *p, float tempo) OB_REALTIME {
  double t;
  if (p[OB_FX_ECHO_SYNC] >= 0.5f) {
    int d = (int)p[OB_FX_ECHO_DIVISION];
    d = d < 0 ? 0 : (d > 7 ? 7 : d);
    double bpm = tempo > 1.0f ? (double)tempo : 72.0;
    t = (double)ob_fx_echo_div_beats[d] * 60.0 / bpm;
  } else {
    t = (double)p[OB_FX_ECHO_TIME] * 0.001;
  }
  if (t < ECHO_MIN_SECONDS) t = ECHO_MIN_SECONDS;
  if (t > ECHO_MAX_SECONDS) t = ECHO_MAX_SECONDS;
  return t;
}

int ob_fx_echo_alloc(ObFXEcho *e, float fs) {
  memset(e, 0, sizeof *e);
  e->fs = fs;
  uint32_t len = ob_fx_pow2_at_least((ECHO_MAX_SECONDS + 0.05) * fs + 8.0);
  e->mask = len - 1u;
  for (int c = 0; c < 2; ++c) {
    e->buf[c] = (float *)calloc(len, sizeof(float));
    if (!e->buf[c]) return 0;
  }
  e->a_time = ob_fx_smooth_coef(ECHO_TIME_TAU, fs);
  e->slew = ECHO_MAX_SLEW;
  e->a_fb = ob_fx_smooth_coef(0.15f, fs);
  e->a_mix = ob_fx_smooth_coef(0.2f, fs);
  e->a_tone = ob_fx_smooth_coef(0.05f, fs);
  e->hp_c = 1.0f - expf(-OB_FX_TWO_PI * ECHO_HP_HZ / fs);
  e->wow_inc = ECHO_WOW_HZ / fs;
  e->flut_inc = ECHO_FLUTTER_HZ / fs;
  e->hold = (uint32_t)(ECHO_HOLD_SECONDS * fs);
  e->max_delay = (float)(ECHO_MAX_SECONDS * fs) + ECHO_WOW_DEPTH_S * fs + 4.0f;
  return 1;
}

void ob_fx_echo_free(ObFXEcho *e) {
  for (int c = 0; c < 2; ++c) {
    free(e->buf[c]);
    e->buf[c] = NULL;
  }
}

static void mix_gains(float mix, float *dry, float *wet) {
  // Wet is added on top of an untouched dry up to mix 0.5; above that the dry
  // fades out equal-power while the wet reaches unity.
  *wet = mix <= 0.0f ? 0.0f : sinf(mix * OB_FX_HALF_PI);
  *dry = mix <= 0.5f ? 1.0f : cosf((mix - 0.5f) * OB_FX_PI);
}

static void update_tone(ObFXEcho *e) {
  e->tone_c = 1.0f - expf(-OB_FX_TWO_PI * exp2f(e->ltone) / e->fs);
  e->key_tone = e->ltone;
}

void ob_fx_echo_clear(ObFXEcho *e, const float *p, const ObFXClock *clock) OB_REALTIME {
  for (int c = 0; c < 2; ++c) ob_fx_zero(e->buf[c], (size_t)e->mask + 1u);
  e->w = 0;
  double d = ob_fx_echo_target_seconds(p, clock->tempo) * (double)e->fs;
  e->d1 = e->d2 = d;
  e->fb = p[OB_FX_ECHO_FEEDBACK];
  e->mix = p[OB_FX_ECHO_MIX];
  e->wow = p[OB_FX_ECHO_WOW];
  e->ltone = log2f(p[OB_FX_ECHO_TONE]);
  update_tone(e);
  e->hp_s[0] = e->hp_s[1] = e->lp_s[0] = e->lp_s[1] = 0.0f;
  e->wow_ph = 0.0f;
  e->flut_ph = 0.37f;
  e->drift = e->drift_target = 0.0f;
  e->drift_count = 0;
  e->rng = 0x2545F491u;
  e->quiet = e->hold;
  e->open = 0;
  e->key_mix = e->mix;
  mix_gains(e->mix, &e->dry_g, &e->wet_g);
  e->fresh = 1;
}

void ob_fx_echo_process(ObFXEcho *e, float *left, float *right, uint32_t n,
                        const ObFXContext *ctx) OB_REALTIME {
  const float *p = ctx->p;
  const double t_delay = ob_fx_echo_target_seconds(p, ctx->clock->tempo) * (double)e->fs;
  const float t_fb = p[OB_FX_ECHO_FEEDBACK];
  const float t_mix = p[OB_FX_ECHO_MIX];
  const float t_wow = p[OB_FX_ECHO_WOW];
  const float t_ltone = log2f(p[OB_FX_ECHO_TONE]);
  const uint32_t mask = e->mask;
  const uint32_t drift_period = (uint32_t)(0.5f * e->fs);
  const float drift_c = ob_fx_smooth_coef(0.8f, e->fs);
  float *bl = e->buf[0];
  float *br = e->buf[1];
  if (e->fresh) {
    // Cleared before the engine's tempo was known: start at the right delay, no glide.
    e->d1 = e->d2 = t_delay;
    e->fresh = 0;
  }

  for (uint32_t i = 0; i < n; ++i) {
    const float xl = left[i], xr = right[i];

    e->d1 += (double)e->a_time * (t_delay - e->d1);
    double dd = (double)e->a_time * (e->d1 - e->d2);
    if (dd > (double)e->slew) dd = (double)e->slew;
    if (dd < -(double)e->slew) dd = -(double)e->slew;
    e->d2 += dd;
    e->fb = ob_fx_smooth(e->fb, t_fb, e->a_fb, 1e-6f);
    e->mix = ob_fx_smooth(e->mix, t_mix, e->a_mix, 1e-6f);
    e->wow = ob_fx_smooth(e->wow, t_wow, e->a_fb, 1e-6f);
    e->ltone = ob_fx_smooth(e->ltone, t_ltone, e->a_tone, 1e-5f);
    if (e->ltone != e->key_tone) update_tone(e);
    if (e->mix != e->key_mix) {
      mix_gains(e->mix, &e->dry_g, &e->wet_g);
      e->key_mix = e->mix;
    }

    const float in_lvl = ob_fx_maxf(fabsf(xl), fabsf(xr));
    if (!(in_lvl <= OB_FX_SILENCE)) {
      e->quiet = 0;
      e->open = 1;
    }
    if (!e->open) {
      left[i] = xl * e->dry_g;
      right[i] = xr * e->dry_g;
      continue;
    }

    // Wow (with slow random rate drift) and flutter.
    if (++e->drift_count >= drift_period) {
      e->drift_count = 0;
      e->drift_target = ob_fx_rng_bipolar(&e->rng);
    }
    e->drift += drift_c * (e->drift_target - e->drift);
    e->wow_ph += e->wow_inc * (1.0f + 0.3f * e->drift);
    if (e->wow_ph >= 1.0f) e->wow_ph -= 1.0f;
    e->flut_ph += e->flut_inc * (1.0f + 0.1f * e->drift);
    if (e->flut_ph >= 1.0f) e->flut_ph -= 1.0f;
    const float depth = e->wow * e->fs;
    float wph_r = e->wow_ph + 0.25f;
    if (wph_r >= 1.0f) wph_r -= 1.0f;
    float fph_r = e->flut_ph + 0.4f;
    if (fph_r >= 1.0f) fph_r -= 1.0f;
    const float mod_l = depth * (ECHO_WOW_DEPTH_S * sinf(OB_FX_TWO_PI * e->wow_ph) +
                                 ECHO_FLUTTER_DEPTH_S * sinf(OB_FX_TWO_PI * e->flut_ph));
    const float mod_r = depth * (ECHO_WOW_DEPTH_S * sinf(OB_FX_TWO_PI * wph_r) +
                                 ECHO_FLUTTER_DEPTH_S * sinf(OB_FX_TWO_PI * fph_r));
    double dl = e->d2 + (double)mod_l;
    double dr = e->d2 + (double)mod_r;
    if (dl < 4.0) dl = 4.0;
    if (dr < 4.0) dr = 4.0;
    if (dl > (double)e->max_delay) dl = (double)e->max_delay;
    if (dr > (double)e->max_delay) dr = (double)e->max_delay;

    const double wpos = (double)e->w;
    const float yl = ob_fx_ring_read(bl, mask, wpos - dl);
    const float yr = ob_fx_ring_read(br, mask, wpos - dr);

    // Feedback path: cross-feed -> DC-blocking high-pass -> tone low-pass -> tanh.
    float fl = ECHO_XFEED_C * yl + ECHO_XFEED_S * yr;
    float fr = ECHO_XFEED_C * yr - ECHO_XFEED_S * yl;
    e->hp_s[0] += e->hp_c * (fl - e->hp_s[0]);
    e->hp_s[1] += e->hp_c * (fr - e->hp_s[1]);
    fl -= e->hp_s[0];
    fr -= e->hp_s[1];
    e->lp_s[0] += e->tone_c * (fl - e->lp_s[0]);
    e->lp_s[1] += e->tone_c * (fr - e->lp_s[1]);
    const float wl = ECHO_SAT * tanhf((xl + e->fb * e->lp_s[0]) * (1.0f / ECHO_SAT));
    const float wr = ECHO_SAT * tanhf((xr + e->fb * e->lp_s[1]) * (1.0f / ECHO_SAT));
    bl[(uint32_t)e->w & mask] = wl;
    br[(uint32_t)e->w & mask] = wr;
    e->w++;

    left[i] = xl * e->dry_g + yl * e->wet_g;
    right[i] = xr * e->dry_g + yr * e->wet_g;

    // Tail gate: once everything readable is below -140 dBFS, stop (exact zeros).
    float lvl = ob_fx_maxf(ob_fx_maxf(fabsf(yl), fabsf(yr)), ob_fx_maxf(fabsf(wl), fabsf(wr)));
    if (!(ob_fx_maxf(lvl, in_lvl) <= OB_FX_SILENCE)) {
      e->quiet = 0;
    } else if (++e->quiet >= e->hold) {
      e->open = 0;
      e->hp_s[0] = e->hp_s[1] = e->lp_s[0] = e->lp_s[1] = 0.0f;
    }
  }
}
