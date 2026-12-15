#ifndef SERENA_CACCESSKIT_H_
#define SERENA_CACCESSKIT_H_

/*
 * Header-only AccessKit C-ABI struct subset (zero link-time dependency).
 * Guarantees exact C struct calling-convention ABI across arm64, x86_64 SysV,
 * and Win64 for by-value structs such as accesskit_rect and upstream
 * accesskit-c 0.23.2 action requests.
 */
#include <stdbool.h>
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
  uint8_t has_string_value;
  uint8_t has_numeric_value;
  const char *string_value;
  double numeric_value;
} serena_accesskit_action_request;

typedef struct serena_accesskit_raw_tree_id {
  uint8_t bytes[16];
} serena_accesskit_raw_tree_id;

typedef struct serena_accesskit_raw_point {
  double x;
  double y;
} serena_accesskit_raw_point;

typedef struct serena_accesskit_raw_text_position {
  serena_accesskit_node_id node;
  size_t character_index;
} serena_accesskit_raw_text_position;

typedef struct serena_accesskit_raw_text_selection {
  serena_accesskit_raw_text_position anchor;
  serena_accesskit_raw_text_position focus;
} serena_accesskit_raw_text_selection;

/* Read-only node properties. Slices borrow storage from the live native node. */
typedef struct serena_accesskit_lengths {
  size_t length;
  const uint8_t *values;
} serena_accesskit_lengths;

typedef struct serena_accesskit_opt_coords {
  bool has_value;
  size_t length;
  const float *values;
} serena_accesskit_opt_coords;

typedef struct serena_accesskit_opt_rect {
  bool has_value;
  serena_accesskit_rect value;
} serena_accesskit_opt_rect;

typedef struct serena_accesskit_opt_text_selection {
  bool has_value;
  serena_accesskit_raw_text_selection value;
} serena_accesskit_opt_text_selection;

typedef struct serena_accesskit_node_ids {
  size_t length;
  const serena_accesskit_node_id *values;
} serena_accesskit_node_ids;

typedef enum serena_accesskit_raw_action_data_tag {
  SERENA_ACCESSKIT_RAW_ACTION_DATA_CUSTOM_ACTION = 0,
  SERENA_ACCESSKIT_RAW_ACTION_DATA_VALUE = 1,
  SERENA_ACCESSKIT_RAW_ACTION_DATA_NUMERIC_VALUE = 2,
  SERENA_ACCESSKIT_RAW_ACTION_DATA_SCROLL_UNIT = 3,
  SERENA_ACCESSKIT_RAW_ACTION_DATA_SCROLL_HINT = 4,
  SERENA_ACCESSKIT_RAW_ACTION_DATA_SCROLL_TO_POINT = 5,
  SERENA_ACCESSKIT_RAW_ACTION_DATA_SET_SCROLL_OFFSET = 6,
  SERENA_ACCESSKIT_RAW_ACTION_DATA_SET_TEXT_SELECTION = 7,
} serena_accesskit_raw_action_data_tag;

typedef struct serena_accesskit_raw_action_data {
  serena_accesskit_raw_action_data_tag tag;
  union {
    struct {
      int32_t custom_action;
    } custom_action_variant;
    struct {
      char *value;
    } value_variant;
    struct {
      double numeric_value;
    } numeric_value_variant;
    struct {
      uint8_t scroll_unit;
    } scroll_unit_variant;
    struct {
      uint8_t scroll_hint;
    } scroll_hint_variant;
    struct {
      serena_accesskit_raw_point scroll_to_point;
    } scroll_to_point_variant;
    struct {
      serena_accesskit_raw_point set_scroll_offset;
    } set_scroll_offset_variant;
    struct {
      serena_accesskit_raw_text_selection set_text_selection;
    } set_text_selection_variant;
  } payload;
} serena_accesskit_raw_action_data;

typedef struct serena_accesskit_raw_opt_action_data {
  bool has_value;
  serena_accesskit_raw_action_data value;
} serena_accesskit_raw_opt_action_data;

typedef struct serena_accesskit_raw_action_request {
  uint8_t action;
  serena_accesskit_raw_tree_id target_tree;
  serena_accesskit_node_id target_node;
  serena_accesskit_raw_opt_action_data data;
} serena_accesskit_raw_action_request;

/*
 * Translates an upstream accesskit-c 0.23.2 `struct accesskit_action_request *`
 * into Serena's flat `serena_accesskit_action_request`. Any returned
 * `string_value` borrows memory from `raw_request` until
 * `accesskit_action_request_free(raw_request)` is invoked.
 */
void serena_accesskit_translate_action_request(
  const void *raw_request,
  serena_accesskit_action_request *out_translated
);

#endif /* SERENA_CACCESSKIT_H_ */
