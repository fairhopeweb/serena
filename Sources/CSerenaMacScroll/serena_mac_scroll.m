#include "include/cserena_mac_scroll.h"

#import <AppKit/AppKit.h>
#include <math.h>
#include <pthread.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#if __has_feature(objc_arc)
#define SERENA_BRIDGE(p) ((__bridge id)(p))
#define SERENA_TO_VOID(o) ((__bridge void *)(o))
static inline void *serena_take_owned(id o) { return o ? (__bridge_retained void *)o : NULL; }
static inline void *serena_retain_borrowed(id o) { return o ? (__bridge_retained void *)o : NULL; }
static inline void serena_drop_local(id o) { (void)o; }
static inline void serena_release_handle(void *p) {
  if (p) {
    id o = (__bridge_transfer id)p;
    (void)o;
  }
}
#else
#define SERENA_BRIDGE(p) ((id)(p))
#define SERENA_TO_VOID(o) ((void *)(o))
static inline void *serena_take_owned(id o) { return (void *)o; }
static inline void *serena_retain_borrowed(id o) { return o ? (void *)[o retain] : NULL; }
static inline void serena_drop_local(id o) { [o release]; }
static inline void serena_release_handle(void *p) {
  if (p) {
    [(id)p release];
  }
}
#endif

#define SERENA_MAC_SCROLL_RING_CAP 256u

typedef struct SerenaWakeFrame {
  pthread_t thread;
  struct SerenaWakeFrame *next;
} SerenaWakeFrame;

/*
 * Shared state captured by the NSEvent monitor block. Never retains the monitor
 * token or SerenaMacScrollBox, preventing any monitor <-> block retain cycle.
 */
@interface SerenaMacScrollState : NSObject {
 @public
  pthread_mutex_t mutex;
  pthread_cond_t wakeCond;
  int syncInitialized;
  void *targetWindow;
  SerenaMacScrollWakeFn wakeFn;
  void *wakeContext;
  SerenaMacScrollSample ring[SERENA_MAC_SCROLL_RING_CAP];
  size_t head;
  size_t count;
  int uninstalled;
  SerenaWakeFrame *activeWakes;
}
@end

@implementation SerenaMacScrollState
- (instancetype)init {
  self = [super init];
  if (!self) {
    return nil;
  }
  if (pthread_mutex_init(&self->mutex, NULL) != 0) {
    serena_drop_local(self);
    return nil;
  }
  if (pthread_cond_init(&self->wakeCond, NULL) != 0) {
    pthread_mutex_destroy(&self->mutex);
    serena_drop_local(self);
    return nil;
  }
  self->syncInitialized = 1;
  return self;
}

- (void)dealloc {
  if (self->syncInitialized) {
    pthread_cond_destroy(&self->wakeCond);
    pthread_mutex_destroy(&self->mutex);
    self->syncInitialized = 0;
  }
#if !__has_feature(objc_arc)
  [super dealloc];
#endif
}
@end

static void serena_wait_for_other_wakes_locked(SerenaMacScrollState *state);

/*
 * Outer handle returned to callers. Owns the monitor registration and a strong
 * reference to SerenaMacScrollState; neither the monitor nor state retains it.
 */
@interface SerenaMacScrollBox : NSObject {
 @public
  void *state;
  void *monitor;
}
@end

@implementation SerenaMacScrollBox
- (void)dealloc {
  if (self->state) {
    SerenaMacScrollState *st = (SerenaMacScrollState *)SERENA_BRIDGE(self->state);
    void *mon = NULL;
    pthread_mutex_lock(&st->mutex);
    st->uninstalled = 1;
    st->targetWindow = NULL;
    st->wakeFn = NULL;
    st->wakeContext = NULL;
    st->head = 0u;
    st->count = 0u;
    mon = self->monitor;
    self->monitor = NULL;
    pthread_mutex_unlock(&st->mutex);
    if (mon) {
      [NSEvent removeMonitor:SERENA_BRIDGE(mon)];
      serena_release_handle(mon);
    }
    pthread_mutex_lock(&st->mutex);
    serena_wait_for_other_wakes_locked(st);
    pthread_mutex_unlock(&st->mutex);
    serena_release_handle(self->state);
    self->state = NULL;
  }
#if !__has_feature(objc_arc)
  [super dealloc];
#endif
}
@end

static uint8_t serena_map_event_phase(NSEventPhase phase) {
  if (phase & NSEventPhaseCancelled) return 5u;
  if (phase & NSEventPhaseEnded) return 4u;
  if (phase & NSEventPhaseBegan) return 2u;
  if (phase & NSEventPhaseChanged) return 3u;
  if (phase & NSEventPhaseMayBegin) return 1u;
  if (phase & NSEventPhaseStationary) return 6u;
  return 0u;
}

static uint8_t serena_map_momentum_phase(NSEventPhase phase) {
  if (phase & NSEventPhaseCancelled) return 4u;
  if (phase & NSEventPhaseEnded) return 3u;
  if (phase & NSEventPhaseBegan) return 1u;
  if (phase & NSEventPhaseChanged) return 2u;
  return 0u;
}

static uint8_t serena_map_modifiers(NSEventModifierFlags flags) {
  uint8_t out = 0u;
  if (flags & NSEventModifierFlagShift) out |= (uint8_t)(1u << 0);
  if (flags & NSEventModifierFlagControl) out |= (uint8_t)(1u << 1);
  if (flags & NSEventModifierFlagOption) out |= (uint8_t)(1u << 2);
  if (flags & NSEventModifierFlagCommand) out |= (uint8_t)(1u << 3);
  return out;
}

static SerenaMacScrollSample serena_extract_scroll_sample(
    NSEvent *event,
    NSWindow *eventWindow
) {
  SerenaMacScrollSample sample;
  memset(&sample, 0, sizeof(sample));

  NSView *contentView = [eventWindow contentView];
  NSRect bounds = contentView
      ? [contentView bounds]
      : [eventWindow contentRectForFrameRect:[eventWindow frame]];
  NSPoint loc = contentView
      ? [contentView convertPoint:[event locationInWindow] fromView:nil]
      : [event locationInWindow];
  sample.x = (float)loc.x;
  sample.y = (contentView && [contentView isFlipped])
      ? (float)loc.y
      : (float)(bounds.size.height - loc.y);

  BOOL precise = [event hasPreciseScrollingDeltas];
  CGFloat rawX = [event scrollingDeltaX];
  CGFloat rawY = [event scrollingDeltaY];
  if (!precise && rawX == 0.0 && rawY == 0.0) {
    rawX = [event deltaX];
    rawY = [event deltaY];
  }
  float dx = (float)(-rawX);
  float dy = (float)(-rawY);
  sample.deltaX = (dx == 0.0f) ? 0.0f : dx;
  sample.deltaY = (dy == 0.0f) ? 0.0f : dy;

  sample.phase = serena_map_event_phase([event phase]);
  sample.momentumPhase = serena_map_momentum_phase([event momentumPhase]);
  sample.hasPrecise = precise ? 1u : 0u;
  sample.modifiers = serena_map_modifiers([event modifierFlags]);
  sample.timestamp = (double)[event timestamp];
  return sample;
}

static void serena_ring_push_locked(SerenaMacScrollState *state, SerenaMacScrollSample sample) {
  if (state->count < SERENA_MAC_SCROLL_RING_CAP) {
    size_t tail = (state->head + state->count) % SERENA_MAC_SCROLL_RING_CAP;
    state->ring[tail] = sample;
    state->count += 1u;
  } else {
    state->ring[state->head] = sample;
    state->head = (state->head + 1u) % SERENA_MAC_SCROLL_RING_CAP;
  }
}

static NSEvent *serena_handle_scroll_event(SerenaMacScrollState *state, NSEvent *event) {
  if (!state || !event) {
    return event;
  }
  void *stateKeepAlive = serena_retain_borrowed(state);
  NSWindow *eventWindow = [event window];
  if (!eventWindow) {
    serena_release_handle(stateKeepAlive);
    return event;
  }
  pthread_mutex_lock(&state->mutex);
  int matches = (!state->uninstalled && SERENA_TO_VOID(eventWindow) == state->targetWindow);
  pthread_mutex_unlock(&state->mutex);
  if (!matches) {
    serena_release_handle(stateKeepAlive);
    return event;
  }

  SerenaMacScrollSample sample = serena_extract_scroll_sample(event, eventWindow);

  SerenaMacScrollWakeFn localWakeFn = NULL;
  void *localWakeCtx = NULL;
  SerenaWakeFrame wakeFrame;
  pthread_mutex_lock(&state->mutex);
  if (state->uninstalled || SERENA_TO_VOID(eventWindow) != state->targetWindow) {
    pthread_mutex_unlock(&state->mutex);
    serena_release_handle(stateKeepAlive);
    return event;
  }
  serena_ring_push_locked(state, sample);
  localWakeFn = state->wakeFn;
  localWakeCtx = state->wakeContext;
  if (localWakeFn) {
    wakeFrame.thread = pthread_self();
    wakeFrame.next = state->activeWakes;
    state->activeWakes = &wakeFrame;
  }
  pthread_mutex_unlock(&state->mutex);

  if (localWakeFn) {
    localWakeFn(localWakeCtx);
    pthread_mutex_lock(&state->mutex);
    SerenaWakeFrame **cursor = &state->activeWakes;
    while (*cursor) {
      if (*cursor == &wakeFrame) {
        *cursor = wakeFrame.next;
        break;
      }
      cursor = &(*cursor)->next;
    }
    pthread_cond_broadcast(&state->wakeCond);
    pthread_mutex_unlock(&state->mutex);
  }
  serena_release_handle(stateKeepAlive);
  return nil;
}

static void serena_wait_for_other_wakes_locked(SerenaMacScrollState *state) {
  pthread_t selfThread = pthread_self();
  for (;;) {
    int otherInFlight = 0;
    for (SerenaWakeFrame *cur = state->activeWakes; cur != NULL; cur = cur->next) {
      if (!pthread_equal(cur->thread, selfThread)) {
        otherInFlight = 1;
        break;
      }
    }
    if (!otherInFlight) {
      break;
    }
    pthread_cond_wait(&state->wakeCond, &state->mutex);
  }
}

void *serena_mac_scroll_install(
    void *ns_window,
    SerenaMacScrollWakeFn wake_fn,
    void *wake_context
) {
  if (!ns_window) {
    return NULL;
  }
  @autoreleasepool {
    [[NSUserDefaults standardUserDefaults]
        registerDefaults:@{@"AppleMomentumScrollSupported": @YES}];

    SerenaMacScrollState *state = [[SerenaMacScrollState alloc] init];
    if (!state) {
      return NULL;
    }
    state->targetWindow = ns_window;
    state->wakeFn = wake_fn;
    state->wakeContext = wake_context;
    state->head = 0u;
    state->count = 0u;
    state->uninstalled = 0;
    state->activeWakes = NULL;

    SerenaMacScrollBox *box = [[SerenaMacScrollBox alloc] init];
    if (!box) {
      serena_drop_local(state);
      return NULL;
    }
    box->state = serena_take_owned(state);
    box->monitor = NULL;

    id mon = [NSEvent
        addLocalMonitorForEventsMatchingMask:NSEventMaskScrollWheel
                                     handler:^NSEvent *(NSEvent *event) {
                                       return serena_handle_scroll_event(state, event);
                                     }];
    if (!mon) {
      serena_drop_local(box);
      return NULL;
    }

    pthread_mutex_lock(&state->mutex);
    box->monitor = serena_retain_borrowed(mon);
    pthread_mutex_unlock(&state->mutex);
    return serena_take_owned(box);
  }
}

size_t serena_mac_scroll_drain(
    void *monitor_handle,
    SerenaMacScrollSample *out_samples,
    size_t max_samples
) {
  if (!monitor_handle || !out_samples || max_samples == 0u) {
    return 0u;
  }
  SerenaMacScrollBox *box = (SerenaMacScrollBox *)SERENA_BRIDGE(monitor_handle);
  if (!box->state) {
    return 0u;
  }
  SerenaMacScrollState *state = (SerenaMacScrollState *)SERENA_BRIDGE(box->state);
  pthread_mutex_lock(&state->mutex);
  if (state->uninstalled || state->count == 0u) {
    pthread_mutex_unlock(&state->mutex);
    return 0u;
  }
  size_t to_copy = state->count < max_samples ? state->count : max_samples;
  for (size_t i = 0u; i < to_copy; ++i) {
    out_samples[i] = state->ring[(state->head + i) % SERENA_MAC_SCROLL_RING_CAP];
  }
  state->head = (state->head + to_copy) % SERENA_MAC_SCROLL_RING_CAP;
  state->count -= to_copy;
  if (state->count == 0u) {
    state->head = 0u;
  }
  pthread_mutex_unlock(&state->mutex);
  return to_copy;
}

void serena_mac_scroll_uninstall(void *monitor_handle) {
  if (!monitor_handle) {
    return;
  }
  @autoreleasepool {
    SerenaMacScrollBox *box = (SerenaMacScrollBox *)SERENA_BRIDGE(monitor_handle);
    if (!box->state) {
      serena_release_handle(monitor_handle);
      return;
    }
    SerenaMacScrollState *state = (SerenaMacScrollState *)SERENA_BRIDGE(box->state);
    void *mon = NULL;

    pthread_mutex_lock(&state->mutex);
    if (state->uninstalled) {
      pthread_mutex_unlock(&state->mutex);
      return;
    }
    state->uninstalled = 1;
    state->targetWindow = NULL;
    state->wakeFn = NULL;
    state->wakeContext = NULL;
    state->head = 0u;
    state->count = 0u;
    mon = box->monitor;
    box->monitor = NULL;
    pthread_mutex_unlock(&state->mutex);

    if (mon) {
      [NSEvent removeMonitor:SERENA_BRIDGE(mon)];
      serena_release_handle(mon);
    }

    pthread_mutex_lock(&state->mutex);
    serena_wait_for_other_wakes_locked(state);
    pthread_mutex_unlock(&state->mutex);

    serena_release_handle(monitor_handle);
  }
}

static float serena_sanitize_inset(double value) {
  if (!isfinite(value) || value <= 0.0) {
    return 0.0f;
  }
  return (float)value;
}

static NSWindow *serena_checked_ns_window(void *ns_window) {
  if (!ns_window || ![NSThread isMainThread]) {
    return nil;
  }
  id obj = SERENA_BRIDGE(ns_window);
  return [obj isKindOfClass:[NSWindow class]] ? (NSWindow *)obj : nil;
}

void serena_mac_window_apply_titlebar_style(void *ns_window, uint8_t style) {
  if (!ns_window) { return; }
  @autoreleasepool {
    NSWindow *win = serena_checked_ns_window(ns_window);
    if (!win) { return; }
    NSWindowStyleMask mask = [win styleMask];
    if (style == 0u) {
      mask &= ~NSWindowStyleMaskFullSizeContentView;
      [win setStyleMask:mask];
      [win setTitlebarAppearsTransparent:NO];
      [win setTitleVisibility:NSWindowTitleVisible];
      if (@available(macOS 11.0, *)) { [win setToolbarStyle:NSWindowToolbarStyleAutomatic]; }
    } else if (style == 1u) {
      mask |= NSWindowStyleMaskFullSizeContentView;
      [win setStyleMask:mask];
      [win setTitlebarAppearsTransparent:YES];
      [win setTitleVisibility:NSWindowTitleHidden];
      if (@available(macOS 11.0, *)) { [win setToolbarStyle:NSWindowToolbarStyleUnified]; }
    } else if (style == 2u) {
      mask |= NSWindowStyleMaskFullSizeContentView;
      [win setStyleMask:mask];
      [win setTitlebarAppearsTransparent:YES];
      [win setTitleVisibility:NSWindowTitleHidden];
      if (@available(macOS 11.0, *)) { [win setToolbarStyle:NSWindowToolbarStyleAutomatic]; }
    }
  }
}

uint8_t serena_mac_window_get_safe_area_insets(
    void *ns_window,
    float *out_top,
    float *out_leading,
    float *out_bottom,
    float *out_trailing
) {
  if (out_top) *out_top = 0.0f;
  if (out_leading) *out_leading = 0.0f;
  if (out_bottom) *out_bottom = 0.0f;
  if (out_trailing) *out_trailing = 0.0f;
  if (!ns_window) { return 0u; }
  @autoreleasepool {
    NSWindow *win = serena_checked_ns_window(ns_window);
    if (!win) { return 0u; }
    if (([win styleMask] & NSWindowStyleMaskFullSizeContentView) == 0) {
      return 1u;
    }
    NSRect frame = [win frame];
    NSRect contentLayout = [win contentLayoutRect];
    double topInset = (double)(frame.size.height - NSMaxY(contentLayout));
    if (topInset <= 0.0) {
      topInset = (double)(frame.size.height - contentLayout.size.height);
    }
    double bottomInset = (double)contentLayout.origin.y;
    double leadingInset = 0.0;
    double trailingInset = 0.0;

    const NSWindowButton buttons[3] = {
      NSWindowCloseButton, NSWindowMiniaturizeButton, NSWindowZoomButton
    };
    for (size_t i = 0u; i < 3u; ++i) {
      NSButton *btn = [win standardWindowButton:buttons[i]];
      if (!btn || [btn isHidden] || [btn window] != win) { continue; }
      NSRect btnRect = [btn convertRect:[btn bounds] toView:nil];
      if (btnRect.size.width <= 0.0 || btnRect.size.height <= 0.0) { continue; }
      double btnBottom = (double)(frame.size.height - NSMinY(btnRect));
      if (btnBottom > topInset) { topInset = btnBottom; }
      if (NSMinX(btnRect) > frame.size.width * 0.5) {
        double rightSpan = (double)(frame.size.width - NSMinX(btnRect));
        if (rightSpan > trailingInset) { trailingInset = rightSpan; }
      } else {
        double leftSpan = (double)NSMaxX(btnRect);
        if (leftSpan > leadingInset) { leadingInset = leftSpan; }
      }
    }
    if (out_top) *out_top = serena_sanitize_inset(topInset);
    if (out_leading) *out_leading = serena_sanitize_inset(leadingInset);
    if (out_bottom) *out_bottom = serena_sanitize_inset(bottomInset);
    if (out_trailing) *out_trailing = serena_sanitize_inset(trailingInset);
    return 1u;
  }
}

uint8_t serena_mac_window_is_in_live_resize(void *ns_window) {
  if (!ns_window) { return 0u; }
  @autoreleasepool {
    NSWindow *win = serena_checked_ns_window(ns_window);
    return (win && [win inLiveResize]) ? 1u : 0u;
  }
}

uint8_t serena_mac_window_verify_non_window_safety(void) {
  @autoreleasepool {
    NSObject *obj = [[NSObject alloc] init];
    void *raw = SERENA_TO_VOID(obj);
    serena_mac_window_apply_titlebar_style(raw, 1u);
    float t = -1.0f, l = -1.0f, b = -1.0f, r = -1.0f;
    uint8_t safeOk = serena_mac_window_get_safe_area_insets(raw, &t, &l, &b, &r);
    uint8_t live = serena_mac_window_is_in_live_resize(raw);
    serena_drop_local(obj);
    return (safeOk == 0u && live == 0u && t == 0.0f && l == 0.0f && b == 0.0f && r == 0.0f)
        ? 1u : 0u;
  }
}
