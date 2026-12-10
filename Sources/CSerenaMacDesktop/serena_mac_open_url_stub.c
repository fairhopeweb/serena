#include "include/cserena_mac_desktop.h"

uint8_t serena_mac_open_url_install(SerenaMacWakeFn wake_fn, void *wake_ctx) {
  (void)wake_fn;
  (void)wake_ctx;
  return 0u;
}

void serena_mac_open_url_uninstall(void) {}

uint8_t serena_mac_open_url_poll(char *out_utf8, size_t capacity, size_t *out_len) {
  (void)out_utf8;
  (void)capacity;
  if (out_len) *out_len = 0u;
  return 0u;
}

uint8_t serena_mac_open_url_enqueue_for_testing(const char *utf8_url) {
  (void)utf8_url;
  return 0u;
}

void serena_mac_bring_app_to_front(void) {}
