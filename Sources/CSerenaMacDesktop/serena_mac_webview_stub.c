#include "include/cserena_mac_desktop.h"

SerenaMacWebViewHandle serena_mac_webview_create(
    void *ns_window,
    const SerenaMacWebViewConfig *config
) {
  (void)ns_window;
  (void)config;
  return NULL;
}

uint8_t serena_mac_webview_update_placement(
    SerenaMacWebViewHandle handle,
    const SerenaMacWebViewPlacement *placement
) {
  (void)handle;
  (void)placement;
  return 0u;
}

uint8_t serena_mac_webview_load_url(SerenaMacWebViewHandle handle, const char *utf8_url) {
  (void)handle;
  (void)utf8_url;
  return 0u;
}

uint8_t serena_mac_webview_load_html(
    SerenaMacWebViewHandle handle,
    const char *utf8_html,
    const char *utf8_base_url
) {
  (void)handle;
  (void)utf8_html;
  (void)utf8_base_url;
  return 0u;
}

uint8_t serena_mac_webview_go_back(SerenaMacWebViewHandle handle) {
  (void)handle;
  return 0u;
}

uint8_t serena_mac_webview_go_forward(SerenaMacWebViewHandle handle) {
  (void)handle;
  return 0u;
}

uint8_t serena_mac_webview_reload(SerenaMacWebViewHandle handle) {
  (void)handle;
  return 0u;
}

uint8_t serena_mac_webview_evaluate_js(SerenaMacWebViewHandle handle, const char *utf8_script) {
  (void)handle;
  (void)utf8_script;
  return 0u;
}

uint8_t serena_mac_webview_poll_message(
    SerenaMacWebViewHandle handle,
    char *name_out,
    size_t name_cap,
    size_t *name_len,
    char *body_out,
    size_t body_cap,
    size_t *body_len
) {
  (void)handle;
  (void)name_out;
  (void)name_cap;
  if (name_len) *name_len = 0u;
  (void)body_out;
  (void)body_cap;
  if (body_len) *body_len = 0u;
  return 0u;
}

uint8_t serena_mac_webview_capture_snapshot_rgba(
    SerenaMacWebViewHandle handle,
    uint32_t max_w,
    uint32_t max_h,
    uint32_t timeout_ms,
    SerenaMacWebViewSnapshot *out_snapshot
) {
  (void)handle;
  (void)max_w;
  (void)max_h;
  (void)timeout_ms;
  if (out_snapshot) {
    out_snapshot->width = 0u;
    out_snapshot->height = 0u;
    out_snapshot->rgba = NULL;
    out_snapshot->byte_len = 0u;
  }
  return 0u;
}

void serena_mac_webview_free_snapshot(SerenaMacWebViewSnapshot *snapshot) {
  if (!snapshot) return;
  snapshot->width = 0u;
  snapshot->height = 0u;
  snapshot->rgba = NULL;
  snapshot->byte_len = 0u;
}

uint8_t serena_mac_webview_get_state(
    SerenaMacWebViewHandle handle,
    SerenaMacWebViewState *out_state
) {
  (void)handle;
  if (out_state) {
    out_state->is_loading = 0u;
    out_state->can_go_back = 0u;
    out_state->can_go_forward = 0u;
    out_state->current_url = NULL;
    out_state->title = NULL;
    out_state->last_error = NULL;
  }
  return 0u;
}

void serena_mac_webview_free_state(SerenaMacWebViewState *state) {
  if (!state) return;
  state->is_loading = 0u;
  state->can_go_back = 0u;
  state->can_go_forward = 0u;
  state->current_url = NULL;
  state->title = NULL;
  state->last_error = NULL;
}

void serena_mac_webview_free_string(char *utf8_str) {
  (void)utf8_str;
}

void serena_mac_webview_destroy(SerenaMacWebViewHandle handle) {
  (void)handle;
}
