#include <stdlib.h>
#include <string.h>
#include "note_router_internal.h"

static void emit(ObMidiSink sink, void *context, uint32_t status, uint32_t d1, uint32_t d2) OB_REALTIME {
  sink(context, ob_pack(0, status, d1, d2));
}

// Keys held by a player; the hands' chord source is never latched.
#define PLAYER_SOURCES (~(1u << OB_SOURCE_HANDS))

static bool any_held(const ObNoteRouter *router) {
  for (int i = 0; i < 128; i++) {
    if (router->held_by[i] & PLAYER_SOURCES) return true;
  }
  return false;
}

static void silence_if_free(ObNoteRouter *router, int note, ObMidiSink sink, void *context) OB_REALTIME {
  if (!router->held_by[note] && !router->latched[note] && router->sounding[note]) {
    emit(sink, context, 0x80, (uint32_t)note, 0);
    router->sounding[note] = 0;
  }
}

static void release_latch(ObNoteRouter *router, ObMidiSink sink, void *context) OB_REALTIME {
  for (int i = 0; i < 128; i++) {
    if (!router->latched[i]) continue;
    router->latched[i] = 0;
    silence_if_free(router, i, sink, context);
  }
}

static void release_all(ObNoteRouter *router, ObMidiSink sink, void *context) OB_REALTIME {
  for (int i = 0; i < 128; i++) {
    if (router->sounding[i]) emit(sink, context, 0x80, (uint32_t)i, 0);
  }
  memset(router->held_by, 0, sizeof(router->held_by));
  memset(router->latched, 0, sizeof(router->latched));
  memset(router->sounding, 0, sizeof(router->sounding));
  router->hold_cc_down = 0;
  router->hold_on = false;
}

static void note_on(ObNoteRouter *router, uint32_t source, uint32_t note, uint32_t velocity,
                    ObMidiSink sink, void *context) OB_REALTIME {
  bool player = source != OB_SOURCE_HANDS;
  if (player && router->mode == OB_HOLD_REPLACE && router->hold_on && !any_held(router)) {
    release_latch(router, sink, context);
  }
  router->held_by[note] |= 1u << source;
  if (router->sounding[note]) emit(sink, context, 0x80, note, 0);
  emit(sink, context, 0x90, note, velocity);
  router->sounding[note] = 1;
  if (player && router->mode == OB_HOLD_REPLACE && router->hold_on) router->latched[note] = 1;
}

static void note_off(ObNoteRouter *router, uint32_t source, uint32_t note, ObMidiSink sink, void *context) OB_REALTIME {
  router->held_by[note] &= ~(1u << source);
  silence_if_free(router, (int)note, sink, context);
}

static void hold_tap(ObNoteRouter *router, ObMidiSink sink, void *context) OB_REALTIME {
  if (router->mode == OB_HOLD_REPLACE) {
    router->hold_on = !router->hold_on;
    if (router->hold_on) {
      for (int i = 0; i < 128; i++) {
        if (router->held_by[i] & PLAYER_SOURCES) router->latched[i] = 1;
      }
    } else {
      release_latch(router, sink, context);
    }
    return;
  }
  if (!any_held(router)) {
    release_latch(router, sink, context);
    return;
  }
  for (int i = 0; i < 128; i++) {
    if (router->held_by[i] & PLAYER_SOURCES) {
      router->latched[i] = 1;
    } else if (router->latched[i]) {
      router->latched[i] = 0;
      silence_if_free(router, i, sink, context);
    }
  }
}

static void release_source(ObNoteRouter *router, uint32_t source, ObMidiSink sink, void *context) OB_REALTIME {
  uint32_t bit = 1u << source;
  for (uint32_t i = 0; i < 128; i++) {
    if (router->held_by[i] & bit) note_off(router, source, i, sink, context);
  }
  router->hold_cc_down &= ~bit;
}

void ob_router_init(ObNoteRouter *router) {
  memset(router, 0, sizeof(*router));
  router->mode = OB_HOLD_CAPTURE;
  router->hold_cc = 64;
}

ObNoteRouter *ob_router_create(void) {
  ObNoteRouter *router = malloc(sizeof(ObNoteRouter));
  ob_router_init(router);
  return router;
}

void ob_router_destroy(ObNoteRouter *router) { free(router); }

void ob_router_reset(ObNoteRouter *router) {
  uint32_t mode = router->mode;
  uint32_t cc = router->hold_cc;
  ob_router_init(router);
  router->mode = mode;
  router->hold_cc = cc;
}

void ob_router_configure(ObNoteRouter *router, uint32_t hold_mode, uint32_t hold_cc) OB_REALTIME {
  if (hold_mode != router->mode) {
    router->mode = hold_mode;
    router->hold_on = false;
    for (int i = 0; i < 128; i++) router->latched[i] = 0;
  }
  if (hold_cc != router->hold_cc) {
    router->hold_cc = hold_cc & 0x7F;
    router->hold_cc_down = 0;
  }
}

void ob_router_handle(ObNoteRouter *router, uint32_t packed, ObMidiSink sink, void *context) OB_REALTIME {
  uint32_t source = ob_msg_source(packed);
  uint32_t status = ob_msg_status(packed);
  uint32_t d1 = ob_msg_data1(packed);
  uint32_t d2 = ob_msg_data2(packed);

  if (status == OB_MSG_COMMAND) {
    switch (d1) {
      case OB_CMD_HOLD_TAP: hold_tap(router, sink, context); break;
      case OB_CMD_PANIC:
        release_all(router, sink, context);
        emit(sink, context, 0xB0, 120, 0);
        break;
      case OB_CMD_RELEASE_SOURCE: release_source(router, d2 & 0x1F, sink, context); break;
      default: break;
    }
    return;
  }

  switch (status & 0xF0) {
    case 0x90:
      if (d2 > 0) {
        note_on(router, source, d1, d2, sink, context);
      } else {
        note_off(router, source, d1, sink, context);
      }
      return;
    case 0x80:
      note_off(router, source, d1, sink, context);
      return;
    case 0xB0:
      if (d1 == router->hold_cc) {
        uint32_t bit = 1u << source;
        bool down = d2 >= 64;
        bool was_down = (router->hold_cc_down & bit) != 0;
        if (down && !was_down) {
          router->hold_cc_down |= bit;
          hold_tap(router, sink, context);
        } else if (!down && was_down) {
          router->hold_cc_down &= ~bit;
        }
        return;
      }
      if (d1 == 123) {
        release_all(router, sink, context);
        return;
      }
      if (d1 == 120) {
        release_all(router, sink, context);
        emit(sink, context, 0xB0, 120, 0);
        return;
      }
      break;
    default:
      break;
  }
  sink(context, packed & 0x00FFFFFFu);
}

void ob_router_state(const ObNoteRouter *router, uint64_t held[2], uint64_t latched[2]) OB_REALTIME {
  held[0] = held[1] = latched[0] = latched[1] = 0;
  for (int i = 0; i < 128; i++) {
    uint64_t bit = 1ull << (i & 63);
    if (router->held_by[i]) held[i >> 6] |= bit;
    if (router->latched[i]) latched[i >> 6] |= bit;
  }
}
