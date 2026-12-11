#ifndef SERENA_CSERENA_MAC_WEBVIEW_H_
#define SERENA_CSERENA_MAC_WEBVIEW_H_

#include <stddef.h>
#include <stdint.h>

#include "cserena_mac_open_url.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef void *SerenaMacWebViewHandle;

enum {
  SERENA_MAC_WEBVIEW_MSG_QUEUE_CAP = 64u,
  SERENA_MAC_WEBVIEW_MSG_NAME_MAX_BYTES = 256u,
  SERENA_MAC_WEBVIEW_MSG_BODY_MAX_BYTES = 65536u,
  SERENA_MAC_WEBVIEW_SNAPSHOT_MAX_DIM = 4096u,
  SERENA_MAC_WEBVIEW_SNAPSHOT_MAX_BYTES = 67108864u
};

typedef struct SerenaMacWebViewConfig {
  uint8_t javascript_enabled;
  uint8_t enforce_allowed_hosts;
  const char *custom_user_agent;
  const char *const *allowed_hosts;
  size_t allowed_host_count;
  const char *const *script_handler_names;
  size_t script_handler_count;
  SerenaMacWakeFn wake_fn;
  void *wake_ctx;
} SerenaMacWebViewConfig;

typedef struct SerenaMacWebViewPlacement {
  float x;
  float y;
  float width;
  float height;
  float clip_x;
  float clip_y;
  float clip_width;
  float clip_height;
  float corner_radius;
  float opacity;
  uint8_t is_hidden;
} SerenaMacWebViewPlacement;

typedef struct SerenaMacWebViewSnapshot {
  uint32_t width;
  uint32_t height;
  uint8_t *rgba;
  size_t byte_len;
} SerenaMacWebViewSnapshot;

typedef struct SerenaMacWebViewState {
  uint8_t is_loading;
  uint8_t can_go_back;
  uint8_t can_go_forward;
  char *current_url;
  char *title;
  char *last_error;
} SerenaMacWebViewState;

/*
 * Creates a macOS WKWebView inside a clipping container NSView attached to
 * ns_window.contentView (when ns_window is a valid NSWindow) or an unshown
 * offscreen backing window (when ns_window is NULL). Must run on main thread.
 */
SerenaMacWebViewHandle serena_mac_webview_create(
    void *ns_window,
    const SerenaMacWebViewConfig *config
);

/*
 * Updates geometry, scroll-clip container frame, inner WKWebView offset,
 * corner radius, opacity, and visibility inside a disabled-action CATransaction.
 */
uint8_t serena_mac_webview_update_placement(
    SerenaMacWebViewHandle handle,
    const SerenaMacWebViewPlacement *placement
);

uint8_t serena_mac_webview_load_url(SerenaMacWebViewHandle handle, const char *utf8_url);

uint8_t serena_mac_webview_load_html(
    SerenaMacWebViewHandle handle,
    const char *utf8_html,
    const char *utf8_base_url
);

uint8_t serena_mac_webview_go_back(SerenaMacWebViewHandle handle);
uint8_t serena_mac_webview_go_forward(SerenaMacWebViewHandle handle);
uint8_t serena_mac_webview_reload(SerenaMacWebViewHandle handle);

uint8_t serena_mac_webview_evaluate_js(SerenaMacWebViewHandle handle, const char *utf8_script);

/*
 * Pops the oldest queued script message (name + body UTF-8) from the bounded
 * ring buffer. Writes required byte lengths (excluding NUL) to *name_len and
 * *body_len when non-NULL. Returns 1 if popped, 0 if empty or buffer too small.
 */
uint8_t serena_mac_webview_poll_message(
    SerenaMacWebViewHandle handle,
    char *name_out,
    size_t name_cap,
    size_t *name_len,
    char *body_out,
    size_t body_cap,
    size_t *body_len
);

/*
 * Captures a tightly packed RGBA8 snapshot (max 4096x4096 / 64 MiB), pumping
 * the main NSRunLoop up to timeout_ms while waiting for WebKit's snapshot.
 */
uint8_t serena_mac_webview_capture_snapshot_rgba(
    SerenaMacWebViewHandle handle,
    uint32_t max_w,
    uint32_t max_h,
    uint32_t timeout_ms,
    SerenaMacWebViewSnapshot *out_snapshot
);

void serena_mac_webview_free_snapshot(SerenaMacWebViewSnapshot *snapshot);

uint8_t serena_mac_webview_get_state(
    SerenaMacWebViewHandle handle,
    SerenaMacWebViewState *out_state
);

void serena_mac_webview_free_state(SerenaMacWebViewState *state);
void serena_mac_webview_free_string(char *utf8_str);

/*
 * Removes script handlers, clears navigation delegate, detaches from superview,
 * quiesces active wake callbacks before returning, and releases all resources.
 */
void serena_mac_webview_destroy(SerenaMacWebViewHandle handle);

#ifdef __cplusplus
}
#endif

#endif /* SERENA_CSERENA_MAC_WEBVIEW_H_ */
