#ifndef SERENA_CSERENA_MAC_DESKTOP_H_
#define SERENA_CSERENA_MAC_DESKTOP_H_

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*SerenaMacDesktopWakeFn)(void *context);

typedef struct SerenaMacRect {
  float x;
  float y;
  float width;
  float height;
} SerenaMacRect;

enum {
  SERENA_MAC_LEVEL_NORMAL = 0u,
  SERENA_MAC_LEVEL_FLOATING = 1u,
  SERENA_MAC_LEVEL_STATUS = 2u,
  SERENA_MAC_LEVEL_OVERLAY = 3u
};

enum {
  SERENA_MAC_MATERIAL_NONE = 0u,
  SERENA_MAC_MATERIAL_SIDEBAR = 1u,
  SERENA_MAC_MATERIAL_HUD_WINDOW = 2u,
  SERENA_MAC_MATERIAL_POPOVER = 3u,
  SERENA_MAC_MATERIAL_MENU = 4u,
  SERENA_MAC_MATERIAL_GLASS = 5u
};

/* MARK: - Panel, Overlay, Regional Click-Through, Behind-Window Material, & RunLoop */

void *serena_mac_panel_create_native(
    float x,
    float y,
    float width,
    float height,
    uint8_t level,
    uint8_t non_activating,
    uint8_t can_become_key
);
void *serena_mac_panel_get_metal_layer(void *ns_window);
void serena_mac_panel_destroy_native(void *ns_window);

uint8_t serena_mac_panel_configure_overlay(
    void *ns_window,
    uint8_t level,
    uint8_t non_activating,
    uint8_t pass_through,
    uint8_t can_become_key,
    float corner_radius
);

uint8_t serena_mac_panel_set_frame(
    void *ns_window,
    float x,
    float y,
    float width,
    float height
);

uint8_t serena_mac_panel_get_frame(void *ns_window, SerenaMacRect *out_rect);

uint8_t serena_mac_panel_set_visible(
    void *ns_window,
    uint8_t visible,
    uint8_t non_activating
);

void *serena_mac_panel_set_input_regions(
    void *ns_window,
    void *existing_monitor,
    const SerenaMacRect *rects,
    size_t count,
    uint8_t pass_through_default
);

void serena_mac_panel_destroy_input_regions(void *monitor_handle);

uint8_t serena_mac_panel_set_behind_window_material(
    void *ns_window,
    uint8_t material,
    float corner_radius
);

uint8_t serena_mac_app_set_accessory_policy(uint8_t accessory);

/*
 * Pumps the macOS main RunLoop/NSApplication event queue in windowless daemon
 * mode without CPU spin, returning 1 on event/wake or 0 on timeout/error.
 */
uint8_t serena_mac_app_wait_events(int32_t timeout_ms);
void serena_mac_app_wake_runloop(void);

uint8_t serena_mac_panel_verify_safety(void);
uint8_t serena_mac_panel_verify_layout_state(
    void *ns_window,
    uint8_t expect_backdrop_below_metal,
    uint8_t expect_becomes_key_only_if_needed
);

/* MARK: - Global Shortcuts & Modifier Hold / Double-Tap */

enum {
  SERENA_MAC_SHORTCUT_EVENT_CHORD_PRESSED = 0u,
  SERENA_MAC_SHORTCUT_EVENT_CHORD_RELEASED = 1u,
  SERENA_MAC_SHORTCUT_EVENT_MODIFIER_CHANGED = 2u,
  SERENA_MAC_SHORTCUT_EVENT_OTHER_KEY_DOWN = 3u
};

typedef struct SerenaMacShortcutEvent {
  uint32_t shortcut_id;
  uint8_t kind;
  uint8_t modifier_side; /* 0..8 matching ModifierKeySide, or 255 if none */
  uint8_t is_pressed;
  uint8_t reserved;
  double timestamp;
} SerenaMacShortcutEvent;

void *serena_mac_shortcuts_create(
    SerenaMacDesktopWakeFn wake_fn,
    void *wake_context
);

uint8_t serena_mac_shortcuts_register_hotkey(
    void *center_handle,
    uint32_t shortcut_id,
    uint32_t carbon_keycode,
    uint32_t carbon_modifiers
);

uint8_t serena_mac_shortcuts_unregister_hotkey(
    void *center_handle,
    uint32_t shortcut_id
);

uint8_t serena_mac_shortcuts_check_symbolic_conflict(
    uint32_t carbon_keycode,
    uint32_t carbon_modifiers
);

uint8_t serena_mac_shortcuts_eval_modifier_side_down(
    uint8_t side,
    uint64_t raw_modifier_flags
);

size_t serena_mac_shortcuts_drain(
    void *center_handle,
    SerenaMacShortcutEvent *out_events,
    size_t max_events
);

void serena_mac_shortcuts_destroy(void *center_handle);

/* MARK: - System Tray (NSStatusItem + NSMenu) */

typedef struct SerenaMacTrayMenuItem {
  const char *id;
  const char *title;
  uint8_t is_separator;
  uint8_t is_enabled;
  uint8_t is_checked;
} SerenaMacTrayMenuItem;

enum {
  SERENA_MAC_TRAY_EVENT_CLICKED = 0u,
  SERENA_MAC_TRAY_EVENT_MENU_ITEM = 1u
};

typedef struct SerenaMacTrayEvent {
  uint8_t kind;
  char item_id[128];
} SerenaMacTrayEvent;

void *serena_mac_tray_create(
    const char *title,
    const char *symbol_name,
    const char *tooltip,
    const uint8_t *icon_rgba,
    uint32_t icon_width,
    uint32_t icon_height,
    SerenaMacDesktopWakeFn wake_fn,
    void *wake_context
);

uint8_t serena_mac_tray_update(
    void *tray_handle,
    const char *title,
    const char *symbol_name,
    const char *tooltip,
    const uint8_t *icon_rgba,
    uint32_t icon_width,
    uint32_t icon_height
);

uint8_t serena_mac_tray_set_menu(
    void *tray_handle,
    const SerenaMacTrayMenuItem *items,
    size_t count
);

size_t serena_mac_tray_drain(
    void *tray_handle,
    SerenaMacTrayEvent *out_events,
    size_t max_events
);

void serena_mac_tray_destroy(void *tray_handle);

/* MARK: - 120 Hz CVDisplayLink Pacing & Thermal/Low-Power Probe */

typedef struct SerenaMacDisplayLinkSnapshot {
  double target_scanout_seconds;
  double fired_at_seconds;
  double nominal_refresh_hz;
  uint64_t tick_count;
} SerenaMacDisplayLinkSnapshot;

typedef struct SerenaMacDisplayEnvInfo {
  double max_refresh_hz;
  uint8_t is_low_power_mode;
  uint8_t thermal_state; /* 0=nominal, 1=fair, 2=serious, 3=critical */
} SerenaMacDisplayEnvInfo;

void *serena_mac_displaylink_create(
    SerenaMacDesktopWakeFn wake_fn,
    void *wake_context
);

uint8_t serena_mac_displaylink_start(void *link_handle);
uint8_t serena_mac_displaylink_stop(void *link_handle);

uint8_t serena_mac_displaylink_read_snapshot(
    void *link_handle,
    SerenaMacDisplayLinkSnapshot *out_snapshot
);

uint8_t serena_mac_displaylink_simulate_tick(
    void *link_handle,
    double target_scanout_seconds,
    double fired_at_seconds,
    double nominal_refresh_hz
);

uint8_t serena_mac_displaylink_query_env(SerenaMacDisplayEnvInfo *out_info);

void serena_mac_displaylink_destroy(void *link_handle);

#ifdef __cplusplus
}
#endif

#endif /* SERENA_CSERENA_MAC_DESKTOP_H_ */
