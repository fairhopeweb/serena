#ifndef SERENA_CSERENA_MAC_SCROLL_H_
#define SERENA_CSERENA_MAC_SCROLL_H_

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SerenaMacScrollSample {
  float x;
  float y;
  float deltaX;
  float deltaY;
  /* 0=none, 1=mayBegin, 2=began, 3=changed, 4=ended, 5=cancelled, 6=stationary */
  uint8_t phase;
  uint8_t momentumPhase;  /* 0=none, 1=began, 2=changed, 3=ended, 4=cancelled */
  uint8_t hasPrecise;     /* 1=trackpad/MagicMouse precise points, 0=notched wheel lines */
  uint8_t modifiers;      /* bit0=shift, bit1=ctrl, bit2=alt/opt, bit3=cmd/meta */
  double timestamp;       /* NSEvent.timestamp in monotonic seconds */
} SerenaMacScrollSample;

typedef void (*SerenaMacScrollWakeFn)(void *context);

void *serena_mac_scroll_install(
    void *ns_window,
    SerenaMacScrollWakeFn wake_fn,
    void *wake_context
);
size_t serena_mac_scroll_drain(
    void *monitor_handle,
    SerenaMacScrollSample *out_samples,
    size_t max_samples
);
void serena_mac_scroll_uninstall(void *monitor_handle);

/*
 * Configures macOS NSWindow titlebar chrome while preserving traffic lights,
 * rounded corners, and native drop shadow.
 * style: 0 = standard, 1 = unified, 2 = hiddenTitleBar.
 */
void serena_mac_window_apply_titlebar_style(void *ns_window, uint8_t style);

/*
 * Queries real macOS titlebar and traffic-light safe-area insets in logical
 * window points. Writes finite non-negative floats to any non-NULL output
 * pointers and returns 1 on success, or 0 if ns_window is NULL/unavailable.
 */
uint8_t serena_mac_window_get_safe_area_insets(
    void *ns_window,
    float *out_top,
    float *out_leading,
    float *out_bottom,
    float *out_trailing
);

/*
 * Returns 1 if the macOS NSWindow is currently inside an interactive live
 * resize tracking loop ([win inLiveResize]), or 0 otherwise.
 */
uint8_t serena_mac_window_is_in_live_resize(void *ns_window);

/*
 * Test helper exercising defensive non-NSWindow rejection on the main thread.
 * Returns 1 if all chrome helpers safely reject a plain NSObject, else 0.
 */
uint8_t serena_mac_window_verify_non_window_safety(void);

#ifdef __cplusplus
}
#endif

#endif /* SERENA_CSERENA_MAC_SCROLL_H_ */
