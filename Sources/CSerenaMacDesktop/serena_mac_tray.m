#include "include/cserena_mac_desktop.h"
#include "serena_mac_objc_internal.h"

#import <AppKit/AppKit.h>
#import <CoreFoundation/CoreFoundation.h>
#include <pthread.h>
#include <stdatomic.h>
#include <string.h>

#define SERENA_TRAY_RING_CAP 128u

@interface SerenaMacTrayState : NSObject {
 @public
  pthread_mutex_t mutex;
  int mutexInitialized;
  SerenaMacDesktopWakeFn wakeFn;
  void *wakeContext;
  SerenaMacTrayEvent ring[SERENA_TRAY_RING_CAP];
  size_t head;
  size_t count;
  int destroyed;
}
- (void)handleStatusClick:(id)sender;
- (void)handleMenuItem:(id)sender;
@end

static void serena_tray_push_event(SerenaMacTrayState *st, SerenaMacTrayEvent ev) {
  if (!st) return;
  SerenaMacDesktopWakeFn wake = NULL;
  void *wakeCtx = NULL;
  pthread_mutex_lock(&st->mutex);
  if (!st->destroyed) {
    if (st->count == SERENA_TRAY_RING_CAP) {
      st->head = (st->head + 1u) % SERENA_TRAY_RING_CAP;
      st->count -= 1u;
    }
    size_t tail = (st->head + st->count) % SERENA_TRAY_RING_CAP;
    st->ring[tail] = ev;
    st->count += 1u;
    wake = st->wakeFn;
    wakeCtx = st->wakeContext;
  }
  pthread_mutex_unlock(&st->mutex);
  if (wake) {
    wake(wakeCtx);
  }
}

@implementation SerenaMacTrayState
- (instancetype)init {
  self = [super init];
  if (!self) return nil;
  if (pthread_mutex_init(&self->mutex, NULL) != 0) {
    serena_drop_local(self);
    return nil;
  }
  self->mutexInitialized = 1;
  return self;
}

- (void)handleStatusClick:(__unused id)sender {
  SerenaMacTrayEvent ev;
  memset(&ev, 0, sizeof(ev));
  ev.kind = SERENA_MAC_TRAY_EVENT_CLICKED;
  serena_tray_push_event(self, ev);
}

- (void)handleMenuItem:(id)sender {
  if (![sender isKindOfClass:[NSMenuItem class]]) return;
  NSMenuItem *item = (NSMenuItem *)sender;
  id rep = [item representedObject];
  SerenaMacTrayEvent ev;
  memset(&ev, 0, sizeof(ev));
  ev.kind = SERENA_MAC_TRAY_EVENT_MENU_ITEM;
  if ([rep isKindOfClass:[NSString class]]) {
    const char *utf8 = [(NSString *)rep UTF8String];
    if (utf8) {
      strncpy(ev.item_id, utf8, sizeof(ev.item_id) - 1u);
      ev.item_id[sizeof(ev.item_id) - 1u] = '\0';
    }
  }
  serena_tray_push_event(self, ev);
}

- (void)dealloc {
  if (self->mutexInitialized) {
    pthread_mutex_destroy(&self->mutex);
    self->mutexInitialized = 0;
  }
#if !__has_feature(objc_arc)
  [super dealloc];
#endif
}
@end

@interface SerenaMacTrayBox : NSObject {
 @public
  void *state;
  void *statusItem;
}
@end

@implementation SerenaMacTrayBox
- (void)dealloc {
  if (self->state) {
    SerenaMacTrayState *st = (SerenaMacTrayState *)SERENA_BRIDGE(self->state);
    pthread_mutex_lock(&st->mutex);
    st->destroyed = 1;
    st->wakeFn = NULL;
    st->wakeContext = NULL;
    pthread_mutex_unlock(&st->mutex);
  }
  if (self->statusItem) {
    NSStatusItem *item = (NSStatusItem *)SERENA_BRIDGE(self->statusItem);
    [item setMenu:nil];
    [[item button] setTarget:nil];
    [[item button] setAction:NULL];
    [[NSStatusBar systemStatusBar] removeStatusItem:item];
    serena_release_handle(self->statusItem);
    self->statusItem = NULL;
  }
  if (self->state) {
    serena_release_handle(self->state);
    self->state = NULL;
  }
#if !__has_feature(objc_arc)
  [super dealloc];
#endif
}
@end

static NSImage *serena_tray_image_from_rgba(
    const uint8_t *rgba,
    uint32_t width,
    uint32_t height
) {
  if (!rgba || width == 0u || height == 0u || width > 256u || height > 256u) {
    return nil;
  }
  NSBitmapImageRep *rep = [[NSBitmapImageRep alloc]
      initWithBitmapDataPlanes:NULL
                    pixelsWide:(NSInteger)width
                    pixelsHigh:(NSInteger)height
                 bitsPerSample:8
               samplesPerPixel:4
                      hasAlpha:YES
                      isPlanar:NO
                colorSpaceName:NSCalibratedRGBColorSpace
                   bytesPerRow:(NSInteger)(width * 4u)
                  bitsPerPixel:32];
  if (!rep) return nil;
  unsigned char *dst = [rep bitmapData];
  if (!dst) {
    serena_drop_local(rep);
    return nil;
  }
  memcpy(dst, rgba, (size_t)width * (size_t)height * 4u);
  NSImage *image = [[NSImage alloc] initWithSize:NSMakeSize(18.0, 18.0)];
  [image addRepresentation:rep];
  [image setTemplate:NO];
  serena_drop_local(rep);
  return image;
}

static void serena_tray_apply_button_content(
    NSStatusBarButton *button,
    const char *title,
    const char *symbol_name,
    const char *tooltip,
    const uint8_t *icon_rgba,
    uint32_t icon_width,
    uint32_t icon_height
) {
  if (!button) return;
  NSString *titleStr = (title && title[0] != '\0') ? [NSString stringWithUTF8String:title] : @"";
  [button setTitle:(titleStr ?: @"")];
  if (tooltip && tooltip[0] != '\0') {
    [button setToolTip:[NSString stringWithUTF8String:tooltip]];
  } else {
    [button setToolTip:nil];
  }
  NSImage *img = nil;
  if (symbol_name && symbol_name[0] != '\0') {
    NSString *sym = [NSString stringWithUTF8String:symbol_name];
    if (sym) {
      img = [NSImage imageWithSystemSymbolName:sym accessibilityDescription:titleStr];
      [img setTemplate:YES];
    }
  }
  if (!img && icon_rgba && icon_width > 0u && icon_height > 0u) {
    img = serena_tray_image_from_rgba(icon_rgba, icon_width, icon_height);
  }
  [button setImage:img];
}

void *serena_mac_tray_create(
    const char *title,
    const char *symbol_name,
    const char *tooltip,
    const uint8_t *icon_rgba,
    uint32_t icon_width,
    uint32_t icon_height,
    SerenaMacDesktopWakeFn wake_fn,
    void *wake_context
) {
  if (![NSThread isMainThread]) return NULL;
  @autoreleasepool {
    if (![NSApplication sharedApplication]) return NULL;
    NSStatusItem *item =
        [[NSStatusBar systemStatusBar] statusItemWithLength:NSVariableStatusItemLength];
    if (!item) return NULL;
    SerenaMacTrayState *st = [[SerenaMacTrayState alloc] init];
    if (!st) {
      [[NSStatusBar systemStatusBar] removeStatusItem:item];
      return NULL;
    }
    st->wakeFn = wake_fn;
    st->wakeContext = wake_context;

    NSStatusBarButton *button = [item button];
    serena_tray_apply_button_content(
        button, title, symbol_name, tooltip, icon_rgba, icon_width, icon_height
    );
    [button setTarget:st];
    [button setAction:@selector(handleStatusClick:)];

    SerenaMacTrayBox *box = [[SerenaMacTrayBox alloc] init];
    if (!box) {
      [[NSStatusBar systemStatusBar] removeStatusItem:item];
      serena_drop_local(st);
      return NULL;
    }
    box->state = serena_take_owned(st);
    box->statusItem = serena_retain_borrowed(item);
    return serena_take_owned(box);
  }
}

uint8_t serena_mac_tray_update(
    void *tray_handle,
    const char *title,
    const char *symbol_name,
    const char *tooltip,
    const uint8_t *icon_rgba,
    uint32_t icon_width,
    uint32_t icon_height
) {
  if (!tray_handle || ![NSThread isMainThread]) return 0u;
  @autoreleasepool {
    SerenaMacTrayBox *box = (SerenaMacTrayBox *)SERENA_BRIDGE(tray_handle);
    if (![box isKindOfClass:[SerenaMacTrayBox class]] || !box->statusItem) return 0u;
    NSStatusItem *item = (NSStatusItem *)SERENA_BRIDGE(box->statusItem);
    serena_tray_apply_button_content(
        [item button], title, symbol_name, tooltip, icon_rgba, icon_width, icon_height
    );
    return 1u;
  }
}

uint8_t serena_mac_tray_set_menu(
    void *tray_handle,
    const SerenaMacTrayMenuItem *items,
    size_t count
) {
  if (!tray_handle || ![NSThread isMainThread]) return 0u;
  @autoreleasepool {
    SerenaMacTrayBox *box = (SerenaMacTrayBox *)SERENA_BRIDGE(tray_handle);
    if (![box isKindOfClass:[SerenaMacTrayBox class]] || !box->statusItem || !box->state) {
      return 0u;
    }
    NSStatusItem *statusItem = (NSStatusItem *)SERENA_BRIDGE(box->statusItem);
    SerenaMacTrayState *st = (SerenaMacTrayState *)SERENA_BRIDGE(box->state);
    if (count == 0u || items == NULL) {
      [statusItem setMenu:nil];
      return 1u;
    }
    NSMenu *menu = [[NSMenu alloc] initWithTitle:@""];
    [menu setAutoenablesItems:NO];
    for (size_t i = 0u; i < count; ++i) {
      const SerenaMacTrayMenuItem *spec = &items[i];
      if (spec->is_separator != 0u) {
        [menu addItem:[NSMenuItem separatorItem]];
        continue;
      }
      NSString *titleStr = spec->title ? [NSString stringWithUTF8String:spec->title] : @"";
      NSMenuItem *mi = [[NSMenuItem alloc] initWithTitle:(titleStr ?: @"")
                                                  action:@selector(handleMenuItem:)
                                           keyEquivalent:@""];
      [mi setTarget:st];
      [mi setEnabled:(spec->is_enabled != 0u)];
      [mi setState:(spec->is_checked != 0u ? NSControlStateValueOn : NSControlStateValueOff)];
      if (spec->id) {
        [mi setRepresentedObject:[NSString stringWithUTF8String:spec->id]];
      }
      [menu addItem:mi];
      serena_drop_local(mi);
    }
    [statusItem setMenu:menu];
    serena_drop_local(menu);
    return 1u;
  }
}

size_t serena_mac_tray_drain(
    void *tray_handle,
    SerenaMacTrayEvent *out_events,
    size_t max_events
) {
  if (!tray_handle || !out_events || max_events == 0u) return 0u;
  SerenaMacTrayBox *box = (SerenaMacTrayBox *)SERENA_BRIDGE(tray_handle);
  if (!box->state) return 0u;
  SerenaMacTrayState *st = (SerenaMacTrayState *)SERENA_BRIDGE(box->state);
  size_t drained = 0u;
  pthread_mutex_lock(&st->mutex);
  while (drained < max_events && st->count > 0u) {
    out_events[drained++] = st->ring[st->head];
    st->head = (st->head + 1u) % SERENA_TRAY_RING_CAP;
    st->count -= 1u;
  }
  pthread_mutex_unlock(&st->mutex);
  return drained;
}

void serena_mac_tray_destroy(void *tray_handle) {
  if (!tray_handle || ![NSThread isMainThread]) return;
  @autoreleasepool {
    serena_release_handle(tray_handle);
  }
}

uint8_t serena_mac_app_set_accessory_policy(uint8_t accessory) {
  if (![NSThread isMainThread]) return 0u;
  @autoreleasepool {
    NSApplication *app = [NSApplication sharedApplication];
    if (!app) return 0u;
    NSApplicationActivationPolicy policy = accessory != 0
        ? NSApplicationActivationPolicyAccessory : NSApplicationActivationPolicyRegular;
    return [app setActivationPolicy:policy] ? 1u : 0u;
  }
}

static _Atomic uint32_t g_serena_runloop_woken = 0u;
static _Atomic(CFRunLoopSourceRef) g_serena_runloop_wake_source = NULL;
static pthread_mutex_t g_serena_runloop_init_mutex = PTHREAD_MUTEX_INITIALIZER;

static void serena_runloop_wake_perform(void *info) { (void)info; }

static CFRunLoopSourceRef serena_ensure_main_wake_source(void) {
  CFRunLoopSourceRef src =
      atomic_load_explicit(&g_serena_runloop_wake_source, memory_order_acquire);
  if (src) return src;
  pthread_mutex_lock(&g_serena_runloop_init_mutex);
  src = atomic_load_explicit(&g_serena_runloop_wake_source, memory_order_relaxed);
  if (!src) {
    CFRunLoopSourceContext ctx;
    memset(&ctx, 0, sizeof(ctx));
    ctx.version = 0;
    ctx.perform = serena_runloop_wake_perform;
    src = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &ctx);
    if (src) {
      CFRunLoopAddSource(CFRunLoopGetMain(), src, kCFRunLoopDefaultMode);
      atomic_store_explicit(&g_serena_runloop_wake_source, src, memory_order_release);
    }
  }
  pthread_mutex_unlock(&g_serena_runloop_init_mutex);
  return src;
}

static void serena_drain_app_events(NSApplication *app) {
  NSEvent *ev = nil;
  while ((ev = [app nextEventMatchingMask:NSEventMaskAny
                                untilDate:nil
                                   inMode:NSDefaultRunLoopMode
                                  dequeue:YES]) != nil) {
    [app sendEvent:ev];
  }
}

uint8_t serena_mac_app_wait_events(int32_t timeout_ms) {
  if (![NSThread isMainThread]) return 0u;
  @autoreleasepool {
    NSApplication *app = [NSApplication sharedApplication];
    if (!app) return 0u;
    (void)serena_ensure_main_wake_source();
    if (atomic_exchange_explicit(&g_serena_runloop_woken, 0u, memory_order_acq_rel) != 0u) {
      (void)CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.0, true);
      serena_drain_app_events(app);
      return 1u;
    }
    CFTimeInterval seconds = (timeout_ms < 0) ? 86400.0 : ((double)timeout_ms / 1000.0);
    CFRunLoopRunResult res = CFRunLoopRunInMode(kCFRunLoopDefaultMode, seconds, true);
    uint32_t wasWoken =
        atomic_exchange_explicit(&g_serena_runloop_woken, 0u, memory_order_acq_rel);
    serena_drain_app_events(app);
    return (wasWoken != 0u || res != kCFRunLoopRunTimedOut) ? 1u : 0u;
  }
}

void serena_mac_app_wake_runloop(void) {
  atomic_store_explicit(&g_serena_runloop_woken, 1u, memory_order_release);
  CFRunLoopSourceRef src =
      atomic_load_explicit(&g_serena_runloop_wake_source, memory_order_acquire);
  if (src) {
    CFRunLoopSourceSignal(src);
  }
  CFRunLoopRef mainLoop = CFRunLoopGetMain();
  if (mainLoop) {
    CFRunLoopWakeUp(mainLoop);
  }
}
