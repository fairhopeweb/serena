#ifndef SERENA_CSERENA_MAC_OPEN_URL_H_
#define SERENA_CSERENA_MAC_OPEN_URL_H_

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*SerenaMacWakeFn)(void *context);

enum {
  SERENA_MAC_OPEN_URL_QUEUE_CAP = 64u,
  SERENA_MAC_OPEN_URL_MAX_BYTES = 4096u
};

/*
 * Installs a thread-safe NSAppleEventManager kInternetEventClass/kAEGetURL
 * handler buffering cold-launch and runtime incoming URLs in a mutex-guarded
 * bounded ring queue and invoking wake_fn(wake_ctx) with active-callback
 * quiescence. Reinstalling updates the wake callback while preserving queued
 * URLs. Returns 1 on success, 0 on failure.
 */
uint8_t serena_mac_open_url_install(SerenaMacWakeFn wake_fn, void *wake_ctx);

/*
 * Removes the Apple Event handler, quiesces any in-flight wake_fn callback
 * before returning, and drains/frees all buffered URLs safely.
 */
void serena_mac_open_url_uninstall(void);

/*
 * Pops the oldest queued UTF-8 URL into out_utf8 (NUL-terminated when
 * capacity > 0). Writes the URL UTF-8 byte length (excluding NUL) to *out_len
 * when non-NULL. Returns 1 if popped, 0 if empty or capacity < len + 1.
 */
uint8_t serena_mac_open_url_poll(char *out_utf8, size_t capacity, size_t *out_len);

/*
 * Enqueues a UTF-8 URL through the exact mutex ring queue and active-wake
 * callback path for deterministic testing without OS LaunchServices dialogs.
 * Returns 1 if enqueued, 0 if uninstalled or invalid.
 */
uint8_t serena_mac_open_url_enqueue_for_testing(const char *utf8_url);

/*
 * Safely activates the running macOS application on the main thread when a
 * deep link is handled (marshaled off-main-thread via CFRunLoopPerformBlock).
 */
void serena_mac_bring_app_to_front(void);

#ifdef __cplusplus
}
#endif

#endif /* SERENA_CSERENA_MAC_OPEN_URL_H_ */
