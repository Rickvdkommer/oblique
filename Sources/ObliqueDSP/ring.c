#include <stdatomic.h>
#include <stdlib.h>
#include "ObliqueDSP.h"

struct ObRing {
  _Atomic uint32_t head;
  char pad0[60];
  _Atomic uint32_t tail;
  char pad1[60];
  uint32_t mask;
  uint32_t *buffer;
};

ObRing *ob_ring_create(uint32_t capacity) {
  uint32_t size = 16;
  while (size < capacity) size <<= 1;
  ObRing *ring = calloc(1, sizeof(ObRing));
  ring->buffer = calloc(size, sizeof(uint32_t));
  ring->mask = size - 1;
  return ring;
}

void ob_ring_destroy(ObRing *ring) {
  if (!ring) return;
  free(ring->buffer);
  free(ring);
}

bool ob_ring_push(ObRing *ring, uint32_t value) OB_REALTIME {
  uint32_t head = atomic_load_explicit(&ring->head, memory_order_relaxed);
  uint32_t tail = atomic_load_explicit(&ring->tail, memory_order_acquire);
  if (head - tail > ring->mask) return false;
  ring->buffer[head & ring->mask] = value;
  atomic_store_explicit(&ring->head, head + 1, memory_order_release);
  return true;
}

bool ob_ring_pop(ObRing *ring, uint32_t *value) OB_REALTIME {
  uint32_t tail = atomic_load_explicit(&ring->tail, memory_order_relaxed);
  uint32_t head = atomic_load_explicit(&ring->head, memory_order_acquire);
  if (tail == head) return false;
  *value = ring->buffer[tail & ring->mask];
  atomic_store_explicit(&ring->tail, tail + 1, memory_order_release);
  return true;
}
