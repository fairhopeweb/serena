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

/* MARK: - Native File Open / Save Dialogs (NSOpenPanel / NSSavePanel) */

enum {
  SERENA_MAC_DIALOG_OK = 0u,
  SERENA_MAC_DIALOG_NOT_MAIN_THREAD = 1u,
  SERENA_MAC_DIALOG_INVALID_ARGS = 2u,
  SERENA_MAC_DIALOG_OOM = 3u
};

typedef struct SerenaMacFileDialogOptions {
  const char *title;
  const char *message;
  const char *prompt;
  const char *default_directory;
  const char *default_filename;
  const char *const *allowed_extensions;
  size_t allowed_extension_count;
  uint8_t can_choose_files;
  uint8_t can_choose_directories;
  uint8_t allows_multiple_selection;
} SerenaMacFileDialogOptions;

typedef struct SerenaMacFileDialogResult {
  uint8_t accepted;
  uint8_t error_code;
  char *paths_nul_sep;
  size_t paths_byte_len;
  size_t path_count;
} SerenaMacFileDialogResult;

uint8_t serena_mac_file_dialog_open(
    const SerenaMacFileDialogOptions *options,
    SerenaMacFileDialogResult *out_result
);

uint8_t serena_mac_file_dialog_save(
    const SerenaMacFileDialogOptions *options,
    SerenaMacFileDialogResult *out_result
);

void serena_mac_file_dialog_free_result(SerenaMacFileDialogResult *result);

/* MARK: - Native Application Menu Bar & OS Context Menus (NSMenu) */

enum {
  SERENA_MAC_MENU_MOD_SHIFT = 1u << 0,
  SERENA_MAC_MENU_MOD_CONTROL = 1u << 1,
  SERENA_MAC_MENU_MOD_OPTION = 1u << 2,
  SERENA_MAC_MENU_MOD_COMMAND = 1u << 3
};

typedef struct SerenaMacMenuNode {
  const char *id;
  const char *title;
  const char *key_equivalent;
  uint32_t modifier_mask;
  uint8_t is_separator;
  uint8_t is_enabled;
  uint8_t is_checked;
  int32_t parent_index; /* -1 for top-level entries */
} SerenaMacMenuNode;

typedef struct SerenaMacMenuEvent {
  char item_id[128];
} SerenaMacMenuEvent;

void *serena_mac_menu_create(SerenaMacDesktopWakeFn wake_fn, void *wake_context);

uint8_t serena_mac_menu_set_main_menu(
    void *menu_handle,
    const SerenaMacMenuNode *nodes,
    size_t count
);

uint8_t serena_mac_menu_popup_context(
    void *menu_handle,
    void *ns_window,
    float x,
    float y,
    const SerenaMacMenuNode *nodes,
    size_t count
);

uint8_t serena_mac_menu_perform_item(void *menu_handle, const char *item_id);
uint8_t serena_mac_menu_simulate_item(void *menu_handle, const char *item_id);

size_t serena_mac_menu_drain(
    void *menu_handle,
    SerenaMacMenuEvent *out_events,
    size_t max_events
);

void serena_mac_menu_destroy(void *menu_handle);

/* MARK: - OS File & Text Drag-Out (NSDraggingSession) */

uint8_t serena_mac_drag_out_files(
    void *ns_window,
    float x,
    float y,
    const char *const *paths,
    size_t count
);

uint8_t serena_mac_drag_out_text(
    void *ns_window,
    float x,
    float y,
    const char *utf8_text
);

/* MARK: - OS Notifications with Actions & Inline Reply (UNUserNotificationCenter) */

enum {
  SERENA_MAC_NOTIFY_OK = 0u,
  SERENA_MAC_NOTIFY_UNBUNDLED = 1u,
  SERENA_MAC_NOTIFY_INVALID_ARGS = 2u,
  SERENA_MAC_NOTIFY_FAILED = 3u
};

typedef struct SerenaMacNotificationAction {
  const char *id;
  const char *title;
  uint8_t is_text_input;
  const char *text_input_button_title;
  const char *text_input_placeholder;
} SerenaMacNotificationAction;

typedef struct SerenaMacNotificationSpec {
  const char *id;
  const char *title;
  const char *subtitle;
  const char *body;
  const char *category_id;
  const SerenaMacNotificationAction *actions;
  size_t action_count;
} SerenaMacNotificationSpec;

typedef struct SerenaMacNotificationResponse {
  char notification_id[128];
  char action_id[128];
  char user_text[512];
  uint8_t has_user_text;
} SerenaMacNotificationResponse;

void *serena_mac_notify_create(SerenaMacDesktopWakeFn wake_fn, void *wake_context);
uint8_t serena_mac_notify_is_bundled(void);

uint8_t serena_mac_notify_post(
    void *notify_handle,
    const SerenaMacNotificationSpec *spec
);

uint8_t serena_mac_notify_simulate_response(
    void *notify_handle,
    const char *notification_id,
    const char *action_id,
    const char *user_text
);

size_t serena_mac_notify_register_category_for_test(
    void *notify_handle,
    const SerenaMacNotificationSpec *spec
);

size_t serena_mac_notify_drain(
    void *notify_handle,
    SerenaMacNotificationResponse *out_responses,
    size_t max_responses
);

void serena_mac_notify_destroy(void *notify_handle);

/* MARK: - Window Frame Autosave, Native Fullscreen, & Workspace Launch */

uint8_t serena_mac_window_set_frame_autosave_name(void *ns_window, const char *name);
uint8_t serena_mac_window_toggle_fullscreen(void *ns_window);
uint8_t serena_mac_window_is_fullscreen(void *ns_window);
uint8_t serena_mac_workspace_validate_external_url(const char *url);
uint8_t serena_mac_workspace_open_url(const char *url);
uint8_t serena_mac_workspace_open_path(const char *path);
uint8_t serena_mac_workspace_reveal_path(const char *path);

/* MARK: - OS Keychain (Security.framework Generic Password CRUD) */

enum {
  SERENA_MAC_KEYCHAIN_OK = 0u,
  SERENA_MAC_KEYCHAIN_NOT_FOUND = 1u,
  SERENA_MAC_KEYCHAIN_INVALID_ARGS = 2u,
  SERENA_MAC_KEYCHAIN_AUTH_FAILED = 3u,
  SERENA_MAC_KEYCHAIN_ERROR = 4u
};

uint8_t serena_mac_keychain_set(
    const char *service,
    const char *account,
    const uint8_t *secret_bytes,
    size_t secret_len
);

uint8_t serena_mac_keychain_get(
    const char *service,
    const char *account,
    uint8_t **out_bytes,
    size_t *out_len
);

uint8_t serena_mac_keychain_delete(const char *service, const char *account);
void serena_mac_keychain_free_bytes(uint8_t *bytes, size_t len);

/* MARK: - HDR / EDR CAMetalLayer Color Space & Screen Headroom */

enum {
  SERENA_MAC_COLOR_SPACE_SRGB = 0u,
  SERENA_MAC_COLOR_SPACE_DISPLAY_P3 = 1u,
  SERENA_MAC_COLOR_SPACE_EXTENDED_LINEAR_SRGB = 2u
};

enum {
  SERENA_MAC_EDR_METADATA_NONE = 0u,
  SERENA_MAC_EDR_METADATA_HDR10 = 1u,
  SERENA_MAC_EDR_METADATA_HLG = 2u
};

uint8_t serena_mac_metal_configure_color_space(
    void *ca_metal_layer,
    uint8_t color_space,
    uint8_t enable_edr,
    uint8_t edr_metadata
);
uint8_t serena_mac_metal_layer_color_space(void *ca_metal_layer);
uint8_t serena_mac_screen_edr_headroom(float *out_current, float *out_potential);

/* MARK: - Native Spellcheck (NSSpellChecker) */

typedef struct SerenaMacSpellRange {
  size_t byte_offset;
  size_t byte_length;
} SerenaMacSpellRange;

size_t serena_mac_spell_check_utf8(
    const char *utf8_text,
    size_t utf8_len,
    const char *language,
    SerenaMacSpellRange *out_ranges,
    size_t max_ranges
);

size_t serena_mac_spell_guesses_utf8(
    const char *utf8_word,
    size_t utf8_len,
    const char *language,
    char *out_buf,
    size_t out_buf_cap
);

/* MARK: - Hardware Media Probe, Video Frame Extraction, & Audio PCM Decode (AVFoundation) */

typedef struct SerenaMacMediaInfo {
  double duration_seconds;
  uint32_t video_width, video_height;
  float video_fps;
  uint8_t has_video, has_audio;
} SerenaMacMediaInfo;

typedef struct SerenaMacVideoFrame {
  uint32_t width, height;
  double timestamp_seconds;
  uint8_t *rgba_bytes;
  size_t byte_len;
} SerenaMacVideoFrame;

typedef struct SerenaMacAudioBuffer {
  uint32_t sample_rate, channels;
  float *samples;
  size_t sample_count;
} SerenaMacAudioBuffer;

uint8_t serena_mac_media_is_available(void);
uint8_t serena_mac_media_probe_file(const char *path, SerenaMacMediaInfo *out_info);
uint8_t serena_mac_media_extract_video_frame_rgba(
    const char *path, double time_seconds, uint32_t max_w, uint32_t max_h,
    SerenaMacVideoFrame *out_frame);
void serena_mac_media_free_video_frame(SerenaMacVideoFrame *frame);
uint8_t serena_mac_media_decode_audio_pcm(
    const char *path, uint32_t target_rate, uint32_t target_ch, SerenaMacAudioBuffer *out_buf);
void serena_mac_media_free_audio_buffer(SerenaMacAudioBuffer *buf);

#ifdef __cplusplus
}
#endif
#include "cserena_mac_open_url.h"
#include "cserena_mac_webview.h"
#endif /* SERENA_CSERENA_MAC_DESKTOP_H_ */
