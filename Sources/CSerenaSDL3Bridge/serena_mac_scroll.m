#include "include/cserena_sdl3_bridge.h"

#import <AppKit/AppKit.h>
#import <os/lock.h>
#include <sched.h>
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

@interface SerenaMacScrollBox : NSObject {
 @public
  os_unfair_lock lock;
  void *targetWindow;
  void *monitor;
  SerenaMacScrollWakeFn wakeFn;
  void *wakeContext;
  SerenaMacScrollSample ring[SERENA_MAC_SCROLL_RING_CAP];
  size_t head;
  size_t count;
  int uninstalled;
  int inFlightWake;
}
@end

@implementation SerenaMacScrollBox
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

static void serena_ring_push_locked(SerenaMacScrollBox *box, SerenaMacScrollSample sample) {
  if (box->count < SERENA_MAC_SCROLL_RING_CAP) {
    size_t tail = (box->head + box->count) % SERENA_MAC_SCROLL_RING_CAP;
    box->ring[tail] = sample;
    box->count += 1u;
  } else {
    box->ring[box->head] = sample;
    box->head = (box->head + 1u) % SERENA_MAC_SCROLL_RING_CAP;
  }
}

static NSEvent *serena_handle_scroll_event(SerenaMacScrollBox *box, NSEvent *event) {
  if (!event) {
    return event;
  }
  NSWindow *eventWindow = [event window];
  if (!eventWindow) {
    return event;
  }
  os_unfair_lock_lock(&box->lock);
  int matches = (!box->uninstalled && SERENA_TO_VOID(eventWindow) == box->targetWindow);
  os_unfair_lock_unlock(&box->lock);
  if (!matches) {
    return event;
  }

  SerenaMacScrollSample sample = serena_extract_scroll_sample(event, eventWindow);

  SerenaMacScrollWakeFn localWakeFn = NULL;
  void *localWakeCtx = NULL;
  os_unfair_lock_lock(&box->lock);
  if (box->uninstalled || SERENA_TO_VOID(eventWindow) != box->targetWindow) {
    os_unfair_lock_unlock(&box->lock);
    return event;
  }
  serena_ring_push_locked(box, sample);
  localWakeFn = box->wakeFn;
  localWakeCtx = box->wakeContext;
  if (localWakeFn) {
    box->inFlightWake += 1;
  }
  os_unfair_lock_unlock(&box->lock);

  if (localWakeFn) {
    localWakeFn(localWakeCtx);
    os_unfair_lock_lock(&box->lock);
    box->inFlightWake -= 1;
    os_unfair_lock_unlock(&box->lock);
  }
  return nil;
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

    SerenaMacScrollBox *box = [[SerenaMacScrollBox alloc] init];
    if (!box) {
      return NULL;
    }
    box->lock = OS_UNFAIR_LOCK_INIT;
    box->targetWindow = ns_window;
    box->monitor = NULL;
    box->wakeFn = wake_fn;
    box->wakeContext = wake_context;
    box->head = 0u;
    box->count = 0u;
    box->uninstalled = 0;
    box->inFlightWake = 0;

    id mon = [NSEvent
        addLocalMonitorForEventsMatchingMask:NSEventMaskScrollWheel
                                     handler:^NSEvent *(NSEvent *event) {
                                       return serena_handle_scroll_event(box, event);
                                     }];
    if (!mon) {
      serena_drop_local(box);
      return NULL;
    }

    os_unfair_lock_lock(&box->lock);
    box->monitor = serena_retain_borrowed(mon);
    os_unfair_lock_unlock(&box->lock);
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
  os_unfair_lock_lock(&box->lock);
  if (box->uninstalled || box->count == 0u) {
    os_unfair_lock_unlock(&box->lock);
    return 0u;
  }
  size_t to_copy = box->count < max_samples ? box->count : max_samples;
  for (size_t i = 0u; i < to_copy; ++i) {
    out_samples[i] = box->ring[(box->head + i) % SERENA_MAC_SCROLL_RING_CAP];
  }
  box->head = (box->head + to_copy) % SERENA_MAC_SCROLL_RING_CAP;
  box->count -= to_copy;
  if (box->count == 0u) {
    box->head = 0u;
  }
  os_unfair_lock_unlock(&box->lock);
  return to_copy;
}

void serena_mac_scroll_uninstall(void *monitor_handle) {
  if (!monitor_handle) {
    return;
  }
  @autoreleasepool {
    SerenaMacScrollBox *box = (SerenaMacScrollBox *)SERENA_BRIDGE(monitor_handle);
    void *mon = NULL;

    os_unfair_lock_lock(&box->lock);
    if (box->uninstalled) {
      os_unfair_lock_unlock(&box->lock);
      return;
    }
    box->uninstalled = 1;
    box->targetWindow = NULL;
    box->wakeFn = NULL;
    box->wakeContext = NULL;
    box->head = 0u;
    box->count = 0u;
    mon = box->monitor;
    box->monitor = NULL;
    os_unfair_lock_unlock(&box->lock);

    if (mon) {
      [NSEvent removeMonitor:SERENA_BRIDGE(mon)];
      serena_release_handle(mon);
    }

    for (;;) {
      os_unfair_lock_lock(&box->lock);
      int pending = box->inFlightWake;
      os_unfair_lock_unlock(&box->lock);
      if (pending <= 0) {
        break;
      }
      sched_yield();
    }

    serena_release_handle(monitor_handle);
  }
}
