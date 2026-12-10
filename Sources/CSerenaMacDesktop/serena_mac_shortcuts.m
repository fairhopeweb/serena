#include "include/cserena_mac_desktop.h"
#include "serena_mac_objc_internal.h"

#import <AppKit/AppKit.h>
#import <Carbon/Carbon.h>
#import <QuartzCore/QuartzCore.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

#define SERENA_SHORTCUT_RING_CAP 256u
#define SERENA_SHORTCUT_SIGNATURE 0x53524E41u /* 'SRNA' */

typedef struct SerenaHotKeyEntry {
  uint32_t shortcut_id;
  EventHotKeyRef ref;
} SerenaHotKeyEntry;

@interface SerenaMacShortcutsState : NSObject {
 @public
  pthread_mutex_t mutex;
  int mutexInitialized;
  SerenaMacDesktopWakeFn wakeFn;
  void *wakeContext;
  SerenaMacShortcutEvent ring[SERENA_SHORTCUT_RING_CAP];
  size_t head;
  size_t count;
  SerenaHotKeyEntry *entries;
  size_t entryCount;
  size_t entryCapacity;
  uint64_t lastModifierMask;
  int destroyed;
}
@end

@implementation SerenaMacShortcutsState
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

- (void)dealloc {
  if (self->entries) {
    free(self->entries);
    self->entries = NULL;
  }
  if (self->mutexInitialized) {
    pthread_mutex_destroy(&self->mutex);
    self->mutexInitialized = 0;
  }
#if !__has_feature(objc_arc)
  [super dealloc];
#endif
}
@end

@interface SerenaMacShortcutsBox : NSObject {
 @public
  void *state;
  EventHandlerRef carbonHandler;
  void *globalFlagsMonitor;
  void *localFlagsMonitor;
  void *localKeyMonitor;
}
@end

@implementation SerenaMacShortcutsBox
- (void)dealloc {
  if (self->state) {
    SerenaMacShortcutsState *st = (SerenaMacShortcutsState *)SERENA_BRIDGE(self->state);
    pthread_mutex_lock(&st->mutex);
    st->destroyed = 1;
    st->wakeFn = NULL;
    st->wakeContext = NULL;
    for (size_t i = 0; i < st->entryCount; ++i) {
      if (st->entries[i].ref) {
        UnregisterEventHotKey(st->entries[i].ref);
        st->entries[i].ref = NULL;
      }
    }
    st->entryCount = 0;
    pthread_mutex_unlock(&st->mutex);
    if (self->carbonHandler) {
      RemoveEventHandler(self->carbonHandler);
      self->carbonHandler = NULL;
    }
    if (self->globalFlagsMonitor) {
      [NSEvent removeMonitor:SERENA_BRIDGE(self->globalFlagsMonitor)];
      serena_release_handle(self->globalFlagsMonitor);
      self->globalFlagsMonitor = NULL;
    }
    if (self->localFlagsMonitor) {
      [NSEvent removeMonitor:SERENA_BRIDGE(self->localFlagsMonitor)];
      serena_release_handle(self->localFlagsMonitor);
      self->localFlagsMonitor = NULL;
    }
    if (self->localKeyMonitor) {
      [NSEvent removeMonitor:SERENA_BRIDGE(self->localKeyMonitor)];
      serena_release_handle(self->localKeyMonitor);
      self->localKeyMonitor = NULL;
    }
    serena_release_handle(self->state);
    self->state = NULL;
  }
#if !__has_feature(objc_arc)
  [super dealloc];
#endif
}
@end

static void serena_shortcuts_push_event(
    SerenaMacShortcutsState *st,
    SerenaMacShortcutEvent ev
) {
  if (!st) return;
  SerenaMacDesktopWakeFn wake = NULL;
  void *wakeCtx = NULL;
  pthread_mutex_lock(&st->mutex);
  if (!st->destroyed) {
    if (st->count == SERENA_SHORTCUT_RING_CAP) {
      st->head = (st->head + 1u) % SERENA_SHORTCUT_RING_CAP;
      st->count -= 1u;
    }
    size_t tail = (st->head + st->count) % SERENA_SHORTCUT_RING_CAP;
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

static uint8_t serena_map_modifier_side_keycode(unsigned short keyCode) {
  switch (keyCode) {
    case 56u: return 0u; /* leftShift */
    case 60u: return 1u; /* rightShift */
    case 59u: return 2u; /* leftControl */
    case 62u: return 3u; /* rightControl */
    case 58u: return 4u; /* leftAlt */
    case 61u: return 5u; /* rightAlt */
    case 55u: return 6u; /* leftMeta */
    case 54u: return 7u; /* rightMeta */
    case 63u: return 8u; /* function */
    default:  return 255u;
  }
}

enum {
  SERENA_NX_DEVICELCTLKEYMASK = 0x00000001u,
  SERENA_NX_DEVICELSHIFTKEYMASK = 0x00000002u,
  SERENA_NX_DEVICERSHIFTKEYMASK = 0x00000004u,
  SERENA_NX_DEVICELCMDKEYMASK = 0x00000008u,
  SERENA_NX_DEVICERCMDKEYMASK = 0x00000010u,
  SERENA_NX_DEVICELALTKEYMASK = 0x00000020u,
  SERENA_NX_DEVICERALTKEYMASK = 0x00000040u,
  SERENA_NX_DEVICERCTLKEYMASK = 0x00002000u
};

static uint8_t serena_eval_side_mask(
    uint64_t raw_flags,
    uint64_t side_mask,
    uint64_t pair_mask,
    uint64_t generic_mask
) {
  if ((raw_flags & pair_mask) != 0u) {
    return (raw_flags & side_mask) ? 1u : 0u;
  }
  return (raw_flags & generic_mask) ? 1u : 0u;
}

uint8_t serena_mac_shortcuts_eval_modifier_side_down(
    uint8_t side,
    uint64_t raw_modifier_flags
) {
  switch (side) {
    case 0u:
      return serena_eval_side_mask(
          raw_modifier_flags,
          SERENA_NX_DEVICELSHIFTKEYMASK,
          SERENA_NX_DEVICELSHIFTKEYMASK | SERENA_NX_DEVICERSHIFTKEYMASK,
          (uint64_t)NSEventModifierFlagShift
      );
    case 1u:
      return serena_eval_side_mask(
          raw_modifier_flags,
          SERENA_NX_DEVICERSHIFTKEYMASK,
          SERENA_NX_DEVICELSHIFTKEYMASK | SERENA_NX_DEVICERSHIFTKEYMASK,
          (uint64_t)NSEventModifierFlagShift
      );
    case 2u:
      return serena_eval_side_mask(
          raw_modifier_flags,
          SERENA_NX_DEVICELCTLKEYMASK,
          SERENA_NX_DEVICELCTLKEYMASK | SERENA_NX_DEVICERCTLKEYMASK,
          (uint64_t)NSEventModifierFlagControl
      );
    case 3u:
      return serena_eval_side_mask(
          raw_modifier_flags,
          SERENA_NX_DEVICERCTLKEYMASK,
          SERENA_NX_DEVICELCTLKEYMASK | SERENA_NX_DEVICERCTLKEYMASK,
          (uint64_t)NSEventModifierFlagControl
      );
    case 4u:
      return serena_eval_side_mask(
          raw_modifier_flags,
          SERENA_NX_DEVICELALTKEYMASK,
          SERENA_NX_DEVICELALTKEYMASK | SERENA_NX_DEVICERALTKEYMASK,
          (uint64_t)NSEventModifierFlagOption
      );
    case 5u:
      return serena_eval_side_mask(
          raw_modifier_flags,
          SERENA_NX_DEVICERALTKEYMASK,
          SERENA_NX_DEVICELALTKEYMASK | SERENA_NX_DEVICERALTKEYMASK,
          (uint64_t)NSEventModifierFlagOption
      );
    case 6u:
      return serena_eval_side_mask(
          raw_modifier_flags,
          SERENA_NX_DEVICELCMDKEYMASK,
          SERENA_NX_DEVICELCMDKEYMASK | SERENA_NX_DEVICERCMDKEYMASK,
          (uint64_t)NSEventModifierFlagCommand
      );
    case 7u:
      return serena_eval_side_mask(
          raw_modifier_flags,
          SERENA_NX_DEVICERCMDKEYMASK,
          SERENA_NX_DEVICELCMDKEYMASK | SERENA_NX_DEVICERCMDKEYMASK,
          (uint64_t)NSEventModifierFlagCommand
      );
    case 8u:
      return (raw_modifier_flags & (uint64_t)NSEventModifierFlagFunction) ? 1u : 0u;
    default:
      return 0u;
  }
}

static uint8_t serena_is_modifier_side_down(uint8_t side, NSEventModifierFlags flags) {
  return serena_mac_shortcuts_eval_modifier_side_down(side, (uint64_t)flags);
}

static OSStatus serena_carbon_hotkey_handler(
    EventHandlerCallRef __unused nextHandler,
    EventRef event,
    void *userData
) {
  if (!userData || !event) return eventNotHandledErr;
  SerenaMacShortcutsState *st = (SerenaMacShortcutsState *)SERENA_BRIDGE(userData);
  EventHotKeyID hotKeyID;
  memset(&hotKeyID, 0, sizeof(hotKeyID));
  OSStatus err = GetEventParameter(
      event,
      kEventParamDirectObject,
      typeEventHotKeyID,
      NULL,
      sizeof(hotKeyID),
      NULL,
      &hotKeyID
  );
  if (err != noErr || hotKeyID.signature != SERENA_SHORTCUT_SIGNATURE) {
    return eventNotHandledErr;
  }
  UInt32 eventKind = GetEventKind(event);
  SerenaMacShortcutEvent ev;
  memset(&ev, 0, sizeof(ev));
  ev.shortcut_id = (uint32_t)hotKeyID.id;
  ev.modifier_side = 255u;
  ev.timestamp = CACurrentMediaTime();
  if (eventKind == kEventHotKeyPressed) {
    ev.kind = SERENA_MAC_SHORTCUT_EVENT_CHORD_PRESSED;
    ev.is_pressed = 1u;
  } else if (eventKind == kEventHotKeyReleased) {
    ev.kind = SERENA_MAC_SHORTCUT_EVENT_CHORD_RELEASED;
    ev.is_pressed = 0u;
  } else {
    return eventNotHandledErr;
  }
  serena_shortcuts_push_event(st, ev);
  return noErr;
}

static void serena_handle_flags_changed(SerenaMacShortcutsState *st, NSEvent *event) {
  if (!st || !event) return;
  uint8_t side = serena_map_modifier_side_keycode([event keyCode]);
  if (side == 255u) return;
  SerenaMacShortcutEvent ev;
  memset(&ev, 0, sizeof(ev));
  ev.kind = SERENA_MAC_SHORTCUT_EVENT_MODIFIER_CHANGED;
  ev.modifier_side = side;
  ev.is_pressed = serena_is_modifier_side_down(side, [event modifierFlags]);
  ev.timestamp = CACurrentMediaTime();
  serena_shortcuts_push_event(st, ev);
}

void *serena_mac_shortcuts_create(
    SerenaMacDesktopWakeFn wake_fn,
    void *wake_context
) {
  if (![NSThread isMainThread]) return NULL;
  @autoreleasepool {
    SerenaMacShortcutsState *st = [[SerenaMacShortcutsState alloc] init];
    if (!st) return NULL;
    st->wakeFn = wake_fn;
    st->wakeContext = wake_context;

    SerenaMacShortcutsBox *box = [[SerenaMacShortcutsBox alloc] init];
    if (!box) {
      serena_drop_local(st);
      return NULL;
    }
    box->state = serena_take_owned(st);

    EventTypeSpec specs[2];
    specs[0].eventClass = kEventClassKeyboard;
    specs[0].eventKind = kEventHotKeyPressed;
    specs[1].eventClass = kEventClassKeyboard;
    specs[1].eventKind = kEventHotKeyReleased;
    InstallApplicationEventHandler(
        &serena_carbon_hotkey_handler,
        2,
        specs,
        box->state,
        &box->carbonHandler
    );

    id globalMon = [NSEvent addGlobalMonitorForEventsMatchingMask:NSEventMaskFlagsChanged
                                                          handler:^(NSEvent *event) {
      serena_handle_flags_changed(st, event);
    }];
    id localFlagsMon = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskFlagsChanged
                                                             handler:^NSEvent *(NSEvent *event) {
      serena_handle_flags_changed(st, event);
      return event;
    }];
    id localKeyMon = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown
                                                           handler:^NSEvent *(NSEvent *event) {
      SerenaMacShortcutEvent ev;
      memset(&ev, 0, sizeof(ev));
      ev.kind = SERENA_MAC_SHORTCUT_EVENT_OTHER_KEY_DOWN;
      ev.modifier_side = 255u;
      ev.is_pressed = 1u;
      ev.timestamp = CACurrentMediaTime();
      serena_shortcuts_push_event(st, ev);
      return event;
    }];
    box->globalFlagsMonitor = serena_retain_borrowed(globalMon);
    box->localFlagsMonitor = serena_retain_borrowed(localFlagsMon);
    box->localKeyMonitor = serena_retain_borrowed(localKeyMon);
    return serena_take_owned(box);
  }
}

uint8_t serena_mac_shortcuts_register_hotkey(
    void *center_handle,
    uint32_t shortcut_id,
    uint32_t carbon_keycode,
    uint32_t carbon_modifiers
) {
  if (!center_handle || ![NSThread isMainThread]) return 0u;
  @autoreleasepool {
    SerenaMacShortcutsBox *box = (SerenaMacShortcutsBox *)SERENA_BRIDGE(center_handle);
    if (![box isKindOfClass:[SerenaMacShortcutsBox class]] || !box->state) return 0u;
    SerenaMacShortcutsState *st = (SerenaMacShortcutsState *)SERENA_BRIDGE(box->state);

    EventHotKeyID hotKeyID;
    hotKeyID.signature = SERENA_SHORTCUT_SIGNATURE;
    hotKeyID.id = (UInt32)shortcut_id;
    EventHotKeyRef ref = NULL;
    OSStatus err = RegisterEventHotKey(
        (UInt32)carbon_keycode,
        (UInt32)carbon_modifiers,
        hotKeyID,
        GetApplicationEventTarget(),
        0,
        &ref
    );
    if (err != noErr || ref == NULL) {
      return 0u;
    }
    pthread_mutex_lock(&st->mutex);
    if (st->destroyed) {
      pthread_mutex_unlock(&st->mutex);
      UnregisterEventHotKey(ref);
      return 0u;
    }
    for (size_t i = 0; i < st->entryCount; ++i) {
      if (st->entries[i].shortcut_id == shortcut_id) {
        EventHotKeyRef old = st->entries[i].ref;
        st->entries[i].ref = ref;
        pthread_mutex_unlock(&st->mutex);
        if (old) UnregisterEventHotKey(old);
        return 1u;
      }
    }
    if (st->entryCount == st->entryCapacity) {
      size_t nextCap = st->entryCapacity ? st->entryCapacity * 2u : 8u;
      SerenaHotKeyEntry *grown =
          (SerenaHotKeyEntry *)realloc(st->entries, nextCap * sizeof(SerenaHotKeyEntry));
      if (!grown) {
        pthread_mutex_unlock(&st->mutex);
        UnregisterEventHotKey(ref);
        return 0u;
      }
      st->entries = grown;
      st->entryCapacity = nextCap;
    }
    st->entries[st->entryCount].shortcut_id = shortcut_id;
    st->entries[st->entryCount].ref = ref;
    st->entryCount += 1u;
    pthread_mutex_unlock(&st->mutex);
    return 1u;
  }
}

uint8_t serena_mac_shortcuts_unregister_hotkey(
    void *center_handle,
    uint32_t shortcut_id
) {
  if (!center_handle || ![NSThread isMainThread]) return 0u;
  @autoreleasepool {
    SerenaMacShortcutsBox *box = (SerenaMacShortcutsBox *)SERENA_BRIDGE(center_handle);
    if (![box isKindOfClass:[SerenaMacShortcutsBox class]] || !box->state) return 0u;
    SerenaMacShortcutsState *st = (SerenaMacShortcutsState *)SERENA_BRIDGE(box->state);
    EventHotKeyRef toRemove = NULL;
    pthread_mutex_lock(&st->mutex);
    for (size_t i = 0; i < st->entryCount; ++i) {
      if (st->entries[i].shortcut_id == shortcut_id) {
        toRemove = st->entries[i].ref;
        st->entries[i] = st->entries[st->entryCount - 1u];
        st->entryCount -= 1u;
        break;
      }
    }
    pthread_mutex_unlock(&st->mutex);
    if (toRemove) {
      UnregisterEventHotKey(toRemove);
      return 1u;
    }
    return 0u;
  }
}

uint8_t serena_mac_shortcuts_check_symbolic_conflict(
    uint32_t carbon_keycode,
    uint32_t carbon_modifiers
) {
  @autoreleasepool {
    CFArrayRef hotKeys = NULL;
    if (CopySymbolicHotKeys(&hotKeys) != noErr || hotKeys == NULL) {
      return 0u;
    }
    NSArray *list = (NSArray *)SERENA_BRIDGE(hotKeys);
    uint8_t found = 0u;
    for (id item in list) {
      if (![item isKindOfClass:[NSDictionary class]]) continue;
      NSDictionary *dict = (NSDictionary *)item;
      NSNumber *enabled = dict[(NSString *)SERENA_BRIDGE(kHISymbolicHotKeyEnabled)];
      if (![enabled boolValue]) continue;
      NSNumber *code = dict[(NSString *)SERENA_BRIDGE(kHISymbolicHotKeyCode)];
      NSNumber *mods = dict[(NSString *)SERENA_BRIDGE(kHISymbolicHotKeyModifiers)];
      if (!code || !mods) continue;
      uint32_t mask = (uint32_t)(cmdKey | optionKey | controlKey | shiftKey);
      if ([code unsignedIntValue] == carbon_keycode
          && ([mods unsignedIntValue] & mask) == (carbon_modifiers & mask)) {
        found = 1u;
        break;
      }
    }
    CFRelease(hotKeys);
    return found;
  }
}

size_t serena_mac_shortcuts_drain(
    void *center_handle,
    SerenaMacShortcutEvent *out_events,
    size_t max_events
) {
  if (!center_handle || !out_events || max_events == 0u) return 0u;
  SerenaMacShortcutsBox *box = (SerenaMacShortcutsBox *)SERENA_BRIDGE(center_handle);
  if (!box->state) return 0u;
  SerenaMacShortcutsState *st = (SerenaMacShortcutsState *)SERENA_BRIDGE(box->state);
  size_t drained = 0u;
  pthread_mutex_lock(&st->mutex);
  while (drained < max_events && st->count > 0u) {
    out_events[drained++] = st->ring[st->head];
    st->head = (st->head + 1u) % SERENA_SHORTCUT_RING_CAP;
    st->count -= 1u;
  }
  pthread_mutex_unlock(&st->mutex);
  return drained;
}

void serena_mac_shortcuts_destroy(void *center_handle) {
  if (!center_handle || ![NSThread isMainThread]) return;
  @autoreleasepool {
    serena_release_handle(center_handle);
  }
}
