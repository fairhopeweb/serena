#include "include/cserena_mac_scroll.h"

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

void serena_mac_window_apply_titlebar_style(void *ns_window, uint8_t style) {
  (void)ns_window;
  (void)style;
}

uint8_t serena_mac_window_get_safe_area_insets(
    void *ns_window,
    float *out_top,
    float *out_leading,
    float *out_bottom,
    float *out_trailing
) {
  (void)ns_window;
  if (out_top) *out_top = 0.0f;
  if (out_leading) *out_leading = 0.0f;
  if (out_bottom) *out_bottom = 0.0f;
  if (out_trailing) *out_trailing = 0.0f;
  return 0u;
}

uint8_t serena_mac_window_is_in_live_resize(void *ns_window) {
  (void)ns_window;
  return 0u;
}

uint8_t serena_mac_window_verify_non_window_safety(void) {
  return 1u;
}
