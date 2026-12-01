// Oblique transport: the engine's one musical clock.
//
// The master render block calls ob_transport_cycle once per render cycle, before it pulls
// its input, so it is the only writer on the render thread. It applies whatever was asked
// since the last cycle (tempo, play/stop, the latest chord) and fills that cycle's ObClock.
// The beat is recomputed every cycle from integer frame counts:
//   beat = origin_beat + (frame - origin_frame) * beats_per_frame
// and any break in the host's sample time (engine restart, device change, overload) moves
// the origin to the last beat, so the music never jumps back and never replays steps.

#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include "ObliqueDSP.h"

// A bar-timed chord that arrives this soon after a bar line still lands at once instead of
// waiting a whole bar (gestures are never exactly on time).
#define BAR_GRACE_BEATS 0.25

enum { REQUEST_PLAY = 1, REQUEST_PLAY_NOW = 2, REQUEST_STOP = 3 };

struct ObTransport {
  // Requests from other threads.
  _Atomic float tempo_request;
  _Atomic uint32_t request;          // (count << 2) | REQUEST_*: only the latest one applies
  _Atomic uint32_t mail_seq;         // seqlock around mail_chord / mail_timing
  ObChord mail_chord;
  uint32_t mail_timing;

  // Published for other threads (seqlock, written by the render thread).
  _Atomic uint32_t published_seq;
  ObTransportState published;

  // Render-thread state.
  double sample_rate;
  bool rate_changed;
  bool started;
  int64_t next_start;
  double origin_beat;
  int64_t origin_frame;
  double beats_per_frame;
  float tempo;
  double end_beat;
  double play_beat;
  double stop_beat;
  uint32_t seen_request;
  uint32_t seen_mail;
  ObChord chord;
  ObChord next;
  double next_beat;
  bool has_next;
  uint32_t serial;
  uint64_t cycles;
  ObClock clock;
};

ObTransport *ob_transport_create(void) {
  ObTransport *t = calloc(1, sizeof(ObTransport));
  atomic_init(&t->tempo_request, 120.0f);
  atomic_init(&t->request, 0u);
  atomic_init(&t->mail_seq, 0u);
  atomic_init(&t->published_seq, 0u);
  t->sample_rate = 48000.0;
  t->tempo = 120.0f;
  t->beats_per_frame = 120.0 / (60.0 * t->sample_rate);
  t->play_beat = INFINITY;
  t->stop_beat = INFINITY;
  t->published.tempo = 120.0f;
  t->published.play_beat = INFINITY;
  t->published.stop_beat = INFINITY;
  ob_clock_init(&t->clock, 120.0f, t->sample_rate, 0);
  return t;
}

void ob_transport_destroy(ObTransport *transport) { free(transport); }

void ob_transport_prepare(ObTransport *transport, double sample_rate) {
  if (!(sample_rate >= 8000.0 && sample_rate <= 768000.0)) sample_rate = 48000.0;
  transport->sample_rate = sample_rate;
  transport->rate_changed = true;
}

void ob_transport_set_tempo(ObTransport *transport, float bpm) {
  if (!(bpm >= 20.0f && bpm <= 400.0f)) return;
  atomic_store_explicit(&transport->tempo_request, bpm, memory_order_relaxed);
}

static void post_request(ObTransport *t, uint32_t kind) {
  uint32_t old = atomic_load_explicit(&t->request, memory_order_relaxed);
  uint32_t next;
  do {
    next = (((old >> 2) + 1u) << 2) | kind;
  } while (!atomic_compare_exchange_weak_explicit(&t->request, &old, next, memory_order_release,
                                                  memory_order_relaxed));
}

void ob_transport_play(ObTransport *transport, bool immediate) {
  post_request(transport, immediate ? REQUEST_PLAY_NOW : REQUEST_PLAY);
}

void ob_transport_stop(ObTransport *transport) { post_request(transport, REQUEST_STOP); }

void ob_transport_set_chord(ObTransport *transport, const ObChord *chord, uint32_t timing) {
  uint32_t seq = atomic_load_explicit(&transport->mail_seq, memory_order_relaxed);
  atomic_store_explicit(&transport->mail_seq, seq + 1u, memory_order_relaxed);
  atomic_thread_fence(memory_order_release);
  transport->mail_chord = *chord;
  transport->mail_timing = timing;
  atomic_store_explicit(&transport->mail_seq, seq + 2u, memory_order_release);
}

void ob_transport_state(const ObTransport *transport, ObTransportState *state) {
  ObTransport *t = (ObTransport *)transport;
  for (;;) {
    uint32_t before = atomic_load_explicit(&t->published_seq, memory_order_acquire);
    if (before & 1u) continue;
    ObTransportState copy = t->published;
    atomic_thread_fence(memory_order_acquire);
    if (atomic_load_explicit(&t->published_seq, memory_order_relaxed) == before) {
      *state = copy;
      return;
    }
  }
}

// ---------------------------------------------------------------------------
// Render thread

static double grid_ceil(double beat) { return ceil(beat - 1e-9); }

static void apply_request(ObTransport *t, uint32_t kind, double *beat, int64_t start) {
  bool run_on = t->play_beat < INFINITY && t->stop_beat == INFINITY;  // running or about to start
  if (kind == REQUEST_STOP) {
    if (!run_on) return;
    double next_beat = grid_ceil(*beat);
    t->stop_beat = t->play_beat > next_beat ? t->play_beat : next_beat;
    return;
  }
  if (run_on) return;
  if (t->stop_beat < INFINITY && *beat < t->stop_beat) {
    t->stop_beat = INFINITY;  // still running: cancel the pending stop
    return;
  }
  if (kind == REQUEST_PLAY_NOW) {
    // Nothing tempo-synced is audible: move the grid forward so this cycle starts on a beat.
    t->origin_beat = grid_ceil(*beat);
    t->origin_frame = start;
    *beat = t->origin_beat;
  }
  t->play_beat = grid_ceil(*beat);
  t->stop_beat = INFINITY;
}

static bool read_mail(ObTransport *t, ObChord *chord, uint32_t *timing) {
  uint32_t before = atomic_load_explicit(&t->mail_seq, memory_order_acquire);
  if (before == t->seen_mail || (before & 1u)) return false;
  *chord = t->mail_chord;
  *timing = t->mail_timing;
  atomic_thread_fence(memory_order_acquire);
  if (atomic_load_explicit(&t->mail_seq, memory_order_relaxed) != before) return false;  // next cycle
  t->seen_mail = before;
  return true;
}

static void adopt_chord(ObTransport *t, const ObChord *incoming, uint32_t timing, double beat) {
  if (ob_chord_same(incoming, &t->chord)) {
    t->has_next = false;  // back to what is sounding: drop the queued change
    return;
  }
  if (t->has_next && ob_chord_same(incoming, &t->next)) return;
  double target = beat;
  bool run_on = t->play_beat < INFINITY && t->stop_beat == INFINITY;
  if (run_on && timing != OB_TIMING_FREE) {
    double grid = timing == OB_TIMING_BAR ? 4.0 : 1.0;
    double into = beat - t->play_beat;
    if (into < 0.0) {
      target = t->play_beat;
    } else {
      double line = floor(into / grid + 1e-9) * grid;
      double grace = timing == OB_TIMING_BAR ? BAR_GRACE_BEATS : 0.0;
      target = into - line <= grace + 1e-9 ? beat : t->play_beat + line + grid;
    }
  }
  ObChord chord = *incoming;
  chord.serial = ++t->serial;
  if (chord.serial == 0) chord.serial = ++t->serial;
  if (target <= beat) {
    t->chord = chord;
    t->has_next = false;
  } else {
    t->next = chord;
    t->next_beat = target;
    t->has_next = true;
  }
}

static void publish(ObTransport *t) {
  const ObClock *c = &t->clock;
  bool changes = c->has_next && c->next_beat <= t->end_beat;
  ObTransportState state = {
    .beat = t->end_beat,
    .tempo = t->tempo,
    .play_beat = t->play_beat,
    .stop_beat = t->stop_beat,
    .chord_degree = changes ? c->next.degree : c->chord.degree,
    .next_degree = c->next.degree,
    .has_next = c->has_next && !changes,
    .next_beat = c->next_beat,
    .cycles = t->cycles,
  };
  uint32_t seq = atomic_load_explicit(&t->published_seq, memory_order_relaxed);
  atomic_store_explicit(&t->published_seq, seq + 1u, memory_order_relaxed);
  atomic_thread_fence(memory_order_release);
  t->published = state;
  atomic_store_explicit(&t->published_seq, seq + 2u, memory_order_release);
}

const ObClock *ob_transport_cycle(ObTransport *t, double sample_time, uint32_t frames) OB_REALTIME {
  bool valid = sample_time >= 0.0 && sample_time < 9.0e15;
  int64_t start = valid ? (int64_t)(sample_time + 0.5) : t->next_start;

  float tempo = atomic_load_explicit(&t->tempo_request, memory_order_relaxed);
  if (!t->started || start != t->next_start || t->rate_changed) {
    t->origin_beat = t->started ? t->end_beat : 0.0;
    t->origin_frame = start;
    t->tempo = tempo;
    t->beats_per_frame = (double)tempo / (60.0 * t->sample_rate);
    t->started = true;
    t->rate_changed = false;
  } else if (tempo != t->tempo) {
    t->origin_beat += (double)(start - t->origin_frame) * t->beats_per_frame;
    t->origin_frame = start;
    t->tempo = tempo;
    t->beats_per_frame = (double)tempo / (60.0 * t->sample_rate);
  }
  double beat = t->origin_beat + (double)(start - t->origin_frame) * t->beats_per_frame;

  uint32_t request = atomic_load_explicit(&t->request, memory_order_acquire);
  if (request != t->seen_request) {
    t->seen_request = request;
    apply_request(t, request & 3u, &beat, start);
  }

  if (t->has_next && t->next_beat <= beat + 1e-9) {
    t->chord = t->next;
    t->has_next = false;
  }
  ObChord incoming;
  uint32_t timing;
  if (read_mail(t, &incoming, &timing)) adopt_chord(t, &incoming, timing, beat);

  ObClock *c = &t->clock;
  c->beat = beat;
  c->beats_per_frame = t->beats_per_frame;
  c->tempo = t->tempo;
  c->frames = frames;
  c->play_beat = t->play_beat;
  c->stop_beat = t->stop_beat;
  c->chord = t->chord;
  c->next = t->next;
  c->next_beat = t->next_beat;
  c->has_next = t->has_next;

  t->next_start = start + (int64_t)frames;
  t->end_beat = beat + (double)frames * t->beats_per_frame;
  t->cycles++;
  publish(t);
  return c;
}

const ObClock *ob_transport_clock(const ObTransport *transport) OB_REALTIME { return &transport->clock; }
