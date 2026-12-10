#include "include/cserena_mac_desktop.h"
#include "serena_mac_objc_internal.h"

#import <AppKit/AppKit.h>
#import <Security/Security.h>
#import <UserNotifications/UserNotifications.h>
#include <ctype.h>
#include <math.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

#define SERENA_NOTIFY_RING_CAP 128u
#define SERENA_NOTIFY_CATEGORY_CAP 64u
#define SERENA_KEYCHAIN_MAX_SECRET_LEN (1024u * 1024u)

/* MARK: - Shared Helpers */

static NSString *serena_str(const char *cstr) {
  return (cstr && cstr[0] != '\0') ? [NSString stringWithUTF8String:cstr] : nil;
}

static NSWindow *serena_validate_shell_window(void *ns_window) {
  if (!ns_window || ![NSThread isMainThread]) return nil;
  id obj = SERENA_BRIDGE(ns_window);
  return [obj isKindOfClass:[NSWindow class]] ? (NSWindow *)obj : nil;
}

static void serena_secure_wipe(void *ptr, size_t len) {
  if (!ptr || len == 0u) return;
  volatile uint8_t *b = (volatile uint8_t *)ptr;
  for (size_t i = 0u; i < len; ++i) b[i] = 0u;
  __asm__ volatile("" : : "r"(ptr) : "memory");
}

static BOOL serena_prefix_ci(const char *s, const char *p) {
  for (; *p != '\0'; ++s, ++p) {
    if (*s == '\0' || tolower((unsigned char)*s) != tolower((unsigned char)*p)) return NO;
  }
  return YES;
}

uint8_t serena_mac_workspace_validate_external_url(const char *url) {
  if (!url || url[0] == '\0') return 0u;
  for (const unsigned char *p = (const unsigned char *)url; *p != '\0'; ++p) {
    if (*p <= 0x20u || *p == 0x7Fu) return 0u;
    if (p[0] == 0xC2u && p[1] >= 0x80u && p[1] <= 0x9Fu) return 0u;
  }
  BOOL ok = serena_prefix_ci(url, "https://") || serena_prefix_ci(url, "http://")
      || serena_prefix_ci(url, "mailto:");
  return ok ? 1u : 0u;
}

/* MARK: - OS File & Text Drag-Out (NSDraggingSession) */

@interface SerenaMacDragSource : NSObject <NSDraggingSource>
@end

@implementation SerenaMacDragSource
- (NSDragOperation)draggingSession:(__unused NSDraggingSession *)session
    sourceOperationMaskForDraggingContext:(__unused NSDraggingContext)context {
  return NSDragOperationCopy | NSDragOperationLink | NSDragOperationGeneric;
}
@end

static SerenaMacDragSource *serena_shared_drag_source(void) {
  static SerenaMacDragSource *shared = nil;
  @synchronized([SerenaMacDragSource class]) {
    if (!shared) shared = [[SerenaMacDragSource alloc] init];
  }
  return shared;
}

static NSEvent *serena_drag_event(NSWindow *win, NSPoint winPt) {
  NSEvent *cur = [NSApp currentEvent];
  if (cur && [cur window] == win
      && ([cur type] == NSEventTypeLeftMouseDown || [cur type] == NSEventTypeLeftMouseDragged)) {
    return cur;
  }
  NSTimeInterval ts = [[NSProcessInfo processInfo] systemUptime];
  return [NSEvent mouseEventWithType:NSEventTypeLeftMouseDragged location:winPt modifierFlags:0
      timestamp:ts windowNumber:[win windowNumber] context:nil eventNumber:0 clickCount:1
      pressure:1.0f];
}

static uint8_t serena_begin_drag(NSWindow *win, float x, float y, NSArray *items) {
  NSView *cv = [win contentView];
  if (!cv || items.count == 0u) return 0u;
  CGFloat viewY = [cv isFlipped] ? (CGFloat)y : ([cv bounds].size.height - (CGFloat)y);
  NSEvent *ev = serena_drag_event(win, [cv convertPoint:NSMakePoint(x, viewY) toView:nil]);
  if (!ev) return 0u;
  id src = serena_shared_drag_source();
  return [cv beginDraggingSessionWithItems:items event:ev source:src] != nil ? 1u : 0u;
}

uint8_t serena_mac_drag_out_files(
    void *ns_window, float x, float y, const char *const *paths, size_t count
) {
  if (!paths || count == 0u || !isfinite(x) || !isfinite(y)) return 0u;
  NSWindow *win = serena_validate_shell_window(ns_window);
  if (!win) return 0u;
  @autoreleasepool {
    NSView *cv = [win contentView];
    if (!cv) return 0u;
    CGFloat viewY = [cv isFlipped] ? (CGFloat)y : ([cv bounds].size.height - (CGFloat)y);
    NSMutableArray<NSDraggingItem *> *items = [NSMutableArray arrayWithCapacity:count];
    for (size_t i = 0u; i < count; ++i) {
      NSString *pStr = serena_str(paths[i]);
      NSURL *url = pStr ? [NSURL fileURLWithPath:pStr] : nil;
      if (!url) continue;
      NSDraggingItem *item = [[NSDraggingItem alloc] initWithPasteboardWriter:url];
      [item setDraggingFrame:NSMakeRect(x, viewY, 32.0, 32.0)
                    contents:[[NSWorkspace sharedWorkspace] iconForFile:pStr]];
      [items addObject:item];
      serena_drop_local(item);
    }
    return serena_begin_drag(win, x, y, items);
  }
}

uint8_t serena_mac_drag_out_text(void *ns_window, float x, float y, const char *utf8_text) {
  if (!utf8_text || utf8_text[0] == '\0' || !isfinite(x) || !isfinite(y)) return 0u;
  NSWindow *win = serena_validate_shell_window(ns_window);
  if (!win) return 0u;
  @autoreleasepool {
    NSView *cv = [win contentView];
    NSString *text = cv ? serena_str(utf8_text) : nil;
    if (!text) return 0u;
    CGFloat viewY = [cv isFlipped] ? (CGFloat)y : ([cv bounds].size.height - (CGFloat)y);
    NSDraggingItem *item = [[NSDraggingItem alloc] initWithPasteboardWriter:text];
    [item setDraggingFrame:NSMakeRect(x, viewY, 120.0, 24.0) contents:nil];
    uint8_t ok = serena_begin_drag(win, x, y, @[ item ]);
    serena_drop_local(item);
    return ok;
  }
}

/* MARK: - OS Notifications (UNUserNotificationCenter w/ Bundle Guard & Bounded Categories) */

uint8_t serena_mac_notify_is_bundled(void) {
  @autoreleasepool {
    NSBundle *b = [NSBundle mainBundle];
    NSString *bid = [b bundleIdentifier];
    NSString *path = [b bundlePath];
    return (bid && bid.length > 0u && path && [path hasSuffix:@".app"]) ? 1u : 0u;
  }
}

@interface SerenaMacNotifyState : NSObject <UNUserNotificationCenterDelegate> {
 @public
  pthread_mutex_t mutex;
  pthread_cond_t wakeIdleCond;
  int mutexInitialized;
  int condInitialized;
  int activeWakeCallbacks;
  SerenaMacDesktopWakeFn wakeFn;
  void *wakeContext;
  SerenaMacNotificationResponse ring[SERENA_NOTIFY_RING_CAP];
  size_t head;
  size_t count;
  int destroyed;
  int attachedDelegate;
  void *categories;
  void *categoryOrder;
}
@end

static void serena_notify_push(SerenaMacNotifyState *st, SerenaMacNotificationResponse ev) {
  if (!st) return;
  SerenaMacDesktopWakeFn wake = NULL;
  void *wakeCtx = NULL;
  pthread_mutex_lock(&st->mutex);
  if (!st->destroyed) {
    if (st->count == SERENA_NOTIFY_RING_CAP) {
      st->head = (st->head + 1u) % SERENA_NOTIFY_RING_CAP;
      st->count -= 1u;
    }
    st->ring[(st->head + st->count) % SERENA_NOTIFY_RING_CAP] = ev;
    st->count += 1u;
    wake = st->wakeFn;
    wakeCtx = st->wakeContext;
    if (wake) st->activeWakeCallbacks += 1;
  }
  pthread_mutex_unlock(&st->mutex);
  if (!wake) return;
  wake(wakeCtx);
  pthread_mutex_lock(&st->mutex);
  st->activeWakeCallbacks -= 1;
  if (st->activeWakeCallbacks == 0) pthread_cond_broadcast(&st->wakeIdleCond);
  pthread_mutex_unlock(&st->mutex);
}

@implementation SerenaMacNotifyState
- (instancetype)init {
  if (!(self = [super init])) return nil;
  if (pthread_mutex_init(&self->mutex, NULL) != 0) { serena_drop_local(self); return nil; }
  self->mutexInitialized = 1;
  if (pthread_cond_init(&self->wakeIdleCond, NULL) != 0) { serena_drop_local(self); return nil; }
  self->condInitialized = 1;
  self->categories = serena_take_owned([[NSMutableDictionary alloc] init]);
  self->categoryOrder = serena_take_owned([[NSMutableArray alloc] init]);
  if (!self->categories || !self->categoryOrder) { serena_drop_local(self); return nil; }
  return self;
}

- (void)userNotificationCenter:(__unused UNUserNotificationCenter *)center
       willPresentNotification:(__unused UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler {
  completionHandler(UNNotificationPresentationOptionBanner
      | UNNotificationPresentationOptionList | UNNotificationPresentationOptionSound);
}

- (void)userNotificationCenter:(__unused UNUserNotificationCenter *)center
    didReceiveNotificationResponse:(UNNotificationResponse *)response
             withCompletionHandler:(void (^)(void))completionHandler {
  SerenaMacNotificationResponse ev;
  memset(&ev, 0, sizeof(ev));
  const char *nid = [[[[response notification] request] identifier] UTF8String];
  const char *aid = [[response actionIdentifier] UTF8String];
  if (nid) strncpy(ev.notification_id, nid, sizeof(ev.notification_id) - 1u);
  if (aid) strncpy(ev.action_id, aid, sizeof(ev.action_id) - 1u);
  if ([response isKindOfClass:[UNTextInputNotificationResponse class]]) {
    const char *txt = [[(UNTextInputNotificationResponse *)response userText] UTF8String];
    ev.has_user_text = 1u;
    if (txt) strncpy(ev.user_text, txt, sizeof(ev.user_text) - 1u);
  }
  serena_notify_push(self, ev);
  completionHandler();
}

- (void)dealloc {
  if (self->categories) serena_release_handle(self->categories);
  if (self->categoryOrder) serena_release_handle(self->categoryOrder);
  if (self->condInitialized) pthread_cond_destroy(&self->wakeIdleCond);
  if (self->mutexInitialized) pthread_mutex_destroy(&self->mutex);
  self->categories = NULL;
  self->categoryOrder = NULL;
  self->condInitialized = 0;
  self->mutexInitialized = 0;
#if !__has_feature(objc_arc)
  [super dealloc];
#endif
}
@end

void *serena_mac_notify_create(SerenaMacDesktopWakeFn wake_fn, void *wake_context) {
  @autoreleasepool {
    SerenaMacNotifyState *st = [[SerenaMacNotifyState alloc] init];
    if (!st) return NULL;
    st->wakeFn = wake_fn;
    st->wakeContext = wake_context;
    if (serena_mac_notify_is_bundled() != 0u) {
      [[UNUserNotificationCenter currentNotificationCenter] setDelegate:st];
      st->attachedDelegate = 1;
    }
    return serena_take_owned(st);
  }
}

static NSSet<UNNotificationCategory *> *serena_notify_upsert_category(
    SerenaMacNotifyState *st, NSString *catID,
    const SerenaMacNotificationAction *actions, size_t count
) {
  NSMutableArray<UNNotificationAction *> *list = [NSMutableArray arrayWithCapacity:count];
  for (size_t i = 0u; i < count; ++i) {
    NSString *aid = serena_str(actions[i].id);
    NSString *title = serena_str(actions[i].title);
    if (!aid || !title) continue;
    UNNotificationActionOptions opt = UNNotificationActionOptionNone;
    UNNotificationAction *act = nil;
    if (actions[i].is_text_input != 0u) {
      NSString *btn = serena_str(actions[i].text_input_button_title) ?: @"Send";
      NSString *ph = serena_str(actions[i].text_input_placeholder) ?: @"";
      act = [UNTextInputNotificationAction actionWithIdentifier:aid
                                                          title:title
                                                        options:opt
                                           textInputButtonTitle:btn
                                           textInputPlaceholder:ph];
    } else {
      act = [UNNotificationAction actionWithIdentifier:aid title:title options:opt];
    }
    if (act) [list addObject:act];
  }
  UNNotificationCategory *cat = [UNNotificationCategory
      categoryWithIdentifier:catID actions:list intentIdentifiers:@[]
                     options:UNNotificationCategoryOptionCustomDismissAction];
  NSSet<UNNotificationCategory *> *snapshot = nil;
  pthread_mutex_lock(&st->mutex);
  if (!st->destroyed && st->categories && st->categoryOrder) {
    NSMutableDictionary *dict = (NSMutableDictionary *)SERENA_BRIDGE(st->categories);
    NSMutableArray *order = (NSMutableArray *)SERENA_BRIDGE(st->categoryOrder);
    if (!dict[catID]) {
      while (order.count >= SERENA_NOTIFY_CATEGORY_CAP) {
        [dict removeObjectForKey:order[0]];
        [order removeObjectAtIndex:0u];
      }
      [order addObject:catID];
    }
    dict[catID] = cat;
    snapshot = [NSSet setWithArray:[dict allValues]];
  }
  pthread_mutex_unlock(&st->mutex);
  return snapshot;
}

uint8_t serena_mac_notify_post(void *notify_handle, const SerenaMacNotificationSpec *spec) {
  if (serena_mac_notify_is_bundled() == 0u) return SERENA_MAC_NOTIFY_UNBUNDLED;
  if (!notify_handle || !spec) return SERENA_MAC_NOTIFY_INVALID_ARGS;
  @autoreleasepool {
    SerenaMacNotifyState *st = (SerenaMacNotifyState *)SERENA_BRIDGE(notify_handle);
    if (![st isKindOfClass:[SerenaMacNotifyState class]]) return SERENA_MAC_NOTIFY_INVALID_ARGS;
    NSString *reqID = serena_str(spec->id);
    NSString *title = serena_str(spec->title);
    if (!reqID || !title) return SERENA_MAC_NOTIFY_INVALID_ARGS;
    UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
    UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
    [content setTitle:title];
    NSString *sub = serena_str(spec->subtitle);
    if (sub) [content setSubtitle:sub];
    NSString *body = serena_str(spec->body);
    if (body) [content setBody:body];
    if (spec->actions && spec->action_count > 0u) {
      NSString *catID = serena_str(spec->category_id) ?: reqID;
      NSSet *allCats = serena_notify_upsert_category(st, catID, spec->actions, spec->action_count);
      if (allCats) [center setNotificationCategories:allCats];
      [content setCategoryIdentifier:catID];
    }
    UNNotificationRequest *req =
        [UNNotificationRequest requestWithIdentifier:reqID content:content trigger:nil];
    [center addNotificationRequest:req withCompletionHandler:nil];
    serena_drop_local(content);
    return SERENA_MAC_NOTIFY_OK;
  }
}

uint8_t serena_mac_notify_simulate_response(
    void *notify_handle, const char *notification_id, const char *action_id, const char *user_text
) {
  if (!notify_handle || !notification_id || !action_id) return 0u;
  SerenaMacNotifyState *st = (SerenaMacNotifyState *)SERENA_BRIDGE(notify_handle);
  if (![st isKindOfClass:[SerenaMacNotifyState class]]) return 0u;
  SerenaMacNotificationResponse ev;
  memset(&ev, 0, sizeof(ev));
  strncpy(ev.notification_id, notification_id, sizeof(ev.notification_id) - 1u);
  strncpy(ev.action_id, action_id, sizeof(ev.action_id) - 1u);
  if (user_text) {
    ev.has_user_text = 1u;
    strncpy(ev.user_text, user_text, sizeof(ev.user_text) - 1u);
  }
  serena_notify_push(st, ev);
  return 1u;
}

size_t serena_mac_notify_register_category_for_test(
    void *notify_handle, const SerenaMacNotificationSpec *spec
) {
  if (!notify_handle || !spec) return 0u;
  @autoreleasepool {
    SerenaMacNotifyState *st = (SerenaMacNotifyState *)SERENA_BRIDGE(notify_handle);
    if (![st isKindOfClass:[SerenaMacNotifyState class]]) return 0u;
    NSString *catID = serena_str(spec->category_id) ?: serena_str(spec->id);
    if (!catID) return 0u;
    NSSet *cats = serena_notify_upsert_category(st, catID, spec->actions, spec->action_count);
    return cats ? cats.count : 0u;
  }
}

size_t serena_mac_notify_drain(
    void *notify_handle, SerenaMacNotificationResponse *out_responses, size_t max_responses
) {
  if (!notify_handle || !out_responses || max_responses == 0u) return 0u;
  SerenaMacNotifyState *st = (SerenaMacNotifyState *)SERENA_BRIDGE(notify_handle);
  if (![st isKindOfClass:[SerenaMacNotifyState class]]) return 0u;
  size_t drained = 0u;
  pthread_mutex_lock(&st->mutex);
  while (drained < max_responses && st->count > 0u) {
    out_responses[drained++] = st->ring[st->head];
    st->head = (st->head + 1u) % SERENA_NOTIFY_RING_CAP;
    st->count -= 1u;
  }
  pthread_mutex_unlock(&st->mutex);
  return drained;
}

void serena_mac_notify_destroy(void *notify_handle) {
  if (!notify_handle) return;
  @autoreleasepool {
    SerenaMacNotifyState *st = (SerenaMacNotifyState *)SERENA_BRIDGE(notify_handle);
    if ([st isKindOfClass:[SerenaMacNotifyState class]]) {
      pthread_mutex_lock(&st->mutex);
      st->destroyed = 1;
      st->wakeFn = NULL;
      st->wakeContext = NULL;
      while (st->activeWakeCallbacks > 0) pthread_cond_wait(&st->wakeIdleCond, &st->mutex);
      int wasAttached = st->attachedDelegate;
      st->attachedDelegate = 0;
      pthread_mutex_unlock(&st->mutex);
      if (wasAttached && serena_mac_notify_is_bundled() != 0u) {
        UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
        if ([center delegate] == st) [center setDelegate:nil];
      }
    }
    serena_release_handle(notify_handle);
  }
}

/* MARK: - Window Frame Autosave, Native Fullscreen, & Workspace Launch */

uint8_t serena_mac_window_set_frame_autosave_name(void *ns_window, const char *name) {
  NSWindow *win = name ? serena_validate_shell_window(ns_window) : nil;
  if (!win) return 0u;
  @autoreleasepool {
    NSString *nsName = [NSString stringWithUTF8String:name];
    if (!nsName) return 0u;
    if (nsName.length == 0u) { [win setFrameAutosaveName:@""]; return 1u; }
    return [win setFrameAutosaveName:nsName] ? 1u : 0u;
  }
}

uint8_t serena_mac_window_toggle_fullscreen(void *ns_window) {
  NSWindow *win = serena_validate_shell_window(ns_window);
  if (!win) return 0u;
  @autoreleasepool { [win toggleFullScreen:nil]; return 1u; }
}

uint8_t serena_mac_window_is_fullscreen(void *ns_window) {
  NSWindow *win = serena_validate_shell_window(ns_window);
  return (win && (([win styleMask] & NSWindowStyleMaskFullScreen) != 0)) ? 1u : 0u;
}

uint8_t serena_mac_workspace_open_url(const char *url) {
  if (serena_mac_workspace_validate_external_url(url) == 0u) return 0u;
  @autoreleasepool {
    NSURL *u = [NSURL URLWithString:(serena_str(url) ?: @"")];
    return u && [[NSWorkspace sharedWorkspace] openURL:u] ? 1u : 0u;
  }
}

uint8_t serena_mac_workspace_open_path(const char *path) {
  @autoreleasepool {
    NSString *s = serena_str(path);
    NSURL *u = s ? [NSURL fileURLWithPath:s] : nil;
    return u && [[NSWorkspace sharedWorkspace] openURL:u] ? 1u : 0u;
  }
}

uint8_t serena_mac_workspace_reveal_path(const char *path) {
  @autoreleasepool {
    NSString *s = serena_str(path);
    NSURL *u = s ? [NSURL fileURLWithPath:s] : nil;
    if (!u) return 0u;
    [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[ u ]];
    return 1u;
  }
}

/* MARK: - OS Keychain (Security.framework Generic Password CRUD) */

static uint8_t serena_map_sec_status(OSStatus status) {
  if (status == errSecSuccess) return SERENA_MAC_KEYCHAIN_OK;
  if (status == errSecItemNotFound) return SERENA_MAC_KEYCHAIN_NOT_FOUND;
  if (status == errSecAuthFailed || status == errSecUserCanceled
      || status == errSecInteractionNotAllowed) return SERENA_MAC_KEYCHAIN_AUTH_FAILED;
  return SERENA_MAC_KEYCHAIN_ERROR;
}

static NSDictionary *serena_keychain_query(const char *service, const char *account) {
  NSString *svc = serena_str(service);
  NSString *acct = serena_str(account);
  if (!svc || !acct) return nil;
  return @{
    (__bridge id)kSecClass : (__bridge id)kSecClassGenericPassword,
    (__bridge id)kSecAttrService : svc,
    (__bridge id)kSecAttrAccount : acct
  };
}

uint8_t serena_mac_keychain_set(
    const char *service, const char *account, const uint8_t *secret_bytes, size_t secret_len
) {
  if ((secret_len > 0u && !secret_bytes) || secret_len > SERENA_KEYCHAIN_MAX_SECRET_LEN) {
    return SERENA_MAC_KEYCHAIN_INVALID_ARGS;
  }
  @autoreleasepool {
    NSDictionary *query = serena_keychain_query(service, account);
    if (!query) return SERENA_MAC_KEYCHAIN_INVALID_ARGS;
    NSMutableData *data = [NSMutableData dataWithLength:secret_len];
    void *dst = [data mutableBytes];
    if (secret_len > 0u && dst) memcpy(dst, secret_bytes, secret_len);
    NSMutableDictionary *addAttrs = [query mutableCopy];
    addAttrs[(__bridge id)kSecValueData] = data;
    OSStatus st = SecItemAdd((__bridge CFDictionaryRef)addAttrs, NULL);
    if (st == errSecDuplicateItem) {
      NSDictionary *upd = @{ (__bridge id)kSecValueData : data };
      st = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)upd);
    }
    serena_secure_wipe([data mutableBytes], [data length]);
    serena_drop_local(addAttrs);
    return serena_map_sec_status(st);
  }
}

uint8_t serena_mac_keychain_get(
    const char *service, const char *account, uint8_t **out_bytes, size_t *out_len
) {
  if (out_bytes) *out_bytes = NULL;
  if (out_len) *out_len = 0u;
  if (!out_bytes || !out_len) return SERENA_MAC_KEYCHAIN_INVALID_ARGS;
  @autoreleasepool {
    NSDictionary *base = serena_keychain_query(service, account);
    if (!base) return SERENA_MAC_KEYCHAIN_INVALID_ARGS;
    NSMutableDictionary *query = [base mutableCopy];
    query[(__bridge id)kSecReturnData] = @YES;
    query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    OSStatus st = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    serena_drop_local(query);
    if (st != errSecSuccess || !result || CFGetTypeID(result) != CFDataGetTypeID()) {
      if (result) CFRelease(result);
      return (st != errSecSuccess) ? serena_map_sec_status(st) : SERENA_MAC_KEYCHAIN_ERROR;
    }
    CFIndex len = CFDataGetLength((CFDataRef)result);
    uint8_t *copy = (len >= 0 && (size_t)len <= SERENA_KEYCHAIN_MAX_SECRET_LEN)
        ? (uint8_t *)malloc(len > 0 ? (size_t)len : 1u) : NULL;
    if (!copy) { CFRelease(result); return SERENA_MAC_KEYCHAIN_ERROR; }
    if (len > 0) memcpy(copy, CFDataGetBytePtr((CFDataRef)result), (size_t)len);
    CFRelease(result);
    *out_bytes = copy;
    *out_len = (size_t)len;
    return SERENA_MAC_KEYCHAIN_OK;
  }
}

uint8_t serena_mac_keychain_delete(const char *service, const char *account) {
  @autoreleasepool {
    NSDictionary *query = serena_keychain_query(service, account);
    return query ? serena_map_sec_status(SecItemDelete((__bridge CFDictionaryRef)query))
                 : SERENA_MAC_KEYCHAIN_INVALID_ARGS;
  }
}

void serena_mac_keychain_free_bytes(uint8_t *bytes, size_t len) {
  if (!bytes) return;
  serena_secure_wipe(bytes, len);
  free(bytes);
}
