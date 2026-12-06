#include "include/cserena_accesskit_bridge.h"
#include "caccesskit.h"
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#if __has_include("caccesskitbin.h")
#include "caccesskitbin.h"

#if defined(ACCESSKIT_MACOS) || (defined(__linux__) && !defined(__ANDROID__)) || defined(_WIN32)
typedef void (*serena_bridge_ak_action_cb)(
  const serena_accesskit_action_request *request,
  void *userdata
);

typedef struct SerenaAKAdapterWrapper {
  void *native_adapter;
  serena_bridge_ak_action_cb swift_action_cb;
  void *swift_action_userdata;
} SerenaAKAdapterWrapper;

static void serena_ak_action_trampoline(
  struct accesskit_action_request *request,
  void *userdata
) {
  if (!request) {
    return;
  }
  SerenaAKAdapterWrapper *wrapper = (SerenaAKAdapterWrapper *)userdata;
  if (wrapper && wrapper->swift_action_cb) {
    serena_accesskit_action_request translated;
    memset(&translated, 0, sizeof(translated));
    translated.action = (uint8_t)request->action;
    translated.target = (uint64_t)request->target_node;
    if (request->data.has_value) {
      switch (request->data.value.tag) {
      case ACCESSKIT_ACTION_DATA_VALUE:
        translated.has_data = 1;
        translated.string_value = request->data.value.value;
        break;
      case ACCESSKIT_ACTION_DATA_NUMERIC_VALUE:
        translated.has_data = 1;
        translated.numeric_value = request->data.value.numeric_value;
        break;
      case ACCESSKIT_ACTION_DATA_CUSTOM_ACTION:
        translated.has_data = 1;
        translated.numeric_value = (double)request->data.value.custom_action;
        break;
      default:
        /* Unhandled action data variants keep has_data = 0 to avoid fabricating 0.0. */
        break;
      }
    }
    wrapper->swift_action_cb(&translated, wrapper->swift_action_userdata);
  }
  accesskit_action_request_free(request);
}
#endif

#if defined(ACCESSKIT_MACOS)
static void *serena_ak_macos_adapter_new(
  void *window,
  accesskit_activation_handler_callback activation_cb,
  void *activation_userdata,
  serena_bridge_ak_action_cb action_cb,
  void *action_userdata
) {
  if (!window || !activation_cb || !action_cb) {
    return NULL;
  }
  SerenaAKAdapterWrapper *wrapper =
    (SerenaAKAdapterWrapper *)calloc(1, sizeof(SerenaAKAdapterWrapper));
  if (!wrapper) {
    return NULL;
  }
  wrapper->swift_action_cb = action_cb;
  wrapper->swift_action_userdata = action_userdata;
  struct accesskit_macos_subclassing_adapter *adapter =
    accesskit_macos_subclassing_adapter_for_window(
      window,
      activation_cb,
      activation_userdata,
      serena_ak_action_trampoline,
      wrapper
    );
  if (!adapter) {
    free(wrapper);
    return NULL;
  }
  wrapper->native_adapter = adapter;
  return wrapper;
}

static struct accesskit_macos_queued_events *serena_ak_macos_adapter_update(
  void *wrapped,
  accesskit_tree_update_factory factory,
  void *userdata
) {
  SerenaAKAdapterWrapper *wrapper = (SerenaAKAdapterWrapper *)wrapped;
  if (!wrapper || !wrapper->native_adapter || !factory) {
    return NULL;
  }
  return accesskit_macos_subclassing_adapter_update_if_active(
    (struct accesskit_macos_subclassing_adapter *)wrapper->native_adapter,
    factory,
    userdata
  );
}

static void serena_ak_macos_adapter_free(void *wrapped) {
  SerenaAKAdapterWrapper *wrapper = (SerenaAKAdapterWrapper *)wrapped;
  if (!wrapper) {
    return;
  }
  if (wrapper->native_adapter) {
    accesskit_macos_subclassing_adapter_free(
      (struct accesskit_macos_subclassing_adapter *)wrapper->native_adapter
    );
  }
  free(wrapper);
}
#elif defined(__linux__) && !defined(__ANDROID__)
static void *serena_ak_unix_adapter_new(
  accesskit_activation_handler_callback activation_cb,
  void *activation_userdata,
  serena_bridge_ak_action_cb action_cb,
  void *action_userdata,
  accesskit_deactivation_handler_callback deactivation_cb,
  void *deactivation_userdata
) {
  if (!activation_cb || !action_cb || !deactivation_cb) {
    return NULL;
  }
  SerenaAKAdapterWrapper *wrapper =
    (SerenaAKAdapterWrapper *)calloc(1, sizeof(SerenaAKAdapterWrapper));
  if (!wrapper) {
    return NULL;
  }
  wrapper->swift_action_cb = action_cb;
  wrapper->swift_action_userdata = action_userdata;
  struct accesskit_unix_adapter *adapter = accesskit_unix_adapter_new(
    activation_cb,
    activation_userdata,
    serena_ak_action_trampoline,
    wrapper,
    deactivation_cb,
    deactivation_userdata
  );
  if (!adapter) {
    free(wrapper);
    return NULL;
  }
  wrapper->native_adapter = adapter;
  return wrapper;
}

static void serena_ak_unix_adapter_update(
  void *wrapped,
  accesskit_tree_update_factory factory,
  void *userdata
) {
  SerenaAKAdapterWrapper *wrapper = (SerenaAKAdapterWrapper *)wrapped;
  if (!wrapper || !wrapper->native_adapter || !factory) {
    return;
  }
  accesskit_unix_adapter_update_if_active(
    (struct accesskit_unix_adapter *)wrapper->native_adapter,
    factory,
    userdata
  );
}

static void serena_ak_unix_adapter_free(void *wrapped) {
  SerenaAKAdapterWrapper *wrapper = (SerenaAKAdapterWrapper *)wrapped;
  if (!wrapper) {
    return;
  }
  if (wrapper->native_adapter) {
    accesskit_unix_adapter_free(
      (struct accesskit_unix_adapter *)wrapper->native_adapter
    );
  }
  free(wrapper);
}
#elif defined(_WIN32)
static void *serena_ak_windows_adapter_new(
  HWND hwnd,
  accesskit_activation_handler_callback activation_cb,
  void *activation_userdata,
  serena_bridge_ak_action_cb action_cb,
  void *action_userdata
) {
  if (!hwnd || !activation_cb || !action_cb) {
    return NULL;
  }
  SerenaAKAdapterWrapper *wrapper =
    (SerenaAKAdapterWrapper *)calloc(1, sizeof(SerenaAKAdapterWrapper));
  if (!wrapper) {
    return NULL;
  }
  wrapper->swift_action_cb = action_cb;
  wrapper->swift_action_userdata = action_userdata;
  struct accesskit_windows_subclassing_adapter *adapter =
    accesskit_windows_subclassing_adapter_new(
      hwnd,
      activation_cb,
      activation_userdata,
      serena_ak_action_trampoline,
      wrapper
    );
  if (!adapter) {
    free(wrapper);
    return NULL;
  }
  wrapper->native_adapter = adapter;
  return wrapper;
}

static struct accesskit_windows_queued_events *serena_ak_windows_adapter_update(
  void *wrapped,
  accesskit_tree_update_factory factory,
  void *userdata
) {
  SerenaAKAdapterWrapper *wrapper = (SerenaAKAdapterWrapper *)wrapped;
  if (!wrapper || !wrapper->native_adapter || !factory) {
    return NULL;
  }
  return accesskit_windows_subclassing_adapter_update_if_active(
    (struct accesskit_windows_subclassing_adapter *)wrapper->native_adapter,
    factory,
    userdata
  );
}

static void serena_ak_windows_adapter_free(void *wrapped) {
  SerenaAKAdapterWrapper *wrapper = (SerenaAKAdapterWrapper *)wrapped;
  if (!wrapper) {
    return;
  }
  if (wrapper->native_adapter) {
    accesskit_windows_subclassing_adapter_free(
      (struct accesskit_windows_subclassing_adapter *)wrapper->native_adapter
    );
  }
  free(wrapper);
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
  SERENA_AK_SYM("accesskit_tree_new", accesskit_tree_info_new),
  SERENA_AK_SYM("accesskit_tree_info_new", accesskit_tree_info_new),
  SERENA_AK_SYM(
    "accesskit_tree_update_with_capacity_and_focus",
    accesskit_tree_update_with_capacity_and_focus
  ),
  SERENA_AK_SYM("accesskit_tree_update_push_node", accesskit_tree_update_push_node),
  SERENA_AK_SYM("accesskit_tree_update_set_tree", accesskit_tree_update_set_tree_info),
  SERENA_AK_SYM("accesskit_tree_update_set_tree_info", accesskit_tree_update_set_tree_info),
  SERENA_AK_SYM("accesskit_tree_update_free", accesskit_tree_update_free),
#if defined(ACCESSKIT_MACOS)
  SERENA_AK_SYM(
    "accesskit_macos_subclassing_adapter_for_window",
    serena_ak_macos_adapter_new
  ),
  SERENA_AK_SYM(
    "accesskit_macos_subclassing_adapter_update_if_active",
    serena_ak_macos_adapter_update
  ),
  SERENA_AK_SYM("accesskit_macos_subclassing_adapter_free", serena_ak_macos_adapter_free),
  SERENA_AK_SYM("accesskit_macos_queued_events_raise", accesskit_macos_queued_events_raise),
#elif defined(__linux__) && !defined(__ANDROID__)
  SERENA_AK_SYM("accesskit_unix_adapter_new", serena_ak_unix_adapter_new),
  SERENA_AK_SYM("accesskit_unix_adapter_update_if_active", serena_ak_unix_adapter_update),
  SERENA_AK_SYM("accesskit_unix_adapter_free", serena_ak_unix_adapter_free),
#elif defined(_WIN32)
  SERENA_AK_SYM("accesskit_windows_subclassing_adapter_new", serena_ak_windows_adapter_new),
  SERENA_AK_SYM(
    "accesskit_windows_subclassing_adapter_update_if_active",
    serena_ak_windows_adapter_update
  ),
  SERENA_AK_SYM("accesskit_windows_subclassing_adapter_free", serena_ak_windows_adapter_free),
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
