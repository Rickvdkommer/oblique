// Oblique FX: internal state shared by fx.c and the effect modules.
// ObFX stays opaque to Swift (it holds C11 atomics).

#ifndef OB_FX_INTERNAL_H
#define OB_FX_INTERNAL_H

#include "ObliqueDSP.h"

#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>

// Anything below this absolute level (-140 dBFS) is treated as silence by the
// tail gates of the echo and reverb, so tails end in exact zeros.
#define OB_FX_SILENCE 1e-7f

// ---------------------------------------------------------------------------
// Tempo clock: beat(sample) = anchor_beat + (sample - anchor_sample) * bps.
// Integer sample indices keep it identical for every block size.

typedef struct ObFXClock {
  uint64_t anchor_sample;
  double anchor_beat;
  double beats_per_sample;
  double samples_per_beat;
  float tempo;
} ObFXClock;

static inline double ob_fx_clock_beat(const ObFXClock *c, uint64_t sample) {
  return c->anchor_beat + (double)(int64_t)(sample - c->anchor_sample) * c->beats_per_sample;
}

// Per-block context handed to the modules. Parameter targets are sampled once
// per block; every module smooths per sample.
typedef struct ObFXContext {
  const float *p;          // OB_FX_PARAM_COUNT targets
  const ObFXClock *clock;
  uint64_t start;          // absolute index of the block's first frame
} ObFXContext;

// ---------------------------------------------------------------------------
// Master filter: TPT 4-pole ladder

typedef struct ObFXFilter {
  float fs;
  float s[2][4];
  float lfc, res, drive;        // smoothed: log2(Hz), 0..1, 0..1
  float a_fc, a_rd;
  float key_lfc;                // lfc the coefficients below belong to
  float G, beta, G2, G3, G4;
  float wet;                    // ladder share (1 - top-end bypass)
  float lfc_max;
  float key_drive;
  float pre, post;              // drive stage gains
  int ladder_live;              // 0 while fully bypassed (states held at zero)
} ObFXFilter;

// ---------------------------------------------------------------------------
// Stutter

#define OB_FX_STUTTER_VOICES 2

typedef struct ObFXStutterVoice {
  float *buf[2];                // private copy of the latched slice (+ pre-roll)
  uint64_t origin;              // absolute ring index of buf[0]
  uint32_t pre;                 // pre-roll length == seam crossfade length
  uint32_t len;                 // current loop length
  uint32_t pos;                 // position within the loop
  uint32_t copied, total;
  float gain, target;
} ObFXStutterVoice;

typedef struct ObFXStutter {
  float fs;
  float *ring[2];
  uint32_t ring_mask;
  uint32_t buf_cap;
  ObFXStutterVoice v[OB_FX_STUTTER_VOICES];
  int cur;
  int state;                    // 0 idle, 1 waiting for the grid, 2 repeating
  int param_on;                 // last STUTTER_ACTIVE seen
  int64_t last_grid;
  int div;
  uint32_t steps;
  double engage_beat;
  float mix, a_mix;
  float fade_inc;               // voice gain ramp per sample (engage / exit)
  uint32_t seam;                // seam crossfade length
} ObFXStutter;

// ---------------------------------------------------------------------------
// Grain cloud

#define OB_FX_MAX_GRAINS 64
#define OB_FX_HANN_SIZE 1024

typedef struct ObFXGrain {
  int64_t ipos;                 // absolute ring position (integer part)
  uint32_t half;                // 1 when the position is ipos + 0.5
  uint32_t mode;                // 0: rate 1, 1: rate 2 (octave up), 2: rate 0.5
  float winc;                   // window table increment per sample
  float gl, gr;                 // pan gains
  uint32_t age, len;
} ObFXGrain;

typedef struct ObFXGrains {
  float fs;
  float *ring[2];
  uint32_t mask;
  ObFXGrain g[OB_FX_MAX_GRAINS];
  uint32_t n;
  float countdown;
  float amount, a_amount;
  float norm, a_norm;
  float key_amount, dry_g, wet_g;
  uint32_t rng;
  float hann[OB_FX_HANN_SIZE + 2];
} ObFXGrains;

// ---------------------------------------------------------------------------
// Tape echo

typedef struct ObFXEcho {
  float fs;
  float *buf[2];
  uint32_t mask;
  uint64_t w;
  double d1, d2;                // two-stage smoothed delay (samples)
  float a_time, slew;
  float fb, mix, wow, ltone;    // smoothed
  float a_fb, a_mix, a_tone;
  float key_tone, tone_c;
  float hp_c;
  float hp_s[2], lp_s[2];
  float wow_ph, flut_ph, wow_inc, flut_inc;
  float drift, drift_target;
  uint32_t drift_count;
  uint32_t rng;
  uint32_t quiet, hold;
  int open;
  int fresh;                    // just cleared: the first block snaps to the tempo's delay
  float max_delay;
  float key_mix, dry_g, wet_g;
} ObFXEcho;

// ---------------------------------------------------------------------------
// Reverb: 8-line FDN, shimmer, freeze

#define OB_FX_REV_LINES 8
#define OB_FX_REV_AP 4
#define OB_FX_REV_MODS OB_FX_REV_LINES  // every line is modulated

typedef struct ObFXReverb {
  float fs;
  float *ap[2][OB_FX_REV_AP];
  uint32_t ap_len[2][OB_FX_REV_AP];
  uint32_t ap_idx[2][OB_FX_REV_AP];
  float *line[OB_FX_REV_LINES];
  float *lap[OB_FX_REV_LINES];
  uint32_t lap_len[OB_FX_REV_LINES], lap_idx[OB_FX_REV_LINES];
  uint32_t line_mask;
  uint64_t w;
  float base[OB_FX_REV_LINES];  // line lengths in samples at size scale 1
  float scale, a_scale, scale_slew;
  float damp_s[OB_FX_REV_LINES];
  float gain[OB_FX_REV_LINES], damp_c[OB_FX_REV_LINES];
  float decay, damping, a_ctl;  // smoothed
  float mod, a_mod;
  float mod_ph[OB_FX_REV_MODS], mod_inc[OB_FX_REV_MODS];
  float mix, a_mix, shimmer;
  float fz, fz_step;
  int frozen_len[OB_FX_REV_LINES];
  float frozen_off[OB_FX_REV_LINES];
  float wet_norm, sh_norm;
  float key_scale, key_decay, key_damping;
  // shimmer: band limit -> octave-up shifter -> back into the tank input
  float *ps;
  uint32_t ps_mask;
  uint64_t ps_w;
  uint32_t ps_win, ps_cnt, ps_jmax;
  uint32_t ps_jit[2];
  float sh_hp_c, sh_hp_s;
  float sh_svf_g, sh_svf_k, sh_svf_s1, sh_svf_s2;
  float sh_lp_c, sh_lp_s;
  float sh_fb;
  uint32_t rng;
  uint32_t quiet, hold;
  int open;
  float key_mix, dry_g, wet_g;
} ObFXReverb;

// ---------------------------------------------------------------------------
// Output gain + look-ahead limiter

typedef struct ObFXLimiter {
  float fs;
  uint32_t la;                  // look-ahead samples
  float *dl[2];
  uint32_t dl_len, dl_idx;
  float *dq_val;
  uint64_t *dq_idx;
  uint32_t dq_cap, dq_head, dq_count;
  float *box;
  uint32_t box_idx;
  double box_sum;
  uint64_t n;
  float env, rel_c;
  float ceiling;
  float gain_db, a_gain, key_gain_db, gain_lin;
  float gr_peak;
} ObFXLimiter;

// ---------------------------------------------------------------------------

struct ObFX {
  _Atomic float target[OB_FX_PARAM_COUNT];
  _Atomic float meter[OB_FX_METER_COUNT];
  _Atomic uint32_t panic;
  _Atomic float tempo;          // last tempo seen, for the tail estimate
  double fs;
  uint32_t max_frames;
  int prepared;
  uint64_t sample;
  ObFXClock clock;
  ObFXFilter filter;
  ObFXStutter stutter;
  ObFXGrains grains;
  ObFXEcho echo;
  ObFXReverb reverb;
  ObFXLimiter limiter;
  float peak[2];
  uint32_t fade_pos, fade_len;
  uint32_t safety_trips;
};

// Division tables (beats).
extern const float ob_fx_stutter_div_beats[5];
extern const float ob_fx_echo_div_beats[8];

// Module entry points. *_alloc/*_free: control thread. *_clear zeroes all
// state and snaps smoothers to the given targets; it also runs on the render
// thread for panic and safety resets.
void ob_fx_filter_init(ObFXFilter *f, float fs);
void ob_fx_filter_clear(ObFXFilter *f, const float *p) OB_REALTIME;
void ob_fx_filter_process(ObFXFilter *f, float *left, float *right, uint32_t n,
                          const ObFXContext *ctx) OB_REALTIME;

int ob_fx_stutter_alloc(ObFXStutter *s, float fs);
void ob_fx_stutter_free(ObFXStutter *s);
void ob_fx_stutter_clear(ObFXStutter *s, const float *p, const ObFXClock *clock,
                         uint64_t now) OB_REALTIME;
void ob_fx_stutter_process(ObFXStutter *s, float *left, float *right, uint32_t n,
                           const ObFXContext *ctx) OB_REALTIME;

int ob_fx_grains_alloc(ObFXGrains *g, float fs);
void ob_fx_grains_free(ObFXGrains *g);
void ob_fx_grains_clear(ObFXGrains *g, const float *p) OB_REALTIME;
void ob_fx_grains_process(ObFXGrains *g, float *left, float *right, uint32_t n,
                          const ObFXContext *ctx) OB_REALTIME;

int ob_fx_echo_alloc(ObFXEcho *e, float fs);
void ob_fx_echo_free(ObFXEcho *e);
void ob_fx_echo_clear(ObFXEcho *e, const float *p, const ObFXClock *clock) OB_REALTIME;
void ob_fx_echo_process(ObFXEcho *e, float *left, float *right, uint32_t n,
                        const ObFXContext *ctx) OB_REALTIME;
double ob_fx_echo_target_seconds(const float *p, float tempo) OB_REALTIME;

int ob_fx_reverb_alloc(ObFXReverb *r, float fs);
void ob_fx_reverb_free(ObFXReverb *r);
void ob_fx_reverb_clear(ObFXReverb *r, const float *p) OB_REALTIME;
void ob_fx_reverb_process(ObFXReverb *r, float *left, float *right, uint32_t n,
                          const ObFXContext *ctx) OB_REALTIME;

int ob_fx_limiter_alloc(ObFXLimiter *l, float fs);
void ob_fx_limiter_free(ObFXLimiter *l);
void ob_fx_limiter_clear(ObFXLimiter *l, const float *p) OB_REALTIME;
void ob_fx_limiter_process(ObFXLimiter *l, float *left, float *right, uint32_t n,
                           const ObFXContext *ctx) OB_REALTIME;

#endif
