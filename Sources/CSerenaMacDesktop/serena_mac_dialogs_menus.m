#include "include/cserena_mac_desktop.h"
#include "serena_mac_objc_internal.h"

#import <AppKit/AppKit.h>
#import <CoreFoundation/CoreFoundation.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <math.h>
#include <pthread.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define SERENA_MENU_RING_CAP 128u
#define SERENA_MENU_MAX_DEPTH 16u

/* MARK: - Shared Helpers */

static NSString *serena_nsstring_utf8(const char *cstr) {
  if (!cstr || cstr[0] == '\0') return nil;
  return [NSString stringWithUTF8String:cstr];
}

static NSWindow *serena_validate_menu_window(void *ns_window) {
  if (!ns_window || ![NSThread isMainThread]) return nil;
  id obj = SERENA_BRIDGE(ns_window);
  return [obj isKindOfClass:[NSWindow class]] ? (NSWindow *)obj : nil;
}

static NSArray<UTType *> *serena_build_uttypes(const char *const *exts, size_t count) {
  if (!exts || count == 0u) return nil;
  NSMutableArray<UTType *> *types = [NSMutableArray arrayWithCapacity:count];
  for (size_t i = 0u; i < count; ++i) {
    const char *raw = exts[i];
    if (!raw) continue;
    while (*raw == '.') ++raw;
    if (*raw == '\0') continue;
    NSString *ext = [NSString stringWithUTF8String:raw];
    if (!ext || ext.length == 0u) continue;
    UTType *ut = [UTType typeWithFilenameExtension:ext];
    if (ut) [types addObject:ut];
  }
  return types.count > 0u ? types : nil;
}

static void serena_configure_save_panel(
    NSSavePanel *panel, const SerenaMacFileDialogOptions *opts
) {
  if (!panel || !opts) return;
  NSString *title = serena_nsstring_utf8(opts->title);
  if (title) [panel setTitle:title];
  NSString *message = serena_nsstring_utf8(opts->message);
  if (message) [panel setMessage:message];
  NSString *prompt = serena_nsstring_utf8(opts->prompt);
  if (prompt) [panel setPrompt:prompt];
  NSString *dir = serena_nsstring_utf8(opts->default_directory);
  if (dir) [panel setDirectoryURL:[NSURL fileURLWithPath:dir isDirectory:YES]];
  NSString *filename = serena_nsstring_utf8(opts->default_filename);
  if (filename) [panel setNameFieldStringValue:filename];
  NSArray<UTType *> *types =
      serena_build_uttypes(opts->allowed_extensions, opts->allowed_extension_count);
  if (types) [panel setAllowedContentTypes:types];
}

static uint8_t serena_pack_urls(NSArray<NSURL *> *urls, SerenaMacFileDialogResult *out_result) {
  size_t totalBytes = 0u;
  size_t validCount = 0u;
  for (NSURL *url in urls) {
    const char *p = [[url path] UTF8String];
    if (!p || p[0] == '\0') continue;
    size_t len = strlen(p);
    if (totalBytes >= SIZE_MAX - 1u || len > (SIZE_MAX - totalBytes - 1u)) {
      out_result->error_code = SERENA_MAC_DIALOG_OOM;
      return 0u;
    }
    totalBytes += len + 1u;
    validCount += 1u;
  }
  if (validCount == 0u) {
    out_result->accepted = 1u;
    return 1u;
  }
  char *buf = (char *)malloc(totalBytes);
  if (!buf) {
    out_result->error_code = SERENA_MAC_DIALOG_OOM;
    return 0u;
  }
  size_t offset = 0u;
  for (NSURL *url in urls) {
    const char *p = [[url path] UTF8String];
    if (!p || p[0] == '\0') continue;
    size_t len = strlen(p);
    memcpy(buf + offset, p, len);
    buf[offset + len] = '\0';
    offset += len + 1u;
  }
  out_result->accepted = 1u;
  out_result->paths_nul_sep = buf;
  out_result->paths_byte_len = totalBytes;
  out_result->path_count = validCount;
  return 1u;
}

/* MARK: - File Dialogs (NSOpenPanel / NSSavePanel) */

uint8_t serena_mac_file_dialog_open(
    const SerenaMacFileDialogOptions *options, SerenaMacFileDialogResult *out_result
) {
  if (!out_result) return 0u;
  memset(out_result, 0, sizeof(*out_result));
  if (![NSThread isMainThread]) {
    out_result->error_code = SERENA_MAC_DIALOG_NOT_MAIN_THREAD;
    return 0u;
  }
  if (!options) {
    out_result->error_code = SERENA_MAC_DIALOG_INVALID_ARGS;
    return 0u;
  }
  @autoreleasepool {
    if (![NSApplication sharedApplication]) {
      out_result->error_code = SERENA_MAC_DIALOG_INVALID_ARGS;
      return 0u;
    }
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    if (!panel) {
      out_result->error_code = SERENA_MAC_DIALOG_OOM;
      return 0u;
    }
    serena_configure_save_panel(panel, options);
    BOOL chooseFiles = (options->can_choose_files != 0u);
    BOOL chooseDirs = (options->can_choose_directories != 0u);
    if (!chooseFiles && !chooseDirs) chooseFiles = YES;
    [panel setCanChooseFiles:chooseFiles];
    [panel setCanChooseDirectories:chooseDirs];
    [panel setAllowsMultipleSelection:(options->allows_multiple_selection != 0u)];
    if ([panel runModal] != NSModalResponseOK) {
      out_result->accepted = 0u;
      return 1u;
    }
    return serena_pack_urls([panel URLs], out_result);
  }
}

uint8_t serena_mac_file_dialog_save(
    const SerenaMacFileDialogOptions *options, SerenaMacFileDialogResult *out_result
) {
  if (!out_result) return 0u;
  memset(out_result, 0, sizeof(*out_result));
  if (![NSThread isMainThread]) {
    out_result->error_code = SERENA_MAC_DIALOG_NOT_MAIN_THREAD;
    return 0u;
  }
  if (!options) {
    out_result->error_code = SERENA_MAC_DIALOG_INVALID_ARGS;
    return 0u;
  }
  @autoreleasepool {
    if (![NSApplication sharedApplication]) {
      out_result->error_code = SERENA_MAC_DIALOG_INVALID_ARGS;
      return 0u;
    }
    NSSavePanel *panel = [NSSavePanel savePanel];
    if (!panel) {
      out_result->error_code = SERENA_MAC_DIALOG_OOM;
      return 0u;
    }
    serena_configure_save_panel(panel, options);
    [panel setCanCreateDirectories:YES];
    if ([panel runModal] != NSModalResponseOK) {
      out_result->accepted = 0u;
      return 1u;
    }
    NSURL *url = [panel URL];
    if (!url) {
      out_result->accepted = 0u;
      return 1u;
    }
    return serena_pack_urls(@[ url ], out_result);
  }
}

void serena_mac_file_dialog_free_result(SerenaMacFileDialogResult *result) {
  if (!result) return;
  if (result->paths_nul_sep) free(result->paths_nul_sep);
  memset(result, 0, sizeof(*result));
}

/* MARK: - Native Menu Bar & OS Context Menus */

@interface SerenaMacMenuState : NSObject {
 @public
  pthread_mutex_t mutex;
  pthread_cond_t wakeIdleCond;
  int mutexInitialized;
  int condInitialized;
  int activeWakeCallbacks;
  SerenaMacDesktopWakeFn wakeFn;
  void *wakeContext;
  SerenaMacMenuEvent ring[SERENA_MENU_RING_CAP];
  size_t head;
  size_t count;
  int destroyed;
}
- (void)handleMenuItem:(id)sender;
@end

static void serena_menu_push_event(SerenaMacMenuState *st, SerenaMacMenuEvent ev) {
  if (!st) return;
  SerenaMacDesktopWakeFn wake = NULL;
  void *wakeCtx = NULL;
  pthread_mutex_lock(&st->mutex);
  if (!st->destroyed) {
    if (st->count == SERENA_MENU_RING_CAP) {
      st->head = (st->head + 1u) % SERENA_MENU_RING_CAP;
      st->count -= 1u;
    }
    st->ring[(st->head + st->count) % SERENA_MENU_RING_CAP] = ev;
    st->count += 1u;
    wake = st->wakeFn;
    wakeCtx = st->wakeContext;
    if (wake) st->activeWakeCallbacks += 1;
  }
  pthread_mutex_unlock(&st->mutex);
  if (wake) {
    wake(wakeCtx);
    pthread_mutex_lock(&st->mutex);
    st->activeWakeCallbacks -= 1;
    if (st->activeWakeCallbacks == 0) pthread_cond_broadcast(&st->wakeIdleCond);
    pthread_mutex_unlock(&st->mutex);
  }
}

static void serena_menu_state_quiesce(SerenaMacMenuState *st) {
  if (!st) return;
  pthread_mutex_lock(&st->mutex);
  st->destroyed = 1;
  st->wakeFn = NULL;
  st->wakeContext = NULL;
  while (st->activeWakeCallbacks > 0) {
    pthread_cond_wait(&st->wakeIdleCond, &st->mutex);
  }
  pthread_mutex_unlock(&st->mutex);
}

@implementation SerenaMacMenuState
- (instancetype)init {
  self = [super init];
  if (!self) return nil;
  if (pthread_mutex_init(&self->mutex, NULL) != 0) {
    serena_drop_local(self);
    return nil;
  }
  self->mutexInitialized = 1;
  if (pthread_cond_init(&self->wakeIdleCond, NULL) != 0) {
    serena_drop_local(self);
    return nil;
  }
  self->condInitialized = 1;
  return self;
}

- (void)handleMenuItem:(id)sender {
  if (![sender isKindOfClass:[NSMenuItem class]]) return;
  id rep = [(NSMenuItem *)sender representedObject];
  if (![rep isKindOfClass:[NSString class]]) return;
  const char *utf8 = [(NSString *)rep UTF8String];
  if (!utf8 || utf8[0] == '\0') return;
  SerenaMacMenuEvent ev;
  memset(&ev, 0, sizeof(ev));
  strncpy(ev.item_id, utf8, sizeof(ev.item_id) - 1u);
  ev.item_id[sizeof(ev.item_id) - 1u] = '\0';
  serena_menu_push_event(self, ev);
}

- (void)dealloc {
  if (self->condInitialized) {
    pthread_cond_destroy(&self->wakeIdleCond);
    self->condInitialized = 0;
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

static void serena_menu_detach_targets(NSMenu *menu, unsigned int depth) {
  if (!menu || depth > SERENA_MENU_MAX_DEPTH) return;
  for (NSMenuItem *item in [menu itemArray]) {
    [item setTarget:nil];
    [item setAction:NULL];
    if ([item submenu]) serena_menu_detach_targets([item submenu], depth + 1u);
  }
}

@interface SerenaMacMenuBox : NSObject {
 @public
  void *state;
  void *activeMainMenu;
}
@end

@implementation SerenaMacMenuBox
- (void)dealloc {
  void *stateHandle = self->state;
  self->state = NULL;
  void *menuHandle = self->activeMainMenu;
  self->activeMainMenu = NULL;
  if (stateHandle) {
    serena_menu_state_quiesce((SerenaMacMenuState *)SERENA_BRIDGE(stateHandle));
  }
  if (menuHandle) {
    if ([NSThread isMainThread]) {
      NSMenu *menu = (NSMenu *)SERENA_BRIDGE(menuHandle);
      serena_menu_detach_targets(menu, 0u);
      if ([NSApp mainMenu] == menu) [NSApp setMainMenu:nil];
      serena_release_handle(menuHandle);
      if (stateHandle) serena_release_handle(stateHandle);
    } else {
      CFRunLoopRef mainRL = CFRunLoopGetMain();
      CFRunLoopPerformBlock(mainRL, kCFRunLoopCommonModes, ^{
        @autoreleasepool {
          NSMenu *menu = (NSMenu *)SERENA_BRIDGE(menuHandle);
          serena_menu_detach_targets(menu, 0u);
          if ([NSApp mainMenu] == menu) [NSApp setMainMenu:nil];
          serena_release_handle(menuHandle);
          if (stateHandle) serena_release_handle(stateHandle);
        }
      });
      CFRunLoopWakeUp(mainRL);
    }
  } else if (stateHandle) {
    serena_release_handle(stateHandle);
  }
#if !__has_feature(objc_arc)
  [super dealloc];
#endif
}
@end

static NSEventModifierFlags serena_menu_modifier_flags(uint32_t mask) {
  NSEventModifierFlags flags = 0;
  if (mask & SERENA_MAC_MENU_MOD_SHIFT) flags |= NSEventModifierFlagShift;
  if (mask & SERENA_MAC_MENU_MOD_CONTROL) flags |= NSEventModifierFlagControl;
  if (mask & SERENA_MAC_MENU_MOD_OPTION) flags |= NSEventModifierFlagOption;
  if (mask & SERENA_MAC_MENU_MOD_COMMAND) flags |= NSEventModifierFlagCommand;
  return flags;
}

static NSMenuItem *serena_make_menu_item(
    const SerenaMacMenuNode *node, SerenaMacMenuState *state, BOOL forceSubmenu
) {
  if (node->is_separator != 0u) return [NSMenuItem separatorItem];
  NSString *title = serena_nsstring_utf8(node->title) ?: @"";
  NSString *keyEq = serena_nsstring_utf8(node->key_equivalent) ?: @"";
  NSMenuItem *mi = [[NSMenuItem alloc] initWithTitle:title
                                              action:@selector(handleMenuItem:)
                                       keyEquivalent:keyEq];
  [mi setTarget:state];
  [mi setEnabled:(node->is_enabled != 0u)];
  [mi setState:(node->is_checked != 0u ? NSControlStateValueOn : NSControlStateValueOff)];
  if (keyEq.length > 0u) {
    [mi setKeyEquivalentModifierMask:serena_menu_modifier_flags(node->modifier_mask)];
  }
  NSString *itemID = serena_nsstring_utf8(node->id);
  if (itemID) [mi setRepresentedObject:itemID];
  if (forceSubmenu) {
    NSMenu *sub = [[NSMenu alloc] initWithTitle:title];
    [sub setAutoenablesItems:NO];
    [mi setSubmenu:sub];
    [mi setAction:NULL];
    [mi setTarget:nil];
    serena_drop_local(sub);
  }
  return mi;
}

static NSMenu *serena_build_menu_hierarchy(
    const SerenaMacMenuNode *nodes, size_t count, SerenaMacMenuState *state, BOOL isMainMenu
) {
  NSMenu *root = [[NSMenu alloc] initWithTitle:@""];
  [root setAutoenablesItems:NO];
  if (!nodes || count == 0u) return root;
  NSMutableArray<NSMenuItem *> *created = [NSMutableArray arrayWithCapacity:count];
  for (size_t i = 0u; i < count; ++i) {
    const SerenaMacMenuNode *node = &nodes[i];
    BOOL isTopLevel = (node->parent_index < 0);
    NSMenuItem *mi = serena_make_menu_item(node, state, isMainMenu && isTopLevel);
    [created addObject:mi];
    if (isTopLevel || (size_t)node->parent_index >= i) {
      [root addItem:mi];
    } else {
      NSMenuItem *parentItem = created[(NSUInteger)node->parent_index];
      if ([parentItem isSeparatorItem]) {
        [root addItem:mi];
      } else {
        NSMenu *sub = [parentItem submenu];
        if (!sub) {
          sub = [[NSMenu alloc] initWithTitle:[parentItem title]];
          [sub setAutoenablesItems:NO];
          [parentItem setSubmenu:sub];
          [parentItem setAction:NULL];
          [parentItem setTarget:nil];
          serena_drop_local(sub);
        }
        [sub addItem:mi];
      }
    }
    if (node->is_separator == 0u) serena_drop_local(mi);
  }
  return root;
}

static BOOL serena_perform_item_recursive(NSMenu *menu, NSString *targetID, unsigned int depth) {
  if (!menu || depth > SERENA_MENU_MAX_DEPTH) return NO;
  NSArray<NSMenuItem *> *items = [menu itemArray];
  for (NSUInteger i = 0u; i < items.count; ++i) {
    NSMenuItem *item = items[i];
    id rep = [item representedObject];
    if ([rep isKindOfClass:[NSString class]] && [(NSString *)rep isEqualToString:targetID]) {
      if (![item isEnabled] || [item action] == NULL) return NO;
      [menu performActionForItemAtIndex:(NSInteger)i];
      return YES;
    }
    if ([item submenu] && serena_perform_item_recursive([item submenu], targetID, depth + 1u)) {
      return YES;
    }
  }
  return NO;
}

void *serena_mac_menu_create(SerenaMacDesktopWakeFn wake_fn, void *wake_context) {
  @autoreleasepool {
    SerenaMacMenuState *st = [[SerenaMacMenuState alloc] init];
    if (!st) return NULL;
    st->wakeFn = wake_fn;
    st->wakeContext = wake_context;
    SerenaMacMenuBox *box = [[SerenaMacMenuBox alloc] init];
    if (!box) {
      serena_drop_local(st);
      return NULL;
    }
    box->state = serena_take_owned(st);
    return serena_take_owned(box);
  }
}

uint8_t serena_mac_menu_set_main_menu(
    void *menu_handle, const SerenaMacMenuNode *nodes, size_t count
) {
  if (!menu_handle || ![NSThread isMainThread]) return 0u;
  @autoreleasepool {
    if (![NSApplication sharedApplication]) return 0u;
    SerenaMacMenuBox *box = (SerenaMacMenuBox *)SERENA_BRIDGE(menu_handle);
    if (![box isKindOfClass:[SerenaMacMenuBox class]] || !box->state) return 0u;
    SerenaMacMenuState *st = (SerenaMacMenuState *)SERENA_BRIDGE(box->state);
    if (box->activeMainMenu) {
      serena_menu_detach_targets((NSMenu *)SERENA_BRIDGE(box->activeMainMenu), 0u);
      serena_release_handle(box->activeMainMenu);
      box->activeMainMenu = NULL;
    }
    if (!nodes || count == 0u) {
      [NSApp setMainMenu:nil];
      return 1u;
    }
    NSMenu *menu = serena_build_menu_hierarchy(nodes, count, st, YES);
    [NSApp setMainMenu:menu];
    box->activeMainMenu = serena_take_owned(menu);
    return 1u;
  }
}

uint8_t serena_mac_menu_popup_context(
    void *menu_handle, void *ns_window, float x, float y,
    const SerenaMacMenuNode *nodes, size_t count
) {
  if (!menu_handle || !nodes || count == 0u || !isfinite(x) || !isfinite(y)) return 0u;
  NSWindow *win = serena_validate_menu_window(ns_window);
  if (!win) return 0u;
  @autoreleasepool {
    SerenaMacMenuBox *box = (SerenaMacMenuBox *)SERENA_BRIDGE(menu_handle);
    if (![box isKindOfClass:[SerenaMacMenuBox class]] || !box->state) return 0u;
    NSView *cv = [win contentView];
    if (!cv) return 0u;
    SerenaMacMenuState *st = (SerenaMacMenuState *)SERENA_BRIDGE(box->state);
    NSMenu *menu = serena_build_menu_hierarchy(nodes, count, st, NO);
    NSRect bounds = [cv bounds];
    CGFloat nsY = [cv isFlipped] ? (CGFloat)y : (bounds.size.height - (CGFloat)y);
    BOOL shown = [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(x, nsY) inView:cv];
    serena_menu_detach_targets(menu, 0u);
    serena_drop_local(menu);
    return shown ? 1u : 0u;
  }
}

uint8_t serena_mac_menu_perform_item(void *menu_handle, const char *item_id) {
  if (!menu_handle || !item_id || item_id[0] == '\0' || ![NSThread isMainThread]) return 0u;
  @autoreleasepool {
    SerenaMacMenuBox *box = (SerenaMacMenuBox *)SERENA_BRIDGE(menu_handle);
    if (![box isKindOfClass:[SerenaMacMenuBox class]] || !box->activeMainMenu) return 0u;
    NSString *targetID = serena_nsstring_utf8(item_id);
    if (!targetID) return 0u;
    NSMenu *menu = (NSMenu *)SERENA_BRIDGE(box->activeMainMenu);
    return serena_perform_item_recursive(menu, targetID, 0u) ? 1u : 0u;
  }
}

uint8_t serena_mac_menu_simulate_item(void *menu_handle, const char *item_id) {
  if (!menu_handle || !item_id || item_id[0] == '\0') return 0u;
  SerenaMacMenuBox *box = (SerenaMacMenuBox *)SERENA_BRIDGE(menu_handle);
  if (![box isKindOfClass:[SerenaMacMenuBox class]] || !box->state) return 0u;
  SerenaMacMenuEvent ev;
  memset(&ev, 0, sizeof(ev));
  strncpy(ev.item_id, item_id, sizeof(ev.item_id) - 1u);
  ev.item_id[sizeof(ev.item_id) - 1u] = '\0';
  serena_menu_push_event((SerenaMacMenuState *)SERENA_BRIDGE(box->state), ev);
  return 1u;
}

size_t serena_mac_menu_drain(
    void *menu_handle, SerenaMacMenuEvent *out_events, size_t max_events
) {
  if (!menu_handle || !out_events || max_events == 0u) return 0u;
  SerenaMacMenuBox *box = (SerenaMacMenuBox *)SERENA_BRIDGE(menu_handle);
  if (![box isKindOfClass:[SerenaMacMenuBox class]] || !box->state) return 0u;
  SerenaMacMenuState *st = (SerenaMacMenuState *)SERENA_BRIDGE(box->state);
  size_t drained = 0u;
  pthread_mutex_lock(&st->mutex);
  while (drained < max_events && st->count > 0u) {
    out_events[drained] = st->ring[st->head];
    st->head = (st->head + 1u) % SERENA_MENU_RING_CAP;
    st->count -= 1u;
    drained += 1u;
  }
  pthread_mutex_unlock(&st->mutex);
  return drained;
}

void serena_mac_menu_destroy(void *menu_handle) {
  if (!menu_handle) return;
  @autoreleasepool {
    serena_release_handle(menu_handle);
  }
}
