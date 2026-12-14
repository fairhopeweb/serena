#include "include/cserena_accesskit_bridge.h"
#include "caccesskit.h"
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#if __has_include("caccesskitbin.h")
#include "caccesskitbin.h"

_Static_assert(sizeof(accesskit_role) == 1, "AccessKit role ABI");
_Static_assert(sizeof(accesskit_action) == 1, "AccessKit action ABI");
_Static_assert(
  ACCESSKIT_ROLE_LIST_ITEM == 7 && ACCESSKIT_ROLE_BUTTON == 18 && ACCESSKIT_ROLE_LIST == 24 &&
  ACCESSKIT_ROLE_TAB == 120 && ACCESSKIT_ROLE_WINDOW == 133, "role codes");
_Static_assert(
  _Generic(&accesskit_node_set_selected, void (*)(struct accesskit_node *, bool): 1, default: 0),
  "accesskit_node_set_selected ABI mismatch"
);
_Static_assert(ACCESSKIT_ACTION_CLICK == 0 && ACCESSKIT_ACTION_FOCUS == 1 &&
               ACCESSKIT_ACTION_BLUR == 2 && ACCESSKIT_ACTION_COLLAPSE == 3 &&
               ACCESSKIT_ACTION_EXPAND == 4 && ACCESSKIT_ACTION_CUSTOM_ACTION == 5 &&
               ACCESSKIT_ACTION_DECREMENT == 6 && ACCESSKIT_ACTION_INCREMENT == 7 &&
               ACCESSKIT_ACTION_SCROLL_INTO_VIEW == 15 && ACCESSKIT_ACTION_SET_VALUE == 20 &&
               ACCESSKIT_ACTION_SHOW_CONTEXT_MENU == 21, "action codes");

_Static_assert(
  sizeof(serena_accesskit_rect) == sizeof(struct accesskit_rect),
  "serena_accesskit_rect size mismatch with accesskit_rect"
);
_Static_assert(
  sizeof(serena_accesskit_raw_tree_id) == sizeof(struct accesskit_tree_id),
  "serena_accesskit_raw_tree_id size mismatch with accesskit_tree_id"
);
_Static_assert(
  sizeof(serena_accesskit_raw_action_data) == sizeof(struct accesskit_action_data),
  "serena_accesskit_raw_action_data size mismatch with accesskit_action_data"
);
_Static_assert(
  offsetof(serena_accesskit_raw_action_data, tag) == offsetof(struct accesskit_action_data, tag),
  "action_data.tag offset mismatch"
);
_Static_assert(
  offsetof(serena_accesskit_raw_action_data, payload.custom_action_variant.custom_action)
    == offsetof(struct accesskit_action_data, custom_action),
  "action_data.custom_action offset mismatch"
);
_Static_assert(
  offsetof(serena_accesskit_raw_action_data, payload.value_variant.value)
    == offsetof(struct accesskit_action_data, value),
  "action_data.value offset mismatch"
);
_Static_assert(
  offsetof(serena_accesskit_raw_action_data, payload.numeric_value_variant.numeric_value)
    == offsetof(struct accesskit_action_data, numeric_value),
  "action_data.numeric_value offset mismatch"
);
_Static_assert(
  sizeof(serena_accesskit_raw_opt_action_data) == sizeof(struct accesskit_opt_action_data),
  "serena_accesskit_raw_opt_action_data size mismatch with accesskit_opt_action_data"
);
_Static_assert(
  offsetof(serena_accesskit_raw_opt_action_data, has_value)
    == offsetof(struct accesskit_opt_action_data, has_value),
  "opt_action_data.has_value offset mismatch"
);
_Static_assert(
  offsetof(serena_accesskit_raw_opt_action_data, value)
    == offsetof(struct accesskit_opt_action_data, value),
  "opt_action_data.value offset mismatch"
);
_Static_assert(
  sizeof(serena_accesskit_raw_action_request) == sizeof(struct accesskit_action_request),
  "serena_accesskit_raw_action_request size mismatch with accesskit_action_request"
);
_Static_assert(
  offsetof(serena_accesskit_raw_action_request, action)
    == offsetof(struct accesskit_action_request, action),
  "action_request.action offset mismatch"
);
_Static_assert(
  offsetof(serena_accesskit_raw_action_request, target_tree)
    == offsetof(struct accesskit_action_request, target_tree),
  "action_request.target_tree offset mismatch"
);
_Static_assert(
  offsetof(serena_accesskit_raw_action_request, target_node)
    == offsetof(struct accesskit_action_request, target_node),
  "action_request.target_node offset mismatch"
);
_Static_assert(
  offsetof(serena_accesskit_raw_action_request, data)
    == offsetof(struct accesskit_action_request, data),
  "action_request.data offset mismatch"
);
_Static_assert(
  (int)SERENA_ACCESSKIT_RAW_ACTION_DATA_CUSTOM_ACTION == (int)ACCESSKIT_ACTION_DATA_CUSTOM_ACTION,
  "CUSTOM_ACTION tag mismatch"
);
_Static_assert(
  (int)SERENA_ACCESSKIT_RAW_ACTION_DATA_VALUE == (int)ACCESSKIT_ACTION_DATA_VALUE,
  "VALUE tag mismatch"
);
_Static_assert(
  (int)SERENA_ACCESSKIT_RAW_ACTION_DATA_NUMERIC_VALUE == (int)ACCESSKIT_ACTION_DATA_NUMERIC_VALUE,
  "NUMERIC_VALUE tag mismatch"
);

#if defined(ACCESSKIT_MACOS)
#include <objc/runtime.h>
#include <pthread.h>

// Only an SDL3Window can require forwarding. The upstream function installs a
// permanent method, so it must come from the statically linked archive, once on
// the owning thread, never from a dlopen override or on NSWindow itself.
static struct accesskit_macos_subclassing_adapter *serena_ak_for_window(
    void *window, accesskit_activation_handler_callback activation, void *activation_ctx,
    accesskit_action_handler_callback action, void *action_ctx) {
  if (!window || !pthread_main_np()) return NULL;
  static bool installed = false;
  const char *name = object_getClassName((id)window);
  if (!installed && name && strcmp(name, "SDL3Window") == 0) {
    accesskit_macos_add_focus_forwarder_to_window_class(name);
    installed = true;
  }
  return accesskit_macos_subclassing_adapter_for_window(
      window, activation, activation_ctx, action, action_ctx);
}
#endif

typedef struct SerenaAKSymEntry {
  const char *name;
  const void *addr;
} SerenaAKSymEntry;

#define SERENA_AK_SYM(key, fn) { key, (const void *)(uintptr_t)&fn }

static const SerenaAKSymEntry kSerenaAKSymbols[] = {
  SERENA_AK_SYM("accesskit_node_new", accesskit_node_new),
  SERENA_AK_SYM("accesskit_node_free", accesskit_node_free),
  SERENA_AK_SYM("accesskit_node_set_label", accesskit_node_set_label),
  SERENA_AK_SYM("accesskit_node_push_child", accesskit_node_push_child),
  SERENA_AK_SYM("accesskit_node_set_bounds", accesskit_node_set_bounds),
  SERENA_AK_SYM("accesskit_node_add_action", accesskit_node_add_action),
  SERENA_AK_SYM("accesskit_node_set_value", accesskit_node_set_value),
  SERENA_AK_SYM("accesskit_node_set_disabled", accesskit_node_set_disabled),
  SERENA_AK_SYM("accesskit_node_set_selected", accesskit_node_set_selected),
  SERENA_AK_SYM("accesskit_tree_update_get_tree_id", accesskit_tree_update_get_tree_id),
  SERENA_AK_SYM("accesskit_tree_info_new", accesskit_tree_info_new),
  SERENA_AK_SYM(
    "accesskit_tree_update_with_capacity_and_focus",
    accesskit_tree_update_with_capacity_and_focus
  ),
  SERENA_AK_SYM("accesskit_tree_update_push_node", accesskit_tree_update_push_node),
  SERENA_AK_SYM("accesskit_tree_update_set_tree_info", accesskit_tree_update_set_tree_info),
  SERENA_AK_SYM("accesskit_tree_update_free", accesskit_tree_update_free),
  SERENA_AK_SYM("accesskit_action_request_free", accesskit_action_request_free),
#if defined(ACCESSKIT_MACOS)
  SERENA_AK_SYM(
    "accesskit_macos_subclassing_adapter_for_window",
    serena_ak_for_window
  ),
  SERENA_AK_SYM(
    "accesskit_macos_subclassing_adapter_update_if_active",
    accesskit_macos_subclassing_adapter_update_if_active
  ),
  SERENA_AK_SYM(
    "accesskit_macos_subclassing_adapter_free",
    accesskit_macos_subclassing_adapter_free
  ),
  SERENA_AK_SYM(
    "accesskit_macos_subclassing_adapter_update_view_focus_state",
    accesskit_macos_subclassing_adapter_update_view_focus_state
  ),
  SERENA_AK_SYM("accesskit_macos_queued_events_raise", accesskit_macos_queued_events_raise),
#elif defined(__linux__) && !defined(__ANDROID__)
  SERENA_AK_SYM("accesskit_unix_adapter_new", accesskit_unix_adapter_new),
  SERENA_AK_SYM("accesskit_unix_adapter_update_if_active", accesskit_unix_adapter_update_if_active),
  SERENA_AK_SYM(
    "accesskit_unix_adapter_update_window_focus_state",
    accesskit_unix_adapter_update_window_focus_state
  ),
  SERENA_AK_SYM(
    "accesskit_unix_adapter_set_root_window_bounds",
    accesskit_unix_adapter_set_root_window_bounds
  ),
  SERENA_AK_SYM("accesskit_unix_adapter_free", accesskit_unix_adapter_free),
#elif defined(_WIN32)
  SERENA_AK_SYM(
    "accesskit_windows_subclassing_adapter_new",
    accesskit_windows_subclassing_adapter_new
  ),
  SERENA_AK_SYM(
    "accesskit_windows_subclassing_adapter_update_if_active",
    accesskit_windows_subclassing_adapter_update_if_active
  ),
  SERENA_AK_SYM(
    "accesskit_windows_subclassing_adapter_free",
    accesskit_windows_subclassing_adapter_free
  ),
  SERENA_AK_SYM("accesskit_windows_queued_events_raise", accesskit_windows_queued_events_raise),
#endif
};

const void *serena_accesskit_bundled_symbol(const char *name) {
  if (!name) {
    return NULL;
  }
  const size_t count = sizeof(kSerenaAKSymbols) / sizeof(kSerenaAKSymbols[0]);
  for (size_t i = 0; i < count; ++i) {
    if (strcmp(kSerenaAKSymbols[i].name, name) == 0) {
      return kSerenaAKSymbols[i].addr;
    }
  }
  return NULL;
}
#else
const void *serena_accesskit_bundled_symbol(const char *name) {
  (void)name;
  return NULL;
}
#endif
