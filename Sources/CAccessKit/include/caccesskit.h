#ifndef SERENA_CACCESSKIT_H_
#define SERENA_CACCESSKIT_H_

/*
 * Header-only AccessKit C-ABI struct subset (zero link-time dependency).
 * Guarantees exact C struct calling-convention ABI across arm64, x86_64 SysV,
 * and Win64 for by-value structs such as accesskit_rect.
 */
#include <stddef.h>
#include <stdint.h>

typedef struct serena_accesskit_rect {
  double x0;
  double y0;
  double x1;
  double y1;
} serena_accesskit_rect;

typedef uint64_t serena_accesskit_node_id;

typedef struct serena_accesskit_opt_string {
  uint8_t has_value;
  const char *value;
} serena_accesskit_opt_string;

typedef struct serena_accesskit_action_request {
  uint8_t action;
  serena_accesskit_node_id target;
  uint8_t has_data;
  const char *string_value;
  double numeric_value;
} serena_accesskit_action_request;

#endif /* SERENA_CACCESSKIT_H_ */
