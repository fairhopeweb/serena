#include "include/cserena_mac_desktop.h"
#include "serena_mac_objc_internal.h"
#import <AppKit/AppKit.h>
#import <CoreFoundation/CoreFoundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <QuartzCore/QuartzCore.h>
#import <WebKit/WebKit.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
typedef struct SerenaMacWebViewMsg {
  char *name, *body; size_t name_len, body_len;
} SerenaMacWebViewMsg;
@interface SerenaMacWebViewBox : NSObject {
 @public
  pthread_mutex_t mutex; pthread_cond_t wakeIdleCond;
  int syncInit, activeWakeCallbacks; _Atomic int destroyed;
  SerenaMacWakeFn wakeFn; void *wakeCtx;
  SerenaMacWebViewMsg ring[SERENA_MAC_WEBVIEW_MSG_QUEUE_CAP]; size_t head, count;
  void *offscreenWindow, *containerView, *webView, *delegate, *handlerNames, *allowedHosts;
  uint8_t enforceAllowedHosts, cachedLoading, cachedCanGoBack, cachedCanGoForward;
  char *cachedURL, *cachedTitle, *lastError;
}
@end
static inline BOOL serena_wv_dead(SerenaMacWebViewBox *b) {
  return !b || atomic_load_explicit(&b->destroyed, memory_order_acquire) != 0;
}
static inline NSArray<NSString *> *serena_wv_list(void *p) {
  return p ? (NSArray<NSString *> *)SERENA_BRIDGE(p) : nil;
}
static inline void serena_wv_rel(void **p) { serena_release_handle(*p); *p = NULL; }
static char *serena_wv_dup(const char *s, size_t n) {
  char *o = s ? (char *)malloc(n + 1u) : NULL;
  if (o) { if (n > 0u) memcpy(o, s, n); o[n] = '\0'; } return o;
}
static char *serena_wv_dup_c(const char *s) { return s ? serena_wv_dup(s, strlen(s)) : NULL; }
static char *serena_wv_dup_ns(NSString *s) {
  NSData *d = s ? [s dataUsingEncoding:NSUTF8StringEncoding] : nil;
  return d ? serena_wv_dup((const char *)d.bytes, (size_t)d.length) : NULL;
}
static void serena_wv_drop_head(SerenaMacWebViewBox *b) {
  SerenaMacWebViewMsg *m = &b->ring[b->head];
  free(m->name); free(m->body); memset(m, 0, sizeof(*m));
  b->head = (b->head + 1u) % SERENA_MAC_WEBVIEW_MSG_QUEUE_CAP; b->count -= 1u;
}
@implementation SerenaMacWebViewBox
- (instancetype)init {
  if (!(self = [super init])) return nil;
  if (pthread_mutex_init(&self->mutex, NULL) != 0) { serena_drop_local(self); return nil; }
  if (pthread_cond_init(&self->wakeIdleCond, NULL) != 0) {
    pthread_mutex_destroy(&self->mutex); serena_drop_local(self); return nil;
  }
  atomic_init(&self->destroyed, 0); self->syncInit = 1; return self;
}
- (void)dealloc {
  if (self->syncInit) {
    pthread_mutex_lock(&self->mutex); while (self->count > 0u) serena_wv_drop_head(self);
    free(self->cachedURL); free(self->cachedTitle); free(self->lastError);
    pthread_mutex_unlock(&self->mutex);
    pthread_cond_destroy(&self->wakeIdleCond); pthread_mutex_destroy(&self->mutex);
  }
  serena_wv_rel(&self->webView); serena_wv_rel(&self->containerView);
  serena_wv_rel(&self->offscreenWindow); serena_wv_rel(&self->delegate);
  serena_wv_rel(&self->handlerNames); serena_wv_rel(&self->allowedHosts);
#if !__has_feature(objc_arc)
  [super dealloc];
#endif
}
@end
static NSString *serena_wv_norm_host(NSString *raw) {
  NSString *h = (raw && raw.length) ? [raw lowercaseString] : nil;
  if (h && [h hasPrefix:@"["] && [h hasSuffix:@"]"] && h.length > 2u) {
    h = [h substringWithRange:NSMakeRange(1u, h.length - 2u)];
  }
  if (!h || !h.length || [h hasPrefix:@"."] || [h hasSuffix:@"."] || [h containsString:@".."] ||
      [h containsString:@"\\"] || [h containsString:@"@"]) return nil;
  return h;
}
static BOOL serena_wv_url_ok(NSURL *u, SerenaMacWebViewBox *b, BOOL isMain, BOOL allowBlank) {
  NSString *sc = [u.scheme lowercaseString];
  if (!u || !sc) return NO;
  if ([sc isEqualToString:@"about"]) {
    NSString *abs = [[u absoluteString] lowercaseString];
    return isMain ? (allowBlank && [abs isEqualToString:@"about:blank"])
                  : ([abs isEqualToString:@"about:blank"] || [abs isEqualToString:@"about:srcdoc"]);
  }
  if ((![sc isEqualToString:@"http"] && ![sc isEqualToString:@"https"]) || u.user || u.password) {
    return NO;
  }
  NSString *abs = u.absoluteString ?: @""; NSRange sep = [abs rangeOfString:@"://"];
  if (sep.location == NSNotFound) return NO;
  NSString *rest = [abs substringFromIndex:(sep.location + 3u)];
  NSRange end = [rest rangeOfCharacterFromSet:
      [NSCharacterSet characterSetWithCharactersInString:@"/?#"]];
  NSString *auth = (end.location == NSNotFound) ? rest : [rest substringToIndex:end.location];
  NSString *lh = (!auth.length || [auth containsString:@"@"] || [auth containsString:@"\\"])
                     ? nil : serena_wv_norm_host(u.host);
  if (!lh) return NO;
  if (!isMain || !b || !b->enforceAllowedHosts) return YES;
  NSArray<NSString *> *al = serena_wv_list(b->allowedHosts);
  if (!al || !al.count) return NO;
  for (NSString *e in al) {
    if ([lh isEqualToString:e] || (![e containsString:@":"] && lh.length > e.length + 1u &&
        [lh hasSuffix:e] && [lh characterAtIndex:(lh.length - e.length - 1u)] == '.')) return YES;
  }
  return NO;
}
static void serena_wv_fire_wake(SerenaMacWebViewBox *b) {
  SerenaMacWakeFn wake = NULL; void *ctx = NULL;
  pthread_mutex_lock(&b->mutex);
  if (!serena_wv_dead(b) && b->wakeFn) {
    wake = b->wakeFn; ctx = b->wakeCtx; b->activeWakeCallbacks += 1;
  }
  pthread_mutex_unlock(&b->mutex);
  if (!wake) return;
  wake(ctx);
  pthread_mutex_lock(&b->mutex);
  if (--b->activeWakeCallbacks == 0) pthread_cond_broadcast(&b->wakeIdleCond);
  pthread_mutex_unlock(&b->mutex);
}
static void serena_wv_sync(
    SerenaMacWebViewBox *b, WKWebView *wv, NSString *err, BOOL setErr, BOOL notifyWake) {
  if (!b || !wv) return;
  uint8_t ld = [wv isLoading] ? 1u : 0u, bk = [wv canGoBack] ? 1u : 0u;
  uint8_t fw = [wv canGoForward] ? 1u : 0u;
  char *u = serena_wv_dup_ns([[wv URL] absoluteString]), *t = serena_wv_dup_ns([wv title] ?: @"");
  char *e = setErr ? serena_wv_dup_ns(err) : NULL;
  pthread_mutex_lock(&b->mutex);
  b->cachedLoading = ld; b->cachedCanGoBack = bk; b->cachedCanGoForward = fw;
  free(b->cachedURL); b->cachedURL = u; free(b->cachedTitle); b->cachedTitle = t;
  if (setErr) { free(b->lastError); b->lastError = e; }
  pthread_mutex_unlock(&b->mutex);
  if (notifyWake) serena_wv_fire_wake(b);
}
static void serena_wv_push_msg(
    SerenaMacWebViewBox *b, const char *nm, size_t nl, const char *bd, size_t bl) {
  if (!b || !nm || !nl || nl > SERENA_MAC_WEBVIEW_MSG_NAME_MAX_BYTES ||
      bl > SERENA_MAC_WEBVIEW_MSG_BODY_MAX_BYTES || memchr(nm, '\0', nl) ||
      (bl > 0u && (!bd || memchr(bd, '\0', bl)))) return;
  char *nc = serena_wv_dup(nm, nl), *bc = serena_wv_dup(bd ? bd : "", bl);
  if (!nc || !bc) { free(nc); free(bc); return; }
  uint8_t ok = 0u;
  pthread_mutex_lock(&b->mutex);
  if (!serena_wv_dead(b)) {
    if (b->count == SERENA_MAC_WEBVIEW_MSG_QUEUE_CAP) serena_wv_drop_head(b);
    b->ring[(b->head + b->count++) % SERENA_MAC_WEBVIEW_MSG_QUEUE_CAP] =
        (SerenaMacWebViewMsg){nc, bc, nl, bl};
    ok = 1u;
  }
  pthread_mutex_unlock(&b->mutex);
  if (!ok) { free(nc); free(bc); return; }
  serena_wv_fire_wake(b);
}
static NSString *serena_wv_body_str(id raw) {
  if ([raw isKindOfClass:[NSString class]]) return (NSString *)raw;
  if ([raw isKindOfClass:[NSNumber class]]) return [(NSNumber *)raw stringValue];
  if (raw && [NSJSONSerialization isValidJSONObject:raw]) {
    NSData *jd = [NSJSONSerialization dataWithJSONObject:raw options:0 error:nil];
    NSString *s = jd ? [[NSString alloc] initWithData:jd encoding:NSUTF8StringEncoding] : nil;
#if !__has_feature(objc_arc)
    return s ? [s autorelease] : @"";
#else
    return s ?: @"";
#endif
  }
  return (raw && ![raw isKindOfClass:[NSNull class]]) ? ([raw description] ?: @"") : @"";
}
@interface SerenaMacWebViewDelegate : NSObject <WKScriptMessageHandler, WKNavigationDelegate> {
 @public
  pthread_mutex_t proxyMutex; int mutexInit; void *boxWeak;
}
- (instancetype)initWithBox:(SerenaMacWebViewBox *)box; - (void)detach;
@end
@implementation SerenaMacWebViewDelegate
- (instancetype)initWithBox:(SerenaMacWebViewBox *)box {
  if (!(self = [super init])) return nil;
  if (pthread_mutex_init(&self->proxyMutex, NULL) != 0) { serena_drop_local(self); return nil; }
  self->mutexInit = 1; self->boxWeak = SERENA_TO_VOID(box); return self;
}
- (void)detach {
  if (!self->mutexInit) return;
  pthread_mutex_lock(&self->proxyMutex); self->boxWeak = NULL;
  pthread_mutex_unlock(&self->proxyMutex);
}
- (void *)retainBox {
  void *r = NULL; pthread_mutex_lock(&self->proxyMutex);
  if (self->boxWeak) r = serena_retain_borrowed(SERENA_BRIDGE(self->boxWeak));
  pthread_mutex_unlock(&self->proxyMutex); return r;
}
- (void)userContentController:(__unused WKUserContentController *)u
      didReceiveScriptMessage:(WKScriptMessage *)msg {
  @autoreleasepool {
    void *r = [self retainBox];
    if (!r) return;
    NSData *nd = [msg.name dataUsingEncoding:NSUTF8StringEncoding];
    NSData *bd = [serena_wv_body_str(msg.body) dataUsingEncoding:NSUTF8StringEncoding];
    if (nd && nd.length)
      serena_wv_push_msg((SerenaMacWebViewBox *)SERENA_BRIDGE(r), (const char *)nd.bytes,
          (size_t)nd.length, bd ? (const char *)bd.bytes : "", bd ? (size_t)bd.length : 0u);
    serena_release_handle(r);
  }
}
- (void)webView:(WKWebView *)wv decidePolicyForNavigationAction:(WKNavigationAction *)act
    decisionHandler:(void (^)(WKNavigationActionPolicy))handler {
  void *r = [self retainBox];
  if (!r) { handler(WKNavigationActionPolicyCancel); return; }
  SerenaMacWebViewBox *b = (SerenaMacWebViewBox *)SERENA_BRIDGE(r);
  BOOL isMain = (act.targetFrame == nil || act.targetFrame.isMainFrame);
  BOOL ok = serena_wv_url_ok(act.request.URL, b, isMain, YES);
  if (!ok)
    serena_wv_sync(b, wv, isMain ? @"Navigation blocked by host/scheme policy"
                                 : @"Subframe navigation blocked by scheme policy", YES, YES);
  serena_release_handle(r);
  handler(ok ? WKNavigationActionPolicyAllow : WKNavigationActionPolicyCancel);
}
- (void)syncNav:(WKWebView *)wv err:(NSError *)e setErr:(BOOL)se {
  void *r = [self retainBox]; if (!r) return;
  if (!e || e.code != NSURLErrorCancelled)
    serena_wv_sync((SerenaMacWebViewBox *)SERENA_BRIDGE(r), wv, e.localizedDescription, se, YES);
  serena_release_handle(r);
}
- (void)webView:(WKWebView *)w didStartProvisionalNavigation:(__unused WKNavigation *)n {
  [self syncNav:w err:nil setErr:YES]; }
- (void)webView:(WKWebView *)w
    didFinishNavigation:(__unused WKNavigation *)n { [self syncNav:w err:nil setErr:NO]; }
- (void)webView:(WKWebView *)w didFailNavigation:(__unused WKNavigation *)n
      withError:(NSError *)e { [self syncNav:w err:e setErr:YES]; }
- (void)webView:(WKWebView *)w didFailProvisionalNavigation:(__unused WKNavigation *)n
      withError:(NSError *)e { [self syncNav:w err:e setErr:YES]; }
- (void)dealloc {
  if (self->mutexInit) pthread_mutex_destroy(&self->proxyMutex);
#if !__has_feature(objc_arc)
  [super dealloc];
#endif
}
@end
static void *serena_wv_copy_list(const char *const *items, size_t n, BOOL isHosts) {
  NSMutableArray<NSString *> *arr =
      (items && n) ? [[NSMutableArray alloc] initWithCapacity:n] : nil;
  if (!arr) return NULL;
  for (size_t i = 0u, lim = n > 256u ? 256u : n; i < lim; ++i) {
    NSString *s = (items[i] && items[i][0]) ? [NSString stringWithUTF8String:items[i]] : nil;
    if (isHosts && s) {
      while ([s hasPrefix:@"."]) s = [s substringFromIndex:1u];
      s = serena_wv_norm_host(s);
    }
    if (s && s.length && ![arr containsObject:s]) [arr addObject:s];
  }
  return serena_take_owned(arr);
}
static void serena_wv_teardown_ui(SerenaMacWebViewBox *b) {
  if (!b) return;
  if (b->webView) {
    WKWebView *wv = (WKWebView *)SERENA_BRIDGE(b->webView);
    [wv stopLoading]; [wv setNavigationDelegate:nil];
    for (NSString *n in serena_wv_list(b->handlerNames))
      [wv.configuration.userContentController removeScriptMessageHandlerForName:n];
    [wv removeFromSuperview]; serena_wv_rel(&b->webView);
  }
  if (b->containerView) {
    NSView *cv = (NSView *)SERENA_BRIDGE(b->containerView); [cv removeFromSuperview];
    serena_wv_rel(&b->containerView);
  }
  if (b->offscreenWindow) {
    NSWindow *w = (NSWindow *)SERENA_BRIDGE(b->offscreenWindow);
    [w setContentView:nil]; [w close]; serena_wv_rel(&b->offscreenWindow);
  }
}
static WKWebView *serena_wv_live(SerenaMacWebViewHandle h, SerenaMacWebViewBox **outBox) {
  SerenaMacWebViewBox *b = (h && [NSThread isMainThread])
      ? (SerenaMacWebViewBox *)SERENA_BRIDGE(h) : nil;
  if (serena_wv_dead(b) || !b->webView) return nil;
  if (outBox) *outBox = b;
  return (WKWebView *)SERENA_BRIDGE(b->webView);
}
SerenaMacWebViewHandle serena_mac_webview_create(
    void *ns_window, const SerenaMacWebViewConfig *cfg) {
  if (![NSThread isMainThread]) return NULL;
  @autoreleasepool {
    (void)[NSApplication sharedApplication];
    NSWindow *off = nil; NSView *parent = nil;
    if (ns_window) {
      id o = SERENA_BRIDGE(ns_window);
      parent = [o isKindOfClass:[NSWindow class]] ? [(NSWindow *)o contentView] : nil;
    } else {
      off = [[NSWindow alloc] initWithContentRect:NSMakeRect(-10000.0, -10000.0, 320.0, 240.0)
          styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
      [off setReleasedWhenClosed:NO]; parent = [off contentView];
    }
    SerenaMacWebViewBox *b = parent ? [[SerenaMacWebViewBox alloc] init] : nil;
    if (!b) { if (off) { [off close]; serena_drop_local(off); } return NULL; }
    if (off) b->offscreenWindow = serena_take_owned(off);
    if (cfg) {
      b->wakeFn = cfg->wake_fn; b->wakeCtx = cfg->wake_ctx;
      b->enforceAllowedHosts = (cfg->enforce_allowed_hosts || cfg->allowed_host_count > 0u) ? 1 : 0;
      b->allowedHosts = serena_wv_copy_list(cfg->allowed_hosts, cfg->allowed_host_count, YES);
      b->handlerNames =
          serena_wv_copy_list(cfg->script_handler_names, cfg->script_handler_count, NO);
    }
    SerenaMacWebViewDelegate *del = [[SerenaMacWebViewDelegate alloc] initWithBox:b];
    WKWebViewConfiguration *wkCfg = [[WKWebViewConfiguration alloc] init];
    NSRect r = NSMakeRect(0.0, 0.0, 320.0, 240.0);
    NSView *cont = (del && wkCfg) ? [[NSView alloc] initWithFrame:r] : nil;
    if (!del || !wkCfg || !cont) {
      serena_drop_local(del); serena_drop_local(wkCfg); serena_drop_local(cont);
      serena_wv_teardown_ui(b); serena_drop_local(b); return NULL;
    }
    b->delegate = serena_take_owned(del);
    wkCfg.defaultWebpagePreferences.allowsContentJavaScript =
        (!cfg || cfg->javascript_enabled != 0u);
    for (NSString *n in serena_wv_list(b->handlerNames))
      [wkCfg.userContentController addScriptMessageHandler:del name:n];
    WKWebView *wv = [[WKWebView alloc] initWithFrame:r configuration:wkCfg];
    serena_drop_local(wkCfg);
    if (!wv) {
      serena_drop_local(cont); serena_wv_teardown_ui(b); serena_drop_local(b); return NULL;
    }
    [cont setWantsLayer:YES]; if ([cont layer]) [cont layer].masksToBounds = YES;
    if (cfg && cfg->custom_user_agent && cfg->custom_user_agent[0]) {
      NSString *ua = [NSString stringWithUTF8String:cfg->custom_user_agent];
      if (ua) [wv setCustomUserAgent:ua];
    }
    [wv setNavigationDelegate:del]; [cont addSubview:wv]; [parent addSubview:cont];
    b->containerView = serena_take_owned(cont); b->webView = serena_take_owned(wv);
    return serena_take_owned(b);
  }
}
uint8_t serena_mac_webview_update_placement(
    SerenaMacWebViewHandle handle, const SerenaMacWebViewPlacement *p) {
  if (!p || !isfinite(p->x) || !isfinite(p->y) || !isfinite(p->width) || !isfinite(p->height) ||
      !isfinite(p->clip_x) || !isfinite(p->clip_y) || !isfinite(p->clip_width) ||
      !isfinite(p->clip_height) || !isfinite(p->corner_radius) || !isfinite(p->opacity)) return 0u;
  @autoreleasepool {
    SerenaMacWebViewBox *b = nil; WKWebView *wv = serena_wv_live(handle, &b);
    NSView *cont = (wv && b->containerView) ? (NSView *)SERENA_BRIDGE(b->containerView) : nil;
    NSView *parent = cont ? [cont superview] : nil;
    if (!parent) return 0u;
    CGFloat w = fmax((CGFloat)p->width, 0.0), h = fmax((CGFloat)p->height, 0.0);
    CGFloat cw = fmax((CGFloat)p->clip_width, 0.0), ch = fmax((CGFloat)p->clip_height, 0.0);
    CGFloat cr = fmax((CGFloat)p->corner_radius, 0.0);
    CGFloat op = fmin(fmax((CGFloat)p->opacity, 0.0), 1.0);
    BOOL hid = p->is_hidden || cw <= 0.0 || ch <= 0.0 || w <= 0.0 || h <= 0.0 || op <= 0.0;
    if (b->offscreenWindow && w > 0.0 && h > 0.0) {
      CGFloat nw = fmin(fmax(fmax((CGFloat)p->x + w, (CGFloat)p->clip_x + cw), 1.0), 4096.0);
      CGFloat nh = fmin(fmax(fmax((CGFloat)p->y + h, (CGFloat)p->clip_y + ch), 1.0), 4096.0);
      [(NSWindow *)SERENA_BRIDGE(b->offscreenWindow) setContentSize:NSMakeSize(nw, nh)];
    }
    CGFloat cy = [parent isFlipped] ? (CGFloat)p->clip_y
                                    : ([parent bounds].size.height - (CGFloat)p->clip_y - ch);
    CGFloat dx = (CGFloat)p->x - (CGFloat)p->clip_x, dy = (CGFloat)p->y - (CGFloat)p->clip_y;
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    [cont setFrame:NSMakeRect((CGFloat)p->clip_x, cy, cw, ch)];
    [wv setFrame:NSMakeRect(dx, [cont isFlipped] ? dy : (ch - dy - h), w, h)];
    [cont setAlphaValue:op]; [cont setHidden:hid];
    if ([cont layer]) { [cont layer].masksToBounds = YES; [cont layer].cornerRadius = cr; }
    [CATransaction commit]; return 1u;
  }
}
static void serena_wv_mark_loading(SerenaMacWebViewBox *b, const char *url) {
  pthread_mutex_lock(&b->mutex); b->cachedLoading = 1u;
  if (url) { free(b->cachedURL); b->cachedURL = serena_wv_dup_c(url); }
  free(b->lastError); b->lastError = NULL; pthread_mutex_unlock(&b->mutex);
}
uint8_t serena_mac_webview_load_url(SerenaMacWebViewHandle h, const char *url) {
  if (!url || !url[0]) return 0u;
  @autoreleasepool {
    SerenaMacWebViewBox *b = nil; WKWebView *wv = serena_wv_live(h, &b);
    NSURL *u = wv ? [NSURL URLWithString:[NSString stringWithUTF8String:url] ?: @""] : nil;
    if (!wv || !serena_wv_url_ok(u, b, YES, YES)) return 0u;
    [wv loadRequest:[NSURLRequest requestWithURL:u]]; serena_wv_mark_loading(b, url); return 1u;
  }
}
uint8_t serena_mac_webview_load_html(
    SerenaMacWebViewHandle h, const char *utf8_html, const char *utf8_base_url) {
  if (!utf8_html) return 0u;
  @autoreleasepool {
    SerenaMacWebViewBox *b = nil; WKWebView *wv = serena_wv_live(h, &b);
    NSString *html = wv ? [NSString stringWithUTF8String:utf8_html] : nil;
    if (!html) return 0u;
    NSURL *base = nil;
    if (utf8_base_url && utf8_base_url[0]) {
      base = [NSURL URLWithString:[NSString stringWithUTF8String:utf8_base_url] ?: @""];
      if (!serena_wv_url_ok(base, b, YES, NO)) return 0u;
    }
    [wv loadHTMLString:html baseURL:base]; serena_wv_mark_loading(b, NULL); return 1u;
  }
}
static uint8_t serena_wv_nav(SerenaMacWebViewHandle h, int cmd) {
  @autoreleasepool {
    WKWebView *wv = serena_wv_live(h, NULL);
    if (!wv || (cmd == 0 && ![wv canGoBack]) || (cmd == 1 && ![wv canGoForward])) return 0u;
    if (cmd == 0) [wv goBack]; else if (cmd == 1) [wv goForward]; else [wv reload];
    return 1u;
  }
}
uint8_t serena_mac_webview_go_back(SerenaMacWebViewHandle h) { return serena_wv_nav(h, 0); }
uint8_t serena_mac_webview_go_forward(SerenaMacWebViewHandle h) { return serena_wv_nav(h, 1); }
uint8_t serena_mac_webview_reload(SerenaMacWebViewHandle h) { return serena_wv_nav(h, 2); }
uint8_t serena_mac_webview_evaluate_js(SerenaMacWebViewHandle h, const char *utf8_script) {
  if (!utf8_script || !utf8_script[0]) return 0u;
  @autoreleasepool {
    WKWebView *wv = serena_wv_live(h, NULL);
    NSString *sc = wv ? [NSString stringWithUTF8String:utf8_script] : nil;
    if (!sc) return 0u;
    [wv evaluateJavaScript:sc completionHandler:nil]; return 1u;
  }
}
uint8_t serena_mac_webview_poll_message(
    SerenaMacWebViewHandle h, char *name_out, size_t name_cap, size_t *name_len,
    char *body_out, size_t body_cap, size_t *body_len) {
  if (name_len) *name_len = 0u; if (body_len) *body_len = 0u;
  if (!h) return 0u;
  SerenaMacWebViewBox *b = (SerenaMacWebViewBox *)SERENA_BRIDGE(h);
  pthread_mutex_lock(&b->mutex); uint8_t ok = 0u;
  if (b->count > 0u) {
    SerenaMacWebViewMsg *m = &b->ring[b->head];
    if (name_len) *name_len = m->name_len; if (body_len) *body_len = m->body_len;
    if (name_out && body_out && name_cap > m->name_len && body_cap > m->body_len) {
      memcpy(name_out, m->name, m->name_len + 1u); memcpy(body_out, m->body, m->body_len + 1u);
      serena_wv_drop_head(b); ok = 1u;
    }
  }
  pthread_mutex_unlock(&b->mutex); return ok;
}
static uint32_t serena_wv_cap_dim(uint32_t v) {
  return (v && v <= SERENA_MAC_WEBVIEW_SNAPSHOT_MAX_DIM) ? v : SERENA_MAC_WEBVIEW_SNAPSHOT_MAX_DIM;
}
static uint8_t serena_wv_rasterize(
    NSImage *img, uint32_t max_w, uint32_t max_h, SerenaMacWebViewSnapshot *out) {
  CGImageRef cg = [img CGImageForProposedRect:NULL context:nil hints:nil];
  size_t sw = cg ? CGImageGetWidth(cg) : 0u, sh = cg ? CGImageGetHeight(cg) : 0u;
  if (!sw || !sh) return 0u;
  uint32_t cW = serena_wv_cap_dim(max_w), cH = serena_wv_cap_dim(max_h);
  double sc = fmin(fmin((double)cW / (double)sw, (double)cH / (double)sh), 1.0);
  uint32_t dw = (uint32_t)fmin((double)cW, fmax(1.0, llround((double)sw * sc)));
  uint32_t dh = (uint32_t)fmin((double)cH, fmax(1.0, llround((double)sh * sc)));
  size_t px = (size_t)dw * (size_t)dh;
  if (!px || px > (SERENA_MAC_WEBVIEW_SNAPSHOT_MAX_BYTES / 4u)) return 0u;
  uint8_t *rgba = (uint8_t *)calloc(px * 4u, 1u);
  CGColorSpaceRef cs = rgba ? CGColorSpaceCreateWithName(kCGColorSpaceSRGB) : NULL;
  if (rgba && !cs) cs = CGColorSpaceCreateDeviceRGB();
  CGBitmapInfo bi = (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big;
  CGContextRef ctx = cs ? CGBitmapContextCreate(rgba, dw, dh, 8u, (size_t)dw * 4u, cs, bi) : NULL;
  if (cs) CGColorSpaceRelease(cs);
  if (!ctx) { free(rgba); return 0u; }
  CGContextDrawImage(ctx, CGRectMake(0.0, 0.0, (CGFloat)dw, (CGFloat)dh), cg);
  CGContextRelease(ctx);
  for (size_t i = 0u; i < px; ++i) {
    uint8_t *p = rgba + i * 4u, a = p[3];
    if (!a || a == 255u) continue;
    for (int c = 0; c < 3; ++c) {
      uint32_t v = ((uint32_t)p[c] * 255u + (a >> 1u)) / a;
      p[c] = (uint8_t)(v > 255u ? 255u : v);
    }
  }
  *out = (SerenaMacWebViewSnapshot){dw, dh, rgba, px * 4u}; return 1u;
}
static void serena_wv_start_snap(SerenaMacWebViewBox *b, uint32_t max_w, void (^done)(NSImage *)) {
  WKWebView *wv = (!serena_wv_dead(b) && b->webView) ? (WKWebView *)SERENA_BRIDGE(b->webView) : nil;
  NSRect r = wv ? [wv bounds] : NSZeroRect;
  WKSnapshotConfiguration *cfg =
      (r.size.width >= 1.0 && r.size.height >= 1.0) ? [[WKSnapshotConfiguration alloc] init] : nil;
  if (!cfg) { done(nil); return; }
  cfg.rect = r; if (max_w > 0u && r.size.width > (CGFloat)max_w) cfg.snapshotWidth = @(max_w);
  [wv takeSnapshotWithConfiguration:cfg completionHandler:^(NSImage *i, NSError *e) {
    (void)e; done(i);
  }]; serena_drop_local(cfg);
}
uint8_t serena_mac_webview_capture_snapshot_rgba(
    SerenaMacWebViewHandle h, uint32_t max_w, uint32_t max_h, uint32_t timeout_ms,
    SerenaMacWebViewSnapshot *out_snapshot) {
  if (!out_snapshot) return 0u; memset(out_snapshot, 0, sizeof(*out_snapshot)); if (!h) return 0u;
  @autoreleasepool {
    uint32_t ms = timeout_ms ? (timeout_ms > 15000u ? 15000u : timeout_ms) : 2000u;
    NSDate *dl = [NSDate dateWithTimeIntervalSinceNow:(double)ms / 1000.0];
    __block BOOL done = NO, timedOut = NO; __block void *retImg = NULL; void *taken = NULL;
    if ([NSThread isMainThread]) {
      serena_wv_start_snap((SerenaMacWebViewBox *)SERENA_BRIDGE(h), max_w, ^(NSImage *img) {
        if (!timedOut && img) retImg = serena_retain_borrowed(img); done = YES;
      });
      while (!done && [dl timeIntervalSinceNow] > 0.0) {
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
      }
      if (!done) timedOut = YES; taken = retImg;
    } else if (CFRunLoopGetMain()) {
      NSCondition *cond = [[NSCondition alloc] init];
      void *retBox = serena_retain_borrowed(SERENA_BRIDGE(h));
      CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{ @autoreleasepool {
        serena_wv_start_snap((SerenaMacWebViewBox *)SERENA_BRIDGE(retBox), max_w, ^(NSImage *i) {
          [cond lock]; if (!timedOut && i) retImg = serena_retain_borrowed(i);
          done = YES; [cond signal]; [cond unlock];
        });
        serena_release_handle(retBox);
      }});
      CFRunLoopWakeUp(CFRunLoopGetMain());
      [cond lock]; while (!done && [cond waitUntilDate:dl]) {}
      if (!done) timedOut = YES; taken = retImg; retImg = NULL;
      [cond unlock]; serena_drop_local(cond);
    }
    if (!taken) return 0u;
    uint8_t ok = serena_wv_rasterize((NSImage *)SERENA_BRIDGE(taken), max_w, max_h, out_snapshot);
    serena_release_handle(taken); return ok;
  }
}
void serena_mac_webview_free_snapshot(SerenaMacWebViewSnapshot *s) {
  if (s) { free(s->rgba); memset(s, 0, sizeof(*s)); }
}
void serena_mac_webview_free_string(char *s) { free(s); }
void serena_mac_webview_free_state(SerenaMacWebViewState *s) {
  if (s) { free(s->current_url); free(s->title); free(s->last_error); memset(s, 0, sizeof(*s)); }
}
uint8_t serena_mac_webview_get_state(SerenaMacWebViewHandle h, SerenaMacWebViewState *out) {
  if (!out) return 0u; memset(out, 0, sizeof(*out)); if (!h) return 0u;
  @autoreleasepool {
    SerenaMacWebViewBox *b = (SerenaMacWebViewBox *)SERENA_BRIDGE(h);
    if ([NSThread isMainThread] && !serena_wv_dead(b) && b->webView)
      serena_wv_sync(b, (WKWebView *)SERENA_BRIDGE(b->webView), nil, NO, NO);
    pthread_mutex_lock(&b->mutex);
    out->is_loading = b->cachedLoading; out->can_go_back = b->cachedCanGoBack;
    out->can_go_forward = b->cachedCanGoForward;
    out->current_url = serena_wv_dup_c(b->cachedURL); out->title = serena_wv_dup_c(b->cachedTitle);
    out->last_error = serena_wv_dup_c(b->lastError); pthread_mutex_unlock(&b->mutex); return 1u;
  }
}
void serena_mac_webview_destroy(SerenaMacWebViewHandle h) {
  if (!h) return;
  @autoreleasepool {
    SerenaMacWebViewBox *b = (SerenaMacWebViewBox *)SERENA_BRIDGE(h);
    if (b->delegate) [(SerenaMacWebViewDelegate *)SERENA_BRIDGE(b->delegate) detach];
    pthread_mutex_lock(&b->mutex);
    atomic_store_explicit(&b->destroyed, 1, memory_order_release);
    b->wakeFn = NULL; b->wakeCtx = NULL;
    while (b->activeWakeCallbacks > 0) pthread_cond_wait(&b->wakeIdleCond, &b->mutex);
    while (b->count > 0u) serena_wv_drop_head(b); b->head = 0u; pthread_mutex_unlock(&b->mutex);
    if ([NSThread isMainThread]) { serena_wv_teardown_ui(b); serena_release_handle(h); return; }
    CFRunLoopRef rl = CFRunLoopGetMain();
    if (!rl) { serena_release_handle(h); return; }
    void *ret = h;
    CFRunLoopPerformBlock(rl, kCFRunLoopCommonModes, ^{ @autoreleasepool {
      serena_wv_teardown_ui((SerenaMacWebViewBox *)SERENA_BRIDGE(ret)); serena_release_handle(ret);
    }});
    CFRunLoopWakeUp(rl);
  }
}
