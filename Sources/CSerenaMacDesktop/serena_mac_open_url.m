#include "include/cserena_mac_desktop.h"
#include "serena_mac_objc_internal.h"

#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#include <CoreFoundation/CoreFoundation.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

typedef struct SerenaMacOpenURLEntry {
  char *bytes;
  size_t len;
} SerenaMacOpenURLEntry;

typedef struct SerenaMacOpenURLState {
  pthread_mutex_t mutex;
  pthread_cond_t wakeIdleCond;
  int installed;
  int activeWakeCallbacks;
  SerenaMacWakeFn wakeFn;
  void *wakeCtx;
  void *handlerObj;
  SerenaMacOpenURLEntry ring[SERENA_MAC_OPEN_URL_QUEUE_CAP];
  size_t head;
  size_t count;
} SerenaMacOpenURLState;

static pthread_mutex_t g_open_url_lifecycle_mutex = PTHREAD_MUTEX_INITIALIZER;

static SerenaMacOpenURLState g_open_url = {
  .mutex = PTHREAD_MUTEX_INITIALIZER,
  .wakeIdleCond = PTHREAD_COND_INITIALIZER,
  .installed = 0,
  .activeWakeCallbacks = 0,
  .wakeFn = NULL,
  .wakeCtx = NULL,
  .handlerObj = NULL,
  .head = 0u,
  .count = 0u
};

static void serena_open_url_clear_ring_locked(void) {
  while (g_open_url.count > 0u) {
    SerenaMacOpenURLEntry *slot = &g_open_url.ring[g_open_url.head];
    free(slot->bytes);
    slot->bytes = NULL;
    slot->len = 0u;
    g_open_url.head = (g_open_url.head + 1u) % SERENA_MAC_OPEN_URL_QUEUE_CAP;
    g_open_url.count -= 1u;
  }
  g_open_url.head = 0u;
}

static uint8_t serena_open_url_push(const char *utf8, size_t len) {
  if (!utf8 || len == 0u || len > SERENA_MAC_OPEN_URL_MAX_BYTES) return 0u;
  if (memchr(utf8, '\0', len) != NULL) return 0u;
  char *copy = (char *)malloc(len + 1u);
  if (!copy) return 0u;
  memcpy(copy, utf8, len);
  copy[len] = '\0';

  SerenaMacWakeFn wake = NULL;
  void *wakeCtx = NULL;
  uint8_t accepted = 0u;

  pthread_mutex_lock(&g_open_url.mutex);
  if (g_open_url.installed) {
    if (g_open_url.count == SERENA_MAC_OPEN_URL_QUEUE_CAP) {
      SerenaMacOpenURLEntry *oldest = &g_open_url.ring[g_open_url.head];
      free(oldest->bytes);
      oldest->bytes = NULL;
      oldest->len = 0u;
      g_open_url.head = (g_open_url.head + 1u) % SERENA_MAC_OPEN_URL_QUEUE_CAP;
      g_open_url.count -= 1u;
    }
    size_t tail = (g_open_url.head + g_open_url.count) % SERENA_MAC_OPEN_URL_QUEUE_CAP;
    g_open_url.ring[tail].bytes = copy;
    g_open_url.ring[tail].len = len;
    g_open_url.count += 1u;
    accepted = 1u;
    wake = g_open_url.wakeFn;
    wakeCtx = g_open_url.wakeCtx;
    if (wake) g_open_url.activeWakeCallbacks += 1;
  }
  pthread_mutex_unlock(&g_open_url.mutex);

  if (!accepted) {
    free(copy);
    return 0u;
  }
  if (wake) {
    wake(wakeCtx);
    pthread_mutex_lock(&g_open_url.mutex);
    g_open_url.activeWakeCallbacks -= 1;
    if (g_open_url.activeWakeCallbacks == 0) {
      pthread_cond_broadcast(&g_open_url.wakeIdleCond);
    }
    pthread_mutex_unlock(&g_open_url.mutex);
  }
  return 1u;
}

@interface SerenaMacOpenURLHandler : NSObject
- (void)handleGetURLEvent:(NSAppleEventDescriptor *)event
           withReplyEvent:(NSAppleEventDescriptor *)replyEvent;
@end

@implementation SerenaMacOpenURLHandler
- (void)handleGetURLEvent:(NSAppleEventDescriptor *)event
           withReplyEvent:(__unused NSAppleEventDescriptor *)replyEvent {
  @autoreleasepool {
    NSAppleEventDescriptor *desc = [event paramDescriptorForKeyword:keyDirectObject];
    NSString *urlString = [desc stringValue];
    if (!urlString || urlString.length == 0u) return;
    NSData *utf8 = [urlString dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8 || utf8.length == 0u) return;
    (void)serena_open_url_push((const char *)utf8.bytes, (size_t)utf8.length);
  }
}
@end

static void *serena_shared_open_url_handler(void) {
  static void *s_handler = NULL;
  if (!s_handler) {
    SerenaMacOpenURLHandler *obj = [[SerenaMacOpenURLHandler alloc] init];
    if (obj) s_handler = serena_take_owned(obj);
  }
  return s_handler;
}

static void serena_apply_ae_registration_on_main(void) {
  @autoreleasepool {
    int shouldRegister = 0;
    void *handler = NULL;
    pthread_mutex_lock(&g_open_url.mutex);
    shouldRegister = g_open_url.installed;
    handler = g_open_url.handlerObj;
    pthread_mutex_unlock(&g_open_url.mutex);

    NSAppleEventManager *mgr = [NSAppleEventManager sharedAppleEventManager];
    if (shouldRegister && handler) {
      [mgr setEventHandler:(SerenaMacOpenURLHandler *)SERENA_BRIDGE(handler)
               andSelector:@selector(handleGetURLEvent:withReplyEvent:)
             forEventClass:kInternetEventClass
                andEventID:kAEGetURL];
    } else {
      [mgr removeEventHandlerForEventClass:kInternetEventClass andEventID:kAEGetURL];
    }
  }
}

static void serena_schedule_ae_registration_sync(void) {
  if ([NSThread isMainThread]) {
    serena_apply_ae_registration_on_main();
  } else {
    CFRunLoopRef mainRL = CFRunLoopGetMain();
    if (!mainRL) return;
    CFRunLoopPerformBlock(mainRL, kCFRunLoopCommonModes, ^{
      serena_apply_ae_registration_on_main();
    });
    CFRunLoopWakeUp(mainRL);
  }
}

uint8_t serena_mac_open_url_install(SerenaMacWakeFn wake_fn, void *wake_ctx) {
  @autoreleasepool {
    pthread_mutex_lock(&g_open_url_lifecycle_mutex);
    void *handler = serena_shared_open_url_handler();
    if (!handler) {
      pthread_mutex_unlock(&g_open_url_lifecycle_mutex);
      return 0u;
    }

    pthread_mutex_lock(&g_open_url.mutex);
    g_open_url.wakeFn = NULL;
    g_open_url.wakeCtx = NULL;
    while (g_open_url.activeWakeCallbacks > 0) {
      pthread_cond_wait(&g_open_url.wakeIdleCond, &g_open_url.mutex);
    }
    g_open_url.handlerObj = handler;
    g_open_url.wakeFn = wake_fn;
    g_open_url.wakeCtx = wake_ctx;
    g_open_url.installed = 1;
    pthread_mutex_unlock(&g_open_url.mutex);

    serena_schedule_ae_registration_sync();
    pthread_mutex_unlock(&g_open_url_lifecycle_mutex);
    return 1u;
  }
}

void serena_mac_open_url_uninstall(void) {
  @autoreleasepool {
    pthread_mutex_lock(&g_open_url_lifecycle_mutex);
    pthread_mutex_lock(&g_open_url.mutex);
    g_open_url.installed = 0;
    g_open_url.wakeFn = NULL;
    g_open_url.wakeCtx = NULL;
    while (g_open_url.activeWakeCallbacks > 0) {
      pthread_cond_wait(&g_open_url.wakeIdleCond, &g_open_url.mutex);
    }
    serena_open_url_clear_ring_locked();
    pthread_mutex_unlock(&g_open_url.mutex);

    serena_schedule_ae_registration_sync();
    pthread_mutex_unlock(&g_open_url_lifecycle_mutex);
  }
}

uint8_t serena_mac_open_url_poll(char *out_utf8, size_t capacity, size_t *out_len) {
  if (!out_utf8 || capacity == 0u) {
    if (out_len) *out_len = 0u;
    return 0u;
  }
  pthread_mutex_lock(&g_open_url.mutex);
  if (g_open_url.count == 0u) {
    pthread_mutex_unlock(&g_open_url.mutex);
    if (out_len) *out_len = 0u;
    return 0u;
  }
  SerenaMacOpenURLEntry *slot = &g_open_url.ring[g_open_url.head];
  size_t len = slot->len;
  if (out_len) *out_len = len;
  if (len + 1u > capacity) {
    pthread_mutex_unlock(&g_open_url.mutex);
    return 0u;
  }
  memcpy(out_utf8, slot->bytes, len);
  out_utf8[len] = '\0';
  free(slot->bytes);
  slot->bytes = NULL;
  slot->len = 0u;
  g_open_url.head = (g_open_url.head + 1u) % SERENA_MAC_OPEN_URL_QUEUE_CAP;
  g_open_url.count -= 1u;
  pthread_mutex_unlock(&g_open_url.mutex);
  return 1u;
}

uint8_t serena_mac_open_url_enqueue_for_testing(const char *utf8_url) {
  if (!utf8_url || utf8_url[0] == '\0') return 0u;
  size_t len = strnlen(utf8_url, SERENA_MAC_OPEN_URL_MAX_BYTES + 1u);
  if (len == 0u || len > SERENA_MAC_OPEN_URL_MAX_BYTES) return 0u;
  return serena_open_url_push(utf8_url, len);
}

static void serena_bring_app_to_front_on_main(void) {
  @autoreleasepool {
    if (!NSApp) return;
    if ([NSApp activationPolicy] == NSApplicationActivationPolicyProhibited) return;
#if defined(__MAC_14_0)
    if (@available(macOS 14.0, *)) {
      [NSApp activate];
      return;
    }
#endif
    [[NSRunningApplication currentApplication]
        activateWithOptions:NSApplicationActivateAllWindows];
  }
}

void serena_mac_bring_app_to_front(void) {
  if ([NSThread isMainThread]) {
    serena_bring_app_to_front_on_main();
  } else {
    CFRunLoopRef mainRL = CFRunLoopGetMain();
    if (!mainRL) return;
    CFRunLoopPerformBlock(mainRL, kCFRunLoopCommonModes, ^{
      serena_bring_app_to_front_on_main();
    });
    CFRunLoopWakeUp(mainRL);
  }
}
