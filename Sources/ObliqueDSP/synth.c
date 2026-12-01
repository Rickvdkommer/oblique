#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include "dsp_util.h"
#include "note_router_internal.h"

#define VOICES 32
#define CONTROL_INTERVAL 16
#define VOICE_GAIN 0.2f
#define UNISON_COPIES 4

// Unison copies: detune as a share of the full spread (cents), and which side each sits on.
static const float unison_detune[UNISON_COPIES] = {-1.0f, 1.0f, -0.5f, 0.5f};
static const float unison_side[UNISON_COPIES] = {-1.0f, 1.0f, 1.0f, -1.0f};

float ob_sine_table[OB_SINE_TABLE_SIZE + 1];

static void fill_sine_table(void) {
  for (int i = 0; i <= OB_SINE_TABLE_SIZE; i++) {
    ob_sine_table[i] = sinf(OB_TWO_PI * (float)i / (float)OB_SINE_TABLE_SIZE);
  }
}

// Kernels are created on any control thread (tests create them in parallel): fill it once.
void ob_sine_table_init(void) {
  static pthread_once_t once = PTHREAD_ONCE_INIT;
  pthread_once(&once, fill_sine_table);
}

static const ObParamInfo synth_params[OB_SYNTH_PARAM_COUNT] = {
  [OB_SYNTH_OSC1_WAVE] = {"osc1Wave", "Osc 1 Wave", 0, 3, 2, OB_UNIT_INDEXED, OB_PARAM_INTEGER},
  [OB_SYNTH_OSC1_LEVEL] = {"osc1Level", "Osc 1 Level", 0, 1, 0.8f, OB_UNIT_GENERIC, 0},
  [OB_SYNTH_OSC2_WAVE] = {"osc2Wave", "Osc 2 Wave", 0, 3, 2, OB_UNIT_INDEXED, OB_PARAM_INTEGER},
  [OB_SYNTH_OSC2_LEVEL] = {"osc2Level", "Osc 2 Level", 0, 1, 0.6f, OB_UNIT_GENERIC, 0},
  [OB_SYNTH_OSC2_OCTAVE] = {"osc2Octave", "Osc 2 Octave", -2, 2, 0, OB_UNIT_GENERIC, OB_PARAM_INTEGER},
  [OB_SYNTH_OSC2_DETUNE] = {"osc2Detune", "Osc 2 Detune", -50, 50, 7, OB_UNIT_CENTS, 0},
  [OB_SYNTH_PULSE_WIDTH] = {"pulseWidth", "Pulse Width", 0.05f, 0.95f, 0.5f, OB_UNIT_GENERIC, 0},
  [OB_SYNTH_SUB_LEVEL] = {"subLevel", "Sub", 0, 1, 0.2f, OB_UNIT_GENERIC, 0},
  [OB_SYNTH_NOISE_LEVEL] = {"noiseLevel", "Noise", 0, 1, 0.02f, OB_UNIT_GENERIC, 0},
  [OB_SYNTH_STEREO_SPREAD] = {"stereoSpread", "Stereo Spread", 0, 1, 0.6f, OB_UNIT_GENERIC, 0},
  [OB_SYNTH_DRIFT] = {"drift", "Drift", 0, 1, 0.35f, OB_UNIT_GENERIC, 0},
  [OB_SYNTH_FM_ON] = {"fmOn", "FM", 0, 1, 0, OB_UNIT_BOOL, OB_PARAM_INTEGER},
  [OB_SYNTH_FM_RATIO] = {"fmRatio", "FM Ratio", 0.5f, 12, 2, OB_UNIT_RATIO, 0},
  [OB_SYNTH_FM_INDEX] = {"fmIndex", "FM Index", 0, 10, 2, OB_UNIT_GENERIC, 0},
  [OB_SYNTH_FM_ENV] = {"fmEnv", "FM Envelope", 0, 1, 0.7f, OB_UNIT_GENERIC, 0},
  [OB_SYNTH_FM_DECAY] = {"fmDecay", "FM Decay", 0.05f, 10, 1.2f, OB_UNIT_SECONDS, OB_PARAM_LOG},
  [OB_SYNTH_FILTER_CUTOFF] = {"filterCutoff", "Cutoff", 40, 18000, 2400, OB_UNIT_HZ, OB_PARAM_LOG},
  [OB_SYNTH_FILTER_RESONANCE] = {"filterResonance", "Resonance", 0, 1, 0.15f, OB_UNIT_GENERIC, 0},
  [OB_SYNTH_FILTER_ENV] = {"filterEnv", "Filter Envelope", -4, 6, 1.5f, OB_UNIT_GENERIC, 0},
  [OB_SYNTH_FILTER_KEYTRACK] = {"filterKeytrack", "Keytrack", 0, 1, 0.4f, OB_UNIT_GENERIC, 0},
  [OB_SYNTH_AMP_ATTACK] = {"ampAttack", "Attack", 0.001f, 10, 0.6f, OB_UNIT_SECONDS, OB_PARAM_LOG},
  [OB_SYNTH_AMP_DECAY] = {"ampDecay", "Decay", 0.01f, 10, 1.5f, OB_UNIT_SECONDS, OB_PARAM_LOG},
  [OB_SYNTH_AMP_SUSTAIN] = {"ampSustain", "Sustain", 0, 1, 0.8f, OB_UNIT_GENERIC, 0},
  [OB_SYNTH_AMP_RELEASE] = {"ampRelease", "Release", 0.01f, 12, 3.5f, OB_UNIT_SECONDS, OB_PARAM_LOG},
  [OB_SYNTH_FILT_ATTACK] = {"filtAttack", "Filter Attack", 0.001f, 10, 0.8f, OB_UNIT_SECONDS, OB_PARAM_LOG},
  [OB_SYNTH_FILT_DECAY] = {"filtDecay", "Filter Decay", 0.01f, 10, 2.5f, OB_UNIT_SECONDS, OB_PARAM_LOG},
  [OB_SYNTH_FILT_SUSTAIN] = {"filtSustain", "Filter Sustain", 0, 1, 0.4f, OB_UNIT_GENERIC, 0},
  [OB_SYNTH_FILT_RELEASE] = {"filtRelease", "Filter Release", 0.01f, 12, 3.0f, OB_UNIT_SECONDS, OB_PARAM_LOG},
  [OB_SYNTH_LFO_RATE] = {"lfoRate", "LFO Rate", 0.02f, 12, 0.25f, OB_UNIT_HZ, OB_PARAM_LOG},
  [OB_SYNTH_LFO_PITCH] = {"lfoPitch", "Vibrato", 0, 50, 4, OB_UNIT_CENTS, 0},
  [OB_SYNTH_LFO_FILTER] = {"lfoFilter", "LFO Filter", 0, 2, 0.2f, OB_UNIT_GENERIC, 0},
  [OB_SYNTH_LFO_AMP] = {"lfoAmp", "Tremolo", 0, 1, 0, OB_UNIT_GENERIC, 0},
  [OB_SYNTH_VELOCITY] = {"velocity", "Velocity", 0, 1, 0.5f, OB_UNIT_GENERIC, 0},
  [OB_SYNTH_BEND_RANGE] = {"bendRange", "Bend Range", 0, 12, 2, OB_UNIT_SEMITONES, OB_PARAM_INTEGER},
  [OB_SYNTH_LEVEL] = {"level", "Level", -24, 6, -3, OB_UNIT_DB, 0},
  [OB_SYNTH_HOLD_MODE] = {"holdMode", "Hold Mode", 0, 1, 0, OB_UNIT_INDEXED, OB_PARAM_INTEGER},
  [OB_SYNTH_HOLD_CC] = {"holdCC", "Hold CC", 0, 127, 64, OB_UNIT_GENERIC, OB_PARAM_INTEGER},
  [OB_SYNTH_ARP_DENSITY] = {"arpDensity", "Sparkle", 0, 1, 0, OB_UNIT_GENERIC, 0},
  [OB_SYNTH_ARP_RANGE] = {"arpRange", "Sparkle Range", 1, 4, 2, OB_UNIT_GENERIC, OB_PARAM_INTEGER},
  [OB_SYNTH_ARP_GATE] = {"arpGate", "Sparkle Length", 0.05f, 4, 0.25f, OB_UNIT_GENERIC, OB_PARAM_LOG},
  [OB_SYNTH_ARP_MODE] = {"arpMode", "Sparkle Mode", 0, OB_ARP_MODE_COUNT - 1, OB_ARP_UP_DOWN, OB_UNIT_INDEXED, OB_PARAM_INTEGER},
  [OB_SYNTH_ARP_RATE] = {"arpRate", "Sparkle Rate", 0, 2, 1, OB_UNIT_INDEXED, OB_PARAM_INTEGER},
  [OB_SYNTH_ARP_DECAY] = {"arpDecay", "Sparkle Decay", 0.05f, 6, 0.3f, OB_UNIT_SECONDS, OB_PARAM_LOG},
  [OB_SYNTH_UNISON] = {"unison", "Unison", 0, 1, 0, OB_UNIT_GENERIC, 0},
};

// Voices remember who started them, so Sparkle never retriggers or releases a played note.
enum { OWNER_PLAYED = 0, OWNER_SPARKLE = 1 };

#define ARP_MAX_TONES OB_CHORD_MAX_NOTES
#define ARP_MAX_ACTIVE 16
#define ARP_BASE_NOTE 48
#define ARP_MAX_SEQUENCE (ARP_MAX_TONES * 4)

// Step length in beats for OB_SYNTH_ARP_RATE: 1/8, 1/16, 1/8 triplets.
static const double arp_step_beats[3] = {0.5, 0.25, 1.0 / 3.0};

enum { ENV_IDLE, ENV_ATTACK, ENV_DECAY, ENV_SUSTAIN, ENV_RELEASE };

typedef struct {
  int stage;
  float value;
} Env;

typedef struct {
  float attack;
  float decay;
  float sustain;
  float release;
} EnvCoefs;

typedef struct {
  bool active;
  int note;
  float velocity;
  float velocity_gain;
  bool gate;
  bool sustained;
  uint64_t started;
  float phase[3];
  float uphase[UNISON_COPIES];
  float uinc[UNISON_COPIES];
  float fm_phase[2];
  float inc[3];
  float fm_inc[2];
  float drift;
  float drift_target;
  float drift_timer;
  float pan_offset;
  Env amp;
  Env filt;
  Env fm;
  float ic1[2];
  float ic2[2];
  float a1, a2, a3;
  float fade;
  bool stealing;
  int pending_note;
  float pending_velocity;
  bool pending_gate;
  uint8_t owner;
  uint8_t pending_owner;
} Voice;

typedef struct {
  int note;
  double off_beat;
} ArpNote;

typedef struct {
  uint8_t tones[ARP_MAX_TONES];   // pitch classes, root first
  int tone_count;
  double last_step;               // beat of the last step taken (steps are never taken twice)
  int last_note;
  bool last_high;
  ArpNote active[ARP_MAX_ACTIVE];
  int active_count;
  uint32_t fired;
  ObRng rng;
} Arp;

typedef struct {
  float v[OB_SYNTH_PARAM_COUNT];
} Params;

struct ObSynth {
  _Atomic float params[OB_SYNTH_PARAM_COUNT];
  _Atomic uint64_t held[2];
  _Atomic uint64_t latched[2];
  _Atomic uint64_t sounding[2];
  _Atomic uint32_t active_voices;
  _Atomic uint64_t sparkle[2];
  _Atomic uint32_t sparkle_fired;
  ObRing *inputs[OB_SYNTH_MAX_INPUTS];
  Arp arp;
  ObNoteRouter router;
  Voice voices[VOICES];
  Params p;
  EnvCoefs amp_coefs;
  EnvCoefs arp_coefs;
  EnvCoefs filt_coefs;
  uint64_t hands_on[2];           // pad notes this synth turned on for the clock's chord
  uint32_t hands_serial;          // serial of the chord they belong to
  float fm_decay_coef;
  float sample_rate;
  uint32_t max_frames;
  uint64_t counter;
  ObRng rng;
  float lfo_phase;
  float lfo;
  float bend_target;
  float bend;
  float mod_wheel;
  bool sustain_down;
  float gain;
};

static float attack_coef(float seconds, float sample_rate) {
  float samples = seconds * sample_rate;
  return samples < 1.0f ? 1.0f : 1.0f - expf(-1.609f / samples);
}

static float env_tick(Env *env, const EnvCoefs *c) {
  switch (env->stage) {
    case ENV_ATTACK:
      env->value += (1.25f - env->value) * c->attack;
      if (env->value >= 1.0f) {
        env->value = 1.0f;
        env->stage = ENV_DECAY;
      }
      break;
    case ENV_DECAY:
    case ENV_SUSTAIN:
      env->value += (c->sustain - env->value) * c->decay;
      break;
    case ENV_RELEASE:
      env->value -= env->value * c->release;
      if (env->value < 1e-5f) {
        env->value = 0.0f;
        env->stage = ENV_IDLE;
      }
      break;
    default:
      break;
  }
  return env->value;
}

static float poly_blep(float t, float dt) {
  if (t < dt) {
    t /= dt;
    return t + t - t * t - 1.0f;
  }
  if (t > 1.0f - dt) {
    t = (t - 1.0f) / dt;
    return t * t + t + t + 1.0f;
  }
  return 0.0f;
}

static float osc_sample(int wave, float phase, float dt, float pw) {
  switch (wave) {
    case 0:
      return ob_sine(phase);
    case 1:
      return 4.0f * fabsf(phase - 0.5f) - 1.0f;
    case 2:
      return 2.0f * phase - 1.0f - poly_blep(phase, dt);
    default: {
      float shifted = phase + (1.0f - pw);
      shifted -= floorf(shifted);
      float v = phase < pw ? 1.0f : -1.0f;
      v += poly_blep(phase, dt) - poly_blep(shifted, dt);
      return v - (2.0f * pw - 1.0f);
    }
  }
}

static float wrap(float phase) { return phase >= 1.0f ? phase - floorf(phase) : phase; }

static float svf(float x, float *ic1, float *ic2, float a1, float a2, float a3) {
  float v3 = x - *ic2;
  float v1 = a1 * *ic1 + a2 * v3;
  float v2 = *ic2 + a2 * *ic1 + a3 * v3;
  *ic1 = 2.0f * v1 - *ic1;
  *ic2 = 2.0f * v2 - *ic2;
  return v2;
}

static void voice_release(ObSynth *s, Voice *v) {
  (void)s;
  v->gate = false;
  v->sustained = false;
  v->amp.stage = ENV_RELEASE;
  v->filt.stage = ENV_RELEASE;
}

static void voice_start(ObSynth *s, Voice *v, int note, float velocity, bool fresh, uint8_t owner) {
  const float *p = s->p.v;
  v->active = true;
  v->note = note;
  v->owner = owner;
  v->velocity = velocity;
  float sens = p[OB_SYNTH_VELOCITY];
  v->velocity_gain = (1.0f - sens) + sens * velocity * sqrtf(velocity);
  v->gate = true;
  v->sustained = false;
  v->started = ++s->counter;
  v->amp.stage = ENV_ATTACK;
  v->filt.stage = ENV_ATTACK;
  v->fm.stage = ENV_DECAY;
  v->fm.value = 1.0f;
  v->stealing = false;
  v->fade = 1.0f;
  if (fresh) {
    v->amp.value = 0.0f;
    v->filt.value = 0.0f;
    for (int i = 0; i < 3; i++) v->phase[i] = ob_rng_uniform(&s->rng);
    // Spread from osc 1's start (no extra draws: the voice's other randomness stays as it was).
    for (int i = 0; i < UNISON_COPIES; i++) v->uphase[i] = wrap(v->phase[0] + 0.2357f * (float)(i + 1));
    v->fm_phase[0] = v->fm_phase[1] = 0.0f;
    v->ic1[0] = v->ic1[1] = v->ic2[0] = v->ic2[1] = 0.0f;
    v->drift = ob_rng_bipolar(&s->rng);
    v->drift_target = ob_rng_bipolar(&s->rng);
    v->drift_timer = 0.0f;
    v->pan_offset = ob_rng_bipolar(&s->rng) * 0.25f;
  }
}

static void note_on(ObSynth *s, int note, int velocity_byte, uint8_t owner) {
  float velocity = (float)velocity_byte / 127.0f;
  for (int i = 0; i < VOICES; i++) {
    Voice *v = &s->voices[i];
    if (v->active && !v->stealing && v->note == note && v->owner == owner) {
      voice_start(s, v, note, velocity, false, owner);
      return;
    }
  }
  for (int i = 0; i < VOICES; i++) {
    Voice *v = &s->voices[i];
    if (!v->active) {
      voice_start(s, v, note, velocity, true, owner);
      return;
    }
  }
  Voice *victim = NULL;
  for (int i = 0; i < VOICES; i++) {
    Voice *v = &s->voices[i];
    if (v->stealing || v->gate) continue;
    if (!victim || v->amp.value < victim->amp.value) victim = v;
  }
  if (!victim) {
    for (int i = 0; i < VOICES; i++) {
      Voice *v = &s->voices[i];
      if (v->stealing) continue;
      if (!victim || v->amp.value < victim->amp.value ||
          (v->amp.value == victim->amp.value && v->started < victim->started)) {
        victim = v;
      }
    }
  }
  if (!victim) return;
  victim->stealing = true;
  victim->pending_note = note;
  victim->pending_velocity = velocity;
  victim->pending_gate = true;
  victim->pending_owner = owner;
}

static void note_off(ObSynth *s, int note, uint8_t owner) {
  for (int i = 0; i < VOICES; i++) {
    Voice *v = &s->voices[i];
    if (!v->active) continue;
    if (v->stealing && v->pending_note == note && v->pending_owner == owner) v->pending_gate = false;
    if (v->note == note && v->owner == owner && v->gate && !v->stealing) {
      if (s->sustain_down) {
        v->sustained = true;
      } else {
        voice_release(s, v);
      }
    }
  }
}

static void all_sound_off(ObSynth *s) {
  for (int i = 0; i < VOICES; i++) {
    Voice *v = &s->voices[i];
    if (!v->active) continue;
    v->stealing = true;
    v->pending_note = -1;
    v->gate = false;
  }
}

static void synth_sink(void *context, uint32_t packed) OB_REALTIME {
  ObSynth *s = context;
  uint32_t status = ob_msg_status(packed);
  uint32_t d1 = ob_msg_data1(packed);
  uint32_t d2 = ob_msg_data2(packed);
  switch (status & 0xF0) {
    case 0x90:
      if (d2 > 0) {
        note_on(s, (int)d1, (int)d2, OWNER_PLAYED);
      } else {
        note_off(s, (int)d1, OWNER_PLAYED);
      }
      break;
    case 0x80:
      note_off(s, (int)d1, OWNER_PLAYED);
      break;
    case 0xE0:
      s->bend_target = ((float)((int)((d2 << 7) | d1) - 8192) / 8192.0f) * s->p.v[OB_SYNTH_BEND_RANGE];
      break;
    case 0xB0:
      if (d1 == 1) {
        s->mod_wheel = (float)d2 / 127.0f;
      } else if (d1 == 64) {
        bool down = d2 >= 64;
        if (s->sustain_down && !down) {
          for (int i = 0; i < VOICES; i++) {
            Voice *v = &s->voices[i];
            if (v->active && v->sustained) voice_release(s, v);
          }
        }
        s->sustain_down = down;
      } else if (d1 == 120) {
        all_sound_off(s);
      } else if (d1 == 121) {
        s->bend_target = 0.0f;
        s->mod_wheel = 0.0f;
        if (s->sustain_down) {
          s->sustain_down = false;
          for (int i = 0; i < VOICES; i++) {
            Voice *v = &s->voices[i];
            if (v->active && v->sustained) voice_release(s, v);
          }
        }
      }
      break;
    default:
      break;
  }
}

static void arp_release_all(ObSynth *s) {
  Arp *a = &s->arp;
  for (int i = 0; i < a->active_count; i++) note_off(s, a->active[i].note, OWNER_SPARKLE);
  a->active_count = 0;
}

static void arp_clear(ObSynth *s) {
  arp_release_all(s);
  s->arp.tone_count = 0;
}

static void arp_schedule_off(Arp *a, int note, double off_beat, ObSynth *s) {
  for (int i = 0; i < a->active_count; i++) {
    if (a->active[i].note == note) {
      a->active[i].off_beat = off_beat;
      return;
    }
  }
  if (a->active_count == ARP_MAX_ACTIVE) {
    note_off(s, a->active[0].note, OWNER_SPARKLE);
    memmove(&a->active[0], &a->active[1], sizeof(ArpNote) * (ARP_MAX_ACTIVE - 1));
    a->active_count--;
  }
  a->active[a->active_count++] = (ArpNote){note, off_beat};
}

// Hop: a random chord tone in a random octave, leaning away from the register of the
// previous note so the line hops low/high.
static int arp_hop_note(ObSynth *s) {
  Arp *a = &s->arp;
  int range = (int)s->p.v[OB_SYNTH_ARP_RANGE];
  float middle = (float)(range - 1) * 0.5f;
  bool want_high = ob_rng_uniform(&a->rng) < (a->last_high ? 0.35f : 0.65f);
  int note = a->last_note;
  for (int attempt = 0; attempt < 4 && note == a->last_note; attempt++) {
    int octave = (int)(ob_rng_uniform(&a->rng) * (float)range);
    if (range > 1 && ((float)octave > middle) != want_high && (float)octave != middle) octave = range - 1 - octave;
    note = ARP_BASE_NOTE + 12 * octave + a->tones[ob_rng_next(&a->rng) % (uint32_t)a->tone_count];
  }
  a->last_high = (float)(note - ARP_BASE_NOTE) / 12.0f > middle + 0.5f;
  return note;
}

// The patterned modes: the chord laid out from its root upward over the range, and a position
// in that figure that follows the step grid (so a figure lines up with the bars).
static int arp_figure_note(ObSynth *s, int64_t index) {
  Arp *a = &s->arp;
  int range = (int)s->p.v[OB_SYNTH_ARP_RANGE];
  int count = a->tone_count;
  int root = a->tones[0];
  int rel[ARP_MAX_TONES];
  for (int i = 0; i < count; i++) {
    int r = (a->tones[i] - root + 12) % 12;
    int j = i;
    while (j > 0 && rel[j - 1] > r) {
      rel[j] = rel[j - 1];
      j--;
    }
    rel[j] = r;
  }
  int length = count * range;
  int position;
  switch ((int)s->p.v[OB_SYNTH_ARP_MODE]) {
    case OB_ARP_UP:
      position = (int)(index % length);
      break;
    case OB_ARP_DOWN:
      position = length - 1 - (int)(index % length);
      break;
    case OB_ARP_UP_DOWN: {
      int period = length > 1 ? 2 * (length - 1) : 1;
      int m = (int)(index % period);
      position = m < length ? m : period - m;
      break;
    }
    default:  // OB_ARP_LEAP
      position = (int)(index % count) + ((index % 2) ? (range - 1) * count : 0);
      break;
  }
  return ARP_BASE_NOTE + root + rel[position % count] + 12 * (position / count);
}

// One step on the grid: with probability = density, the next note of the mode's figure.
static void arp_step(ObSynth *s, double beat, int64_t index) {
  Arp *a = &s->arp;
  float density = s->p.v[OB_SYNTH_ARP_DENSITY];
  if (a->tone_count == 0 || density <= 0.0f || ob_rng_uniform(&a->rng) >= density) return;
  int note;
  int velocity;
  if ((int)s->p.v[OB_SYNTH_ARP_MODE] == OB_ARP_HOP) {
    note = arp_hop_note(s);
    velocity = 58 + (int)(ob_rng_uniform(&a->rng) * 40.0f);
  } else {
    note = arp_figure_note(s, index);
    bool on_beat = fabs(beat - round(beat)) < 1e-6;
    velocity = (on_beat ? 96 : 74) + (int)(ob_rng_bipolar(&a->rng) * 6.0f);
  }
  note_on(s, note, velocity, OWNER_SPARKLE);
  arp_schedule_off(a, note, beat + (double)s->p.v[OB_SYNTH_ARP_GATE], s);
  a->last_note = note;
  a->fired++;
}

// Ends the Sparkle notes due by `end` and takes every grid step in [start, end).
static void arp_advance(ObSynth *s, double start, double end) {
  Arp *a = &s->arp;
  for (int i = a->active_count - 1; i >= 0; i--) {
    if (a->active[i].off_beat > end) continue;
    note_off(s, a->active[i].note, OWNER_SPARKLE);
    a->active[i] = a->active[--a->active_count];
  }
  double step = arp_step_beats[(int)s->p.v[OB_SYNTH_ARP_RATE]];
  for (double k = ceil(start / step - 1e-7); k * step < end - 1e-9; k += 1.0) {
    double beat = k * step;
    if (beat <= a->last_step + step * 0.5) continue;
    a->last_step = beat;
    arp_step(s, beat, (int64_t)k);
  }
}

static void synth_input(ObSynth *s, uint32_t packed) OB_REALTIME {
  uint32_t status = ob_msg_status(packed);
  uint32_t d1 = ob_msg_data1(packed);
  bool silence = (status == OB_MSG_COMMAND && d1 == OB_CMD_PANIC) ||
                 ((status & 0xF0) == 0xB0 && (d1 == 120 || d1 == 123));
  if (silence) {
    // The router releases the pad's notes too; the chord comes back with the next change.
    arp_clear(s);
    s->hands_on[0] = s->hands_on[1] = 0;
  }
  ob_router_handle(&s->router, packed, synth_sink, s);
}

// Makes the pad and Sparkle follow the clock's chord: note-offs for notes that left it,
// note-ons (OB_SOURCE_HANDS, never latched) for notes that joined it.
static void hands_follow(ObSynth *s, const ObChord *chord) {
  if (chord->serial == s->hands_serial) return;
  s->hands_serial = chord->serial;
  uint64_t want[2] = {0, 0};
  for (int i = 0; i < chord->note_count; i++) want[chord->notes[i] >> 6] |= 1ull << (chord->notes[i] & 63);
  for (int note = 0; note < 128; note++) {
    uint64_t bit = 1ull << (note & 63);
    if ((s->hands_on[note >> 6] & bit) && !(want[note >> 6] & bit)) {
      synth_input(s, ob_pack(OB_SOURCE_HANDS, 0x80, (uint32_t)note, 0));
    }
  }
  for (int i = 0; i < chord->note_count; i++) {
    int note = chord->notes[i];
    if (!(s->hands_on[note >> 6] & (1ull << (note & 63)))) {
      synth_input(s, ob_pack(OB_SOURCE_HANDS, 0x90, (uint32_t)note, chord->velocities[i]));
    }
  }
  s->hands_on[0] = want[0];
  s->hands_on[1] = want[1];
  memcpy(s->arp.tones, chord->tones, sizeof s->arp.tones);
  s->arp.tone_count = chord->tone_count;
}

static void arp_reset(Arp *a) {
  memset(a, 0, sizeof(*a));
  a->rng.state = 0x2545F491u;
  a->last_note = -1;
  a->last_step = -1e9;
}

ObSynth *ob_synth_create(void) {
  ob_sine_table_init();
  ObSynth *s = calloc(1, sizeof(ObSynth));
  for (uint32_t i = 0; i < OB_SYNTH_PARAM_COUNT; i++) {
    atomic_store_explicit(&s->params[i], synth_params[i].def, memory_order_relaxed);
  }
  ob_router_init(&s->router);
  arp_reset(&s->arp);
  s->rng.state = 0x9E3779B9u;
  s->sample_rate = 48000.0f;
  s->max_frames = 4096;
  return s;
}

void ob_synth_destroy(ObSynth *synth) { free(synth); }

void ob_synth_prepare(ObSynth *synth, double sample_rate, uint32_t max_frames) {
  synth->sample_rate = (float)sample_rate;
  synth->max_frames = max_frames;
  ob_synth_reset(synth);
}

void ob_synth_reset(ObSynth *synth) {
  memset(synth->voices, 0, sizeof(synth->voices));
  ob_router_reset(&synth->router);
  arp_reset(&synth->arp);
  synth->hands_on[0] = synth->hands_on[1] = 0;
  synth->hands_serial = 0;
  synth->lfo_phase = 0.0f;
  synth->bend = synth->bend_target = 0.0f;
  synth->mod_wheel = 0.0f;
  synth->sustain_down = false;
  synth->gain = ob_db_to_gain(atomic_load_explicit(&synth->params[OB_SYNTH_LEVEL], memory_order_relaxed));
}

void ob_synth_attach_input(ObSynth *synth, uint32_t slot, ObRing *ring) {
  if (slot < OB_SYNTH_MAX_INPUTS) synth->inputs[slot] = ring;
}

void ob_synth_set_param(ObSynth *synth, uint32_t id, float value) OB_REALTIME {
  if (id >= OB_SYNTH_PARAM_COUNT) return;
  const ObParamInfo *info = &synth_params[id];
  value = ob_clampf(value, info->min, info->max);
  if (info->flags & OB_PARAM_INTEGER) value = roundf(value);
  atomic_store_explicit(&synth->params[id], value, memory_order_relaxed);
}

float ob_synth_get_param(const ObSynth *synth, uint32_t id) {
  if (id >= OB_SYNTH_PARAM_COUNT) return 0.0f;
  return atomic_load_explicit(&((ObSynth *)synth)->params[id], memory_order_relaxed);
}

void ob_synth_handle(ObSynth *synth, uint32_t packed) OB_REALTIME {
  synth_input(synth, packed);
}

static void load_params(ObSynth *s) {
  for (uint32_t i = 0; i < OB_SYNTH_PARAM_COUNT; i++) {
    s->p.v[i] = atomic_load_explicit(&s->params[i], memory_order_relaxed);
  }
  const float *p = s->p.v;
  float sr = s->sample_rate;
  s->amp_coefs.attack = attack_coef(p[OB_SYNTH_AMP_ATTACK], sr);
  s->amp_coefs.decay = ob_approach_coef(p[OB_SYNTH_AMP_DECAY], sr);
  s->amp_coefs.sustain = p[OB_SYNTH_AMP_SUSTAIN];
  s->amp_coefs.release = ob_approach_coef(p[OB_SYNTH_AMP_RELEASE], sr);
  // Sparkle plucks: fast attack, decaying to nothing, release half the decay.
  s->arp_coefs.attack = attack_coef(0.003f, sr);
  s->arp_coefs.decay = ob_approach_coef(p[OB_SYNTH_ARP_DECAY], sr);
  s->arp_coefs.sustain = 0.0f;
  s->arp_coefs.release = ob_approach_coef(fmaxf(0.05f, 0.5f * p[OB_SYNTH_ARP_DECAY]), sr);
  s->filt_coefs.attack = attack_coef(p[OB_SYNTH_FILT_ATTACK], sr);
  s->filt_coefs.decay = ob_approach_coef(p[OB_SYNTH_FILT_DECAY], sr);
  s->filt_coefs.sustain = p[OB_SYNTH_FILT_SUSTAIN];
  s->filt_coefs.release = ob_approach_coef(p[OB_SYNTH_FILT_RELEASE], sr);
  s->fm_decay_coef = ob_approach_coef(p[OB_SYNTH_FM_DECAY], sr);
}

static void voice_control(ObSynth *s, Voice *v) {
  const float *p = s->p.v;
  float sr = s->sample_rate;
  float interval = (float)CONTROL_INTERVAL / sr;

  v->drift_timer -= interval;
  if (v->drift_timer <= 0.0f) {
    v->drift_target = ob_rng_bipolar(&s->rng);
    v->drift_timer = 0.3f + 0.7f * ob_rng_uniform(&s->rng);
  }
  v->drift += (v->drift_target - v->drift) * (interval * 2.0f);

  float vibrato = (p[OB_SYNTH_LFO_PITCH] + s->mod_wheel * 25.0f) * s->lfo;
  float cents = vibrato + v->drift * p[OB_SYNTH_DRIFT] * 7.0f;
  float pitch = (float)v->note + s->bend + cents * 0.01f;
  float f1 = ob_note_hz(pitch);
  float f2 = ob_note_hz(pitch + p[OB_SYNTH_OSC2_OCTAVE] * 12.0f + p[OB_SYNTH_OSC2_DETUNE] * 0.01f);
  float nyquist_inc = 0.45f;
  v->inc[0] = fminf(f1 / sr, nyquist_inc);
  float spread_cents = 6.0f + 34.0f * p[OB_SYNTH_UNISON];
  for (int i = 0; i < UNISON_COPIES; i++) {
    v->uinc[i] = fminf(f1 * exp2f(unison_detune[i] * spread_cents / 1200.0f) / sr, nyquist_inc);
  }
  v->inc[1] = fminf(f2 / sr, nyquist_inc);
  v->inc[2] = fminf(0.5f * f1 / sr, nyquist_inc);
  float ratio = p[OB_SYNTH_FM_RATIO];
  v->fm_inc[0] = fminf(f1 * ratio / sr, nyquist_inc);
  v->fm_inc[1] = fminf(f2 * ratio / sr, nyquist_inc);

  float octaves = p[OB_SYNTH_FILTER_ENV] * v->filt.value * (0.6f + 0.4f * v->velocity)
    + p[OB_SYNTH_FILTER_KEYTRACK] * ((float)v->note - 60.0f) / 12.0f
    + p[OB_SYNTH_LFO_FILTER] * s->lfo;
  float cutoff = ob_clampf(p[OB_SYNTH_FILTER_CUTOFF] * exp2f(octaves), 20.0f, 0.45f * sr);
  float g = tanf(OB_PI * cutoff / sr);
  float k = 2.0f - 2.0f * 0.97f * p[OB_SYNTH_FILTER_RESONANCE];
  v->a1 = 1.0f / (1.0f + g * (g + k));
  v->a2 = g * v->a1;
  v->a3 = g * v->a2;

  for (int c = 0; c < 2; c++) {
    v->ic1[c] = ob_flush(v->ic1[c]);
    v->ic2[c] = ob_flush(v->ic2[c]);
  }
}

static void render_voice(ObSynth *s, Voice *v, float *left, float *right, uint32_t n, float tremolo) {
  const float *p = s->p.v;
  int wave1 = (int)p[OB_SYNTH_OSC1_WAVE];
  int wave2 = (int)p[OB_SYNTH_OSC2_WAVE];
  float pw = p[OB_SYNTH_PULSE_WIDTH];
  bool fm = p[OB_SYNTH_FM_ON] > 0.5f;
  float fm_index = p[OB_SYNTH_FM_INDEX];
  float fm_env_amount = p[OB_SYNTH_FM_ENV];
  float level1 = p[OB_SYNTH_OSC1_LEVEL];
  float level2 = p[OB_SYNTH_OSC2_LEVEL];
  float sub_level = p[OB_SYNTH_SUB_LEVEL] * 0.7071f;
  float noise_level = p[OB_SYNTH_NOISE_LEVEL] * 0.5f;
  float spread = p[OB_SYNTH_STEREO_SPREAD];
  float pan1 = ob_clampf(-spread + v->pan_offset * spread, -1.0f, 1.0f);
  float pan2 = ob_clampf(spread + v->pan_offset * spread, -1.0f, 1.0f);
  float l1 = cosf((pan1 + 1.0f) * OB_PI * 0.25f) * level1;
  float r1 = sinf((pan1 + 1.0f) * OB_PI * 0.25f) * level1;
  float l2 = cosf((pan2 + 1.0f) * OB_PI * 0.25f) * level2;
  float r2 = sinf((pan2 + 1.0f) * OB_PI * 0.25f) * level2;
  float fade_step = 1.0f / (0.004f * s->sample_rate);
  const float inv_two_pi = 1.0f / OB_TWO_PI;
  const float unison = p[OB_SYNTH_UNISON];
  const float copy_level = unison * 0.5f * level1;
  const float unison_norm = 1.0f / sqrtf(1.0f + unison * unison);
  float ul[UNISON_COPIES];
  float ur[UNISON_COPIES];
  for (int i = 0; i < UNISON_COPIES; i++) {
    float pan = ob_clampf(unison_side[i] * (0.4f + 0.6f * spread), -1.0f, 1.0f);
    ul[i] = cosf((pan + 1.0f) * OB_PI * 0.25f) * copy_level;
    ur[i] = sinf((pan + 1.0f) * OB_PI * 0.25f) * copy_level;
  }
  const EnvCoefs *amp_coefs = v->owner == OWNER_SPARKLE ? &s->arp_coefs : &s->amp_coefs;

  for (uint32_t i = 0; i < n; i++) {
    float amp = env_tick(&v->amp, amp_coefs);
    env_tick(&v->filt, &s->filt_coefs);
    v->fm.value -= v->fm.value * s->fm_decay_coef;

    float o1;
    float o2;
    if (fm) {
      float index = fm_index * (1.0f - fm_env_amount + fm_env_amount * v->fm.value) * inv_two_pi;
      o1 = ob_sine(v->phase[0] + index * ob_sine(v->fm_phase[0]));
      o2 = ob_sine(v->phase[1] + index * ob_sine(v->fm_phase[1]));
      v->fm_phase[0] = wrap(v->fm_phase[0] + v->fm_inc[0]);
      v->fm_phase[1] = wrap(v->fm_phase[1] + v->fm_inc[1]);
    } else {
      o1 = osc_sample(wave1, v->phase[0], v->inc[0], pw);
      o2 = osc_sample(wave2, v->phase[1], v->inc[1], pw);
    }
    float center = ob_sine(v->phase[2]) * sub_level + ob_rng_bipolar(&s->rng) * noise_level;
    float xl = o1 * l1 + o2 * l2 + center;
    float xr = o1 * r1 + o2 * r2 + center;
    if (unison > 0.0f) {
      for (int u = 0; u < UNISON_COPIES; u++) {
        float c = osc_sample(wave1, v->uphase[u], v->uinc[u], pw);
        xl += c * ul[u];
        xr += c * ur[u];
        v->uphase[u] = wrap(v->uphase[u] + v->uinc[u]);
      }
      xl *= unison_norm;
      xr *= unison_norm;
    }
    xl = svf(xl, &v->ic1[0], &v->ic2[0], v->a1, v->a2, v->a3);
    xr = svf(xr, &v->ic1[1], &v->ic2[1], v->a1, v->a2, v->a3);

    float gain = amp * v->velocity_gain * v->fade * tremolo * VOICE_GAIN;
    left[i] += xl * gain;
    right[i] += xr * gain;

    v->phase[0] = wrap(v->phase[0] + v->inc[0]);
    v->phase[1] = wrap(v->phase[1] + v->inc[1]);
    v->phase[2] = wrap(v->phase[2] + v->inc[2]);

    if (v->stealing) {
      v->fade -= fade_step;
      if (v->fade <= 0.0f) {
        if (v->pending_note >= 0) {
          int note = v->pending_note;
          bool gate = v->pending_gate;
          voice_start(s, v, note, v->pending_velocity, true, v->pending_owner);
          if (!gate) voice_release(s, v);
        } else {
          v->active = false;
          v->stealing = false;
          return;
        }
      }
    }
    if (v->amp.stage == ENV_IDLE) {
      v->active = false;
      return;
    }
  }
}

void ob_synth_render(ObSynth *synth, float *left, float *right, uint32_t frames,
                     const ObClock *clock, uint32_t offset) OB_REALTIME {
  uint64_t fpcr = ob_ftz_begin();
  ObSynth *s = synth;
  load_params(s);
  ob_router_configure(&s->router, (uint32_t)s->p.v[OB_SYNTH_HOLD_MODE], (uint32_t)s->p.v[OB_SYNTH_HOLD_CC]);
  for (uint32_t slot = 0; slot < OB_SYNTH_MAX_INPUTS; slot++) {
    ObRing *ring = s->inputs[slot];
    if (!ring) continue;
    uint32_t message;
    while (ob_ring_pop(ring, &message)) synth_input(s, message);
  }

  memset(left, 0, frames * sizeof(float));
  memset(right, 0, frames * sizeof(float));

  float target_gain = ob_db_to_gain(s->p.v[OB_SYNTH_LEVEL]);
  float lfo_rate = s->p.v[OB_SYNTH_LFO_RATE];
  float tremolo_depth = s->p.v[OB_SYNTH_LFO_AMP];
  uint32_t active = 0;
  uint32_t change = clock ? ob_clock_change_frame(clock) : UINT32_MAX;
  if (clock) hands_follow(s, ob_clock_chord_at(clock, offset));

  for (uint32_t done = 0; done < frames;) {
    uint32_t frame = offset + done;  // frame within the clock's cycle
    if (clock && clock->has_next && frame == change) hands_follow(s, &clock->next);
    uint32_t n = frames - done < CONTROL_INTERVAL ? frames - done : CONTROL_INTERVAL;
    if (frame < change && frame + n > change) n = change - frame;  // the chord changes on its frame
    s->lfo = ob_sine(s->lfo_phase);
    s->lfo_phase = wrap(s->lfo_phase + lfo_rate * (float)n / s->sample_rate);
    s->bend += (s->bend_target - s->bend) * 0.25f;
    float tremolo = 1.0f - tremolo_depth * 0.5f * (1.0f + s->lfo);
    if (clock) arp_advance(s, ob_clock_beat_at(clock, frame), ob_clock_beat_at(clock, frame + n));
    for (int i = 0; i < VOICES; i++) {
      Voice *v = &s->voices[i];
      if (!v->active) continue;
      voice_control(s, v);
      render_voice(s, v, left + done, right + done, n, tremolo);
    }
    done += n;
  }

  float gain = s->gain;
  float step = (target_gain - gain) / (float)(frames ? frames : 1);
  for (uint32_t i = 0; i < frames; i++) {
    gain += step;
    left[i] *= gain;
    right[i] *= gain;
  }
  s->gain = target_gain;

  for (int i = 0; i < VOICES; i++) {
    if (s->voices[i].active) active++;
  }
  uint64_t held[2];
  uint64_t latched[2];
  uint64_t sounding[2] = {0, 0};
  ob_router_state(&s->router, held, latched);
  for (int i = 0; i < 128; i++) {
    if (s->router.sounding[i]) sounding[i >> 6] |= 1ull << (i & 63);
  }
  for (int i = 0; i < 2; i++) {
    atomic_store_explicit(&s->held[i], held[i], memory_order_relaxed);
    atomic_store_explicit(&s->latched[i], latched[i], memory_order_relaxed);
    atomic_store_explicit(&s->sounding[i], sounding[i], memory_order_relaxed);
  }
  atomic_store_explicit(&s->active_voices, active, memory_order_relaxed);
  uint64_t sparkle[2] = {0, 0};
  for (int i = 0; i < s->arp.active_count; i++) {
    int note = s->arp.active[i].note;
    if (note >= 0 && note < 128) sparkle[note >> 6] |= 1ull << (note & 63);
  }
  atomic_store_explicit(&s->sparkle[0], sparkle[0], memory_order_relaxed);
  atomic_store_explicit(&s->sparkle[1], sparkle[1], memory_order_relaxed);
  atomic_store_explicit(&s->sparkle_fired, s->arp.fired, memory_order_relaxed);
  ob_ftz_end(fpcr);
}

void ob_synth_sparkle_state(const ObSynth *synth, uint64_t notes[2]) {
  ObSynth *s = (ObSynth *)synth;
  notes[0] = atomic_load_explicit(&s->sparkle[0], memory_order_relaxed);
  notes[1] = atomic_load_explicit(&s->sparkle[1], memory_order_relaxed);
}

uint32_t ob_synth_sparkle_fired(const ObSynth *synth) {
  return atomic_load_explicit(&((ObSynth *)synth)->sparkle_fired, memory_order_relaxed);
}

void ob_synth_note_state(const ObSynth *synth, uint64_t held[2], uint64_t latched[2], uint64_t sounding[2]) {
  ObSynth *s = (ObSynth *)synth;
  for (int i = 0; i < 2; i++) {
    held[i] = atomic_load_explicit(&s->held[i], memory_order_relaxed);
    latched[i] = atomic_load_explicit(&s->latched[i], memory_order_relaxed);
    sounding[i] = atomic_load_explicit(&s->sounding[i], memory_order_relaxed);
  }
}

uint32_t ob_synth_active_voices(const ObSynth *synth) {
  return atomic_load_explicit(&((ObSynth *)synth)->active_voices, memory_order_relaxed);
}

uint32_t ob_synth_param_count(void) { return OB_SYNTH_PARAM_COUNT; }

bool ob_synth_param_info(uint32_t id, ObParamInfo *info) {
  if (id >= OB_SYNTH_PARAM_COUNT) return false;
  *info = synth_params[id];
  return true;
}
