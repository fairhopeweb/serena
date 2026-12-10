#include "include/cserena_mac_desktop.h"
#include <string.h>

void *serena_mac_panel_create_native(
    float x, float y, float width, float height,
    uint8_t level, uint8_t non_activating, uint8_t can_become_key
) {
  (void)x; (void)y; (void)width; (void)height;
  (void)level; (void)non_activating; (void)can_become_key;
  return NULL;
}

void *serena_mac_panel_get_metal_layer(void *ns_window) {
  (void)ns_window;
  return NULL;
}

void serena_mac_panel_destroy_native(void *ns_window) {
  (void)ns_window;
}

uint8_t serena_mac_panel_configure_overlay(
    void *ns_window, uint8_t level, uint8_t non_activating,
    uint8_t pass_through, uint8_t can_become_key, float corner_radius
) {
  (void)ns_window; (void)level; (void)non_activating;
  (void)pass_through; (void)can_become_key; (void)corner_radius;
  return 0u;
}

uint8_t serena_mac_panel_set_frame(
    void *ns_window, float x, float y, float width, float height
) {
  (void)ns_window; (void)x; (void)y; (void)width; (void)height;
  return 0u;
}

uint8_t serena_mac_panel_get_frame(void *ns_window, SerenaMacRect *out_rect) {
  (void)ns_window;
  if (out_rect) memset(out_rect, 0, sizeof(*out_rect));
  return 0u;
}

uint8_t serena_mac_panel_set_visible(
    void *ns_window, uint8_t visible, uint8_t non_activating
) {
  (void)ns_window; (void)visible; (void)non_activating;
  return 0u;
}

void *serena_mac_panel_set_input_regions(
    void *ns_window, void *existing_monitor,
    const SerenaMacRect *rects, size_t count, uint8_t pass_through_default
) {
  (void)ns_window; (void)existing_monitor; (void)rects;
  (void)count; (void)pass_through_default;
  return NULL;
}

void serena_mac_panel_destroy_input_regions(void *monitor_handle) {
  (void)monitor_handle;
}

uint8_t serena_mac_panel_set_behind_window_material(
    void *ns_window, uint8_t material, float corner_radius
) {
  (void)ns_window; (void)material; (void)corner_radius;
  return 0u;
}

uint8_t serena_mac_app_set_accessory_policy(uint8_t accessory) {
  (void)accessory;
  return 0u;
}

uint8_t serena_mac_app_wait_events(int32_t timeout_ms) {
  (void)timeout_ms;
  return 0u;
}

void serena_mac_app_wake_runloop(void) {}

uint8_t serena_mac_panel_verify_safety(void) {
  return 1u;
}

uint8_t serena_mac_panel_verify_layout_state(
    void *ns_window,
    uint8_t expect_backdrop_below_metal,
    uint8_t expect_becomes_key_only_if_needed
) {
  (void)ns_window;
  (void)expect_backdrop_below_metal;
  (void)expect_becomes_key_only_if_needed;
  return 0u;
}

void *serena_mac_shortcuts_create(SerenaMacDesktopWakeFn wake_fn, void *wake_context) {
  (void)wake_fn; (void)wake_context;
  return NULL;
}

uint8_t serena_mac_shortcuts_register_hotkey(
    void *center_handle, uint32_t shortcut_id,
    uint32_t carbon_keycode, uint32_t carbon_modifiers
) {
  (void)center_handle; (void)shortcut_id;
  (void)carbon_keycode; (void)carbon_modifiers;
  return 0u;
}

uint8_t serena_mac_shortcuts_unregister_hotkey(void *center_handle, uint32_t shortcut_id) {
  (void)center_handle; (void)shortcut_id;
  return 0u;
}

uint8_t serena_mac_shortcuts_check_symbolic_conflict(
    uint32_t carbon_keycode, uint32_t carbon_modifiers
) {
  (void)carbon_keycode; (void)carbon_modifiers;
  return 0u;
}

uint8_t serena_mac_shortcuts_eval_modifier_side_down(
    uint8_t side, uint64_t raw_modifier_flags
) {
  (void)side; (void)raw_modifier_flags;
  return 0u;
}

size_t serena_mac_shortcuts_drain(
    void *center_handle, SerenaMacShortcutEvent *out_events, size_t max_events
) {
  (void)center_handle; (void)out_events; (void)max_events;
  return 0u;
}

void serena_mac_shortcuts_destroy(void *center_handle) {
  (void)center_handle;
}

void *serena_mac_tray_create(
    const char *title, const char *symbol_name, const char *tooltip,
    const uint8_t *icon_rgba, uint32_t icon_width, uint32_t icon_height,
    SerenaMacDesktopWakeFn wake_fn, void *wake_context
) {
  (void)title; (void)symbol_name; (void)tooltip;
  (void)icon_rgba; (void)icon_width; (void)icon_height;
  (void)wake_fn; (void)wake_context;
  return NULL;
}

uint8_t serena_mac_tray_update(
    void *tray_handle, const char *title, const char *symbol_name, const char *tooltip,
    const uint8_t *icon_rgba, uint32_t icon_width, uint32_t icon_height
) {
  (void)tray_handle; (void)title; (void)symbol_name; (void)tooltip;
  (void)icon_rgba; (void)icon_width; (void)icon_height;
  return 0u;
}

uint8_t serena_mac_tray_set_menu(
    void *tray_handle, const SerenaMacTrayMenuItem *items, size_t count
) {
  (void)tray_handle; (void)items; (void)count;
  return 0u;
}

size_t serena_mac_tray_drain(
    void *tray_handle, SerenaMacTrayEvent *out_events, size_t max_events
) {
  (void)tray_handle; (void)out_events; (void)max_events;
  return 0u;
}

void serena_mac_tray_destroy(void *tray_handle) {
  (void)tray_handle;
}

void *serena_mac_displaylink_create(SerenaMacDesktopWakeFn wake_fn, void *wake_context) {
  (void)wake_fn; (void)wake_context;
  return NULL;
}

uint8_t serena_mac_displaylink_start(void *link_handle) {
  (void)link_handle;
  return 0u;
}

uint8_t serena_mac_displaylink_stop(void *link_handle) {
  (void)link_handle;
  return 0u;
}

uint8_t serena_mac_displaylink_read_snapshot(
    void *link_handle, SerenaMacDisplayLinkSnapshot *out_snapshot
) {
  (void)link_handle;
  if (out_snapshot) memset(out_snapshot, 0, sizeof(*out_snapshot));
  return 0u;
}

uint8_t serena_mac_displaylink_simulate_tick(
    void *link_handle,
    double target_scanout_seconds,
    double fired_at_seconds,
    double nominal_refresh_hz
) {
  (void)link_handle;
  (void)target_scanout_seconds;
  (void)fired_at_seconds;
  (void)nominal_refresh_hz;
  return 0u;
}

uint8_t serena_mac_displaylink_query_env(SerenaMacDisplayEnvInfo *out_info) {
  if (!out_info) return 0u;
  memset(out_info, 0, sizeof(*out_info));
  out_info->max_refresh_hz = 60.0;
  return 0u;
}

void serena_mac_displaylink_destroy(void *link_handle) {
  (void)link_handle;
}

/* MARK: - File Dialogs Stubs */

uint8_t serena_mac_file_dialog_open(
    const SerenaMacFileDialogOptions *options,
    SerenaMacFileDialogResult *out_result
) {
  (void)options;
  if (out_result) {
    memset(out_result, 0, sizeof(*out_result));
    out_result->error_code = SERENA_MAC_DIALOG_INVALID_ARGS;
  }
  return 0u;
}

uint8_t serena_mac_file_dialog_save(
    const SerenaMacFileDialogOptions *options,
    SerenaMacFileDialogResult *out_result
) {
  (void)options;
  if (out_result) {
    memset(out_result, 0, sizeof(*out_result));
    out_result->error_code = SERENA_MAC_DIALOG_INVALID_ARGS;
  }
  return 0u;
}

void serena_mac_file_dialog_free_result(SerenaMacFileDialogResult *result) {
  if (!result) return;
  memset(result, 0, sizeof(*result));
}

/* MARK: - Native Menu Bar & Context Menu Stubs */

void *serena_mac_menu_create(SerenaMacDesktopWakeFn wake_fn, void *wake_context) {
  (void)wake_fn; (void)wake_context;
  return NULL;
}

uint8_t serena_mac_menu_set_main_menu(
    void *menu_handle,
    const SerenaMacMenuNode *nodes,
    size_t count
) {
  (void)menu_handle; (void)nodes; (void)count;
  return 0u;
}

uint8_t serena_mac_menu_popup_context(
    void *menu_handle,
    void *ns_window,
    float x,
    float y,
    const SerenaMacMenuNode *nodes,
    size_t count
) {
  (void)menu_handle; (void)ns_window; (void)x; (void)y; (void)nodes; (void)count;
  return 0u;
}

uint8_t serena_mac_menu_perform_item(void *menu_handle, const char *item_id) {
  (void)menu_handle; (void)item_id;
  return 0u;
}

uint8_t serena_mac_menu_simulate_item(void *menu_handle, const char *item_id) {
  (void)menu_handle; (void)item_id;
  return 0u;
}

size_t serena_mac_menu_drain(
    void *menu_handle,
    SerenaMacMenuEvent *out_events,
    size_t max_events
) {
  (void)menu_handle; (void)out_events; (void)max_events;
  return 0u;
}

void serena_mac_menu_destroy(void *menu_handle) {
  (void)menu_handle;
}

/* MARK: - Drag-Out Stubs */

uint8_t serena_mac_drag_out_files(
    void *ns_window,
    float x,
    float y,
    const char *const *paths,
    size_t count
) {
  (void)ns_window; (void)x; (void)y; (void)paths; (void)count;
  return 0u;
}

uint8_t serena_mac_drag_out_text(
    void *ns_window,
    float x,
    float y,
    const char *utf8_text
) {
  (void)ns_window; (void)x; (void)y; (void)utf8_text;
  return 0u;
}

/* MARK: - OS Notifications Stubs */

void *serena_mac_notify_create(SerenaMacDesktopWakeFn wake_fn, void *wake_context) {
  (void)wake_fn; (void)wake_context;
  return NULL;
}

uint8_t serena_mac_notify_is_bundled(void) {
  return 0u;
}

uint8_t serena_mac_notify_post(
    void *notify_handle,
    const SerenaMacNotificationSpec *spec
) {
  (void)notify_handle; (void)spec;
  return SERENA_MAC_NOTIFY_UNBUNDLED;
}

uint8_t serena_mac_notify_simulate_response(
    void *notify_handle,
    const char *notification_id,
    const char *action_id,
    const char *user_text
) {
  (void)notify_handle; (void)notification_id; (void)action_id; (void)user_text;
  return 0u;
}

size_t serena_mac_notify_register_category_for_test(
    void *notify_handle,
    const SerenaMacNotificationSpec *spec
) {
  (void)notify_handle; (void)spec;
  return 0u;
}

size_t serena_mac_notify_drain(
    void *notify_handle,
    SerenaMacNotificationResponse *out_responses,
    size_t max_responses
) {
  (void)notify_handle; (void)out_responses; (void)max_responses;
  return 0u;
}

void serena_mac_notify_destroy(void *notify_handle) {
  (void)notify_handle;
}

/* MARK: - Window Autosave, Fullscreen, & Workspace Launch Stubs */

uint8_t serena_mac_window_set_frame_autosave_name(void *ns_window, const char *name) {
  (void)ns_window; (void)name;
  return 0u;
}

uint8_t serena_mac_window_toggle_fullscreen(void *ns_window) {
  (void)ns_window;
  return 0u;
}

uint8_t serena_mac_window_is_fullscreen(void *ns_window) {
  (void)ns_window;
  return 0u;
}

uint8_t serena_mac_workspace_validate_external_url(const char *url) {
  (void)url;
  return 0u;
}

uint8_t serena_mac_workspace_open_url(const char *url) {
  (void)url;
  return 0u;
}

uint8_t serena_mac_workspace_open_path(const char *path) {
  (void)path;
  return 0u;
}

uint8_t serena_mac_workspace_reveal_path(const char *path) {
  (void)path;
  return 0u;
}

/* MARK: - Keychain Stubs */

uint8_t serena_mac_keychain_set(
    const char *service,
    const char *account,
    const uint8_t *secret_bytes,
    size_t secret_len
) {
  (void)service; (void)account; (void)secret_bytes; (void)secret_len;
  return SERENA_MAC_KEYCHAIN_ERROR;
}

uint8_t serena_mac_keychain_get(
    const char *service,
    const char *account,
    uint8_t **out_bytes,
    size_t *out_len
) {
  (void)service; (void)account;
  if (out_bytes) *out_bytes = NULL;
  if (out_len) *out_len = 0u;
  return SERENA_MAC_KEYCHAIN_ERROR;
}

uint8_t serena_mac_keychain_delete(const char *service, const char *account) {
  (void)service; (void)account;
  return SERENA_MAC_KEYCHAIN_ERROR;
}

void serena_mac_keychain_free_bytes(uint8_t *bytes, size_t len) {
  if (!bytes) return;
  volatile uint8_t *p = (volatile uint8_t *)bytes;
  for (size_t i = 0u; i < len; ++i) {
    p[i] = 0u;
  }
}

/* MARK: - HDR / EDR & Spellcheck Stubs */

uint8_t serena_mac_metal_configure_color_space(
    void *ca_metal_layer,
    uint8_t color_space,
    uint8_t enable_edr,
    uint8_t edr_metadata
) {
  (void)ca_metal_layer; (void)color_space; (void)enable_edr; (void)edr_metadata;
  return 0u;
}

uint8_t serena_mac_metal_layer_color_space(void *ca_metal_layer) {
  (void)ca_metal_layer;
  return 0xFFu;
}

uint8_t serena_mac_screen_edr_headroom(float *out_current, float *out_potential) {
  if (out_current) *out_current = 1.0f;
  if (out_potential) *out_potential = 1.0f;
  return 0u;
}

size_t serena_mac_spell_check_utf8(
    const char *utf8_text,
    size_t utf8_len,
    const char *language,
    SerenaMacSpellRange *out_ranges,
    size_t max_ranges
) {
  (void)utf8_text; (void)utf8_len; (void)language;
  (void)out_ranges; (void)max_ranges;
  return 0u;
}

size_t serena_mac_spell_guesses_utf8(
    const char *utf8_word,
    size_t utf8_len,
    const char *language,
    char *out_buf,
    size_t out_buf_cap
) {
  (void)utf8_word; (void)utf8_len; (void)language;
  (void)out_buf; (void)out_buf_cap;
  return 0u;
}

/* MARK: - Hardware Media Stubs */

uint8_t serena_mac_media_is_available(void) { return 0u; }

uint8_t serena_mac_media_probe_file(const char *path, SerenaMacMediaInfo *out_info) {
  (void)path;
  if (out_info) memset(out_info, 0, sizeof(*out_info));
  return 0u;
}

uint8_t serena_mac_media_extract_video_frame_rgba(
    const char *path, double time_seconds, uint32_t max_width, uint32_t max_height,
    SerenaMacVideoFrame *out_frame) {
  (void)path; (void)time_seconds; (void)max_width; (void)max_height;
  if (out_frame) memset(out_frame, 0, sizeof(*out_frame));
  return 0u;
}

void serena_mac_media_free_video_frame(SerenaMacVideoFrame *frame) {
  if (frame) memset(frame, 0, sizeof(*frame));
}

uint8_t serena_mac_media_decode_audio_pcm(
    const char *path, uint32_t target_sample_rate, uint32_t target_channels,
    SerenaMacAudioBuffer *out_buf) {
  (void)path; (void)target_sample_rate; (void)target_channels;
  if (out_buf) memset(out_buf, 0, sizeof(*out_buf));
  return 0u;
}

void serena_mac_media_free_audio_buffer(SerenaMacAudioBuffer *buf) {
  if (buf) memset(buf, 0, sizeof(*buf));
}
