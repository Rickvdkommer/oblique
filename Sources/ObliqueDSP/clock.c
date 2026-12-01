// Chords, and the free-running clock used by tests and offline renders.
// The live engine's clocks come from the transport (transport.c).

#include <string.h>
#include "ObliqueDSP.h"

void ob_chord_set(ObChord *chord, uint8_t degree, const uint8_t *notes, const uint8_t *velocities,
                  uint32_t note_count, const uint8_t *tones, uint32_t tone_count) {
  memset(chord, 0, sizeof *chord);
  if (note_count > OB_CHORD_MAX_NOTES) note_count = OB_CHORD_MAX_NOTES;
  if (tone_count > OB_CHORD_MAX_NOTES) tone_count = OB_CHORD_MAX_NOTES;
  chord->degree = degree;
  chord->note_count = (uint8_t)note_count;
  chord->tone_count = (uint8_t)tone_count;
  for (uint32_t i = 0; i < note_count; i++) {
    chord->notes[i] = notes[i] & 0x7F;
    uint8_t velocity = velocities ? velocities[i] & 0x7F : 100;
    chord->velocities[i] = velocity ? velocity : 1;
  }
  for (uint32_t i = 0; i < tone_count; i++) chord->tones[i] = tones[i] % 12;
  chord->root = tone_count > 0 ? chord->tones[0] : 0;
  chord->fifth = tone_count > 2 ? chord->tones[2] : (uint8_t)((chord->root + 7) % 12);
}

bool ob_chord_same(const ObChord *a, const ObChord *b) OB_REALTIME {
  if (a->note_count != b->note_count || a->tone_count != b->tone_count) return false;
  for (uint32_t i = 0; i < a->note_count; i++) {
    if (a->notes[i] != b->notes[i] || a->velocities[i] != b->velocities[i]) return false;
  }
  for (uint32_t i = 0; i < a->tone_count; i++) {
    if (a->tones[i] != b->tones[i]) return false;
  }
  return true;
}

void ob_clock_init(ObClock *clock, float tempo, double sample_rate, uint32_t frames) {
  memset(clock, 0, sizeof *clock);
  clock->tempo = tempo;
  clock->beats_per_frame = (double)tempo / (60.0 * sample_rate);
  clock->frames = frames;
  clock->play_beat = INFINITY;
  clock->stop_beat = INFINITY;
}

void ob_clock_step(ObClock *clock, uint32_t frames) {
  clock->beat += (double)clock->frames * clock->beats_per_frame;
  clock->frames = frames;
  if (clock->has_next && clock->next_beat <= clock->beat + 1e-6 * clock->beats_per_frame) {
    clock->chord = clock->next;
    clock->has_next = false;
  }
}
