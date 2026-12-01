#ifndef OB_NOTE_ROUTER_INTERNAL_H
#define OB_NOTE_ROUTER_INTERNAL_H

#include "ObliqueDSP.h"

struct ObNoteRouter {
  uint32_t held_by[128];
  uint8_t latched[128];
  uint8_t sounding[128];
  uint32_t hold_cc_down;
  uint32_t mode;
  uint32_t hold_cc;
  bool hold_on;
};

void ob_router_init(ObNoteRouter *router);

#endif
