#include "include/caccesskit.h"

_Static_assert(sizeof(serena_accesskit_rect) == 32, "accesskit_rect must be 32 bytes (4 doubles)");

int serena_caccesskit_header_abi_marker(void) {
  return (int)sizeof(serena_accesskit_rect);
}
