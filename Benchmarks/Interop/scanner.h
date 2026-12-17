#include <stddef.h>
#include <stdint.h>

// Buffer sizes are in elements. Offsets are relative to the start of this batch.
size_t find_lines(const uint8_t *bytes, size_t count, uint16_t *offsets, size_t capacity);

#include <stdbool.h>

// Returns method, thread, turn, item and text as concatenated UTF-8 with five exclusive end indices.
bool read_delta(const uint8_t *bytes, size_t count, uint8_t *out, size_t capacity, size_t *ends);
