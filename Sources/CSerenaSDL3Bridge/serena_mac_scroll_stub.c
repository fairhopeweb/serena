#include "include/cserena_sdl3_bridge.h"

void *serena_mac_scroll_install(
    void *ns_window,
    SerenaMacScrollWakeFn wake_fn,
    void *wake_context
) {
  (void)ns_window;
  (void)wake_fn;
  (void)wake_context;
  return NULL;
}

size_t serena_mac_scroll_drain(
    void *monitor_handle,
    SerenaMacScrollSample *out_samples,
    size_t max_samples
) {
  (void)monitor_handle;
  (void)out_samples;
  (void)max_samples;
  return 0;
}

void serena_mac_scroll_uninstall(void *monitor_handle) {
  (void)monitor_handle;
}
