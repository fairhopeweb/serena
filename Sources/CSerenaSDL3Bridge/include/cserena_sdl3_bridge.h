#ifndef SERENA_CSERENA_SDL3_BRIDGE_H_
#define SERENA_CSERENA_SDL3_BRIDGE_H_

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Thin static proc-table bridge over CSDL3Bin (lean video-only SDL3 3.4.22).
 * Exposes a single symbol lookup entry point with zero CSDL3 header overlap.
 */
const void *serena_sdl3_bundled_symbol(const char *name);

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

#ifdef __cplusplus
}
#endif

#endif /* SERENA_CSERENA_SDL3_BRIDGE_H_ */
