#include "include/caccesskit.h"
#include <string.h>

_Static_assert(sizeof(serena_accesskit_rect) == 32, "accesskit_rect must be 32 bytes (4 doubles)");
_Static_assert(
  sizeof(serena_accesskit_raw_tree_id) == 16,
  "accesskit_tree_id must be 16 bytes"
);
#if defined(__LP64__) || defined(_WIN64)
_Static_assert(
  offsetof(serena_accesskit_raw_action_request, target_node) == 24,
  "accesskit_action_request.target_node must be at offset 24 on 64-bit targets"
);
_Static_assert(
  offsetof(serena_accesskit_raw_action_request, data) == 32,
  "accesskit_action_request.data must be at offset 32 on 64-bit targets"
);
#endif

int serena_caccesskit_header_abi_marker(void) {
  return (int)sizeof(serena_accesskit_rect);
}

void serena_accesskit_translate_action_request(
  const void *raw_request,
  serena_accesskit_action_request *out_translated
) {
  if (!out_translated) {
    return;
  }
  memset(out_translated, 0, sizeof(*out_translated));
  if (!raw_request) {
    return;
  }
  const serena_accesskit_raw_action_request *req =
    (const serena_accesskit_raw_action_request *)raw_request;
  out_translated->action = req->action;
  out_translated->target = req->target_node;
  if (!req->data.has_value) {
    return;
  }
  switch (req->data.value.tag) {
  case SERENA_ACCESSKIT_RAW_ACTION_DATA_VALUE:
    out_translated->has_data = 1;
    if (req->data.value.payload.value_variant.value != NULL) {
      out_translated->has_string_value = 1;
      out_translated->string_value = req->data.value.payload.value_variant.value;
    }
    break;
  case SERENA_ACCESSKIT_RAW_ACTION_DATA_NUMERIC_VALUE:
    out_translated->has_data = 1;
    out_translated->has_numeric_value = 1;
    out_translated->numeric_value = req->data.value.payload.numeric_value_variant.numeric_value;
    break;
  case SERENA_ACCESSKIT_RAW_ACTION_DATA_CUSTOM_ACTION:
    out_translated->has_data = 1;
    out_translated->has_numeric_value = 1;
    out_translated->numeric_value =
      (double)req->data.value.payload.custom_action_variant.custom_action;
    break;
  default:
    /* Unhandled action data variants keep has_data = 0 to avoid fabricating payloads. */
    break;
  }
}
