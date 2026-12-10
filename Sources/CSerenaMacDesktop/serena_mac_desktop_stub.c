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
