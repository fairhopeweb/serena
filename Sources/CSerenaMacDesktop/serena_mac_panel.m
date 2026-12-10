#include "include/cserena_mac_desktop.h"
#include "serena_mac_objc_internal.h"

#import <AppKit/AppKit.h>
#import <CoreFoundation/CoreFoundation.h>
#import <QuartzCore/QuartzCore.h>
#include <math.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

static NSUserInterfaceItemIdentifier const kSerenaBackdropViewID =
    @"com.serena.behindWindowMaterial";
static NSUserInterfaceItemIdentifier const kSerenaMetalHostViewID =
    @"com.serena.metalHostView";

@interface SerenaMacOverlayPanel : NSPanel {
 @public
  BOOL serenaCanBecomeKey;
}
@end

@implementation SerenaMacOverlayPanel
- (BOOL)canBecomeKeyWindow { return self->serenaCanBecomeKey; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

@interface SerenaMacMetalHostView : NSView
@end

@implementation SerenaMacMetalHostView
- (CALayer *)makeBackingLayer { return [CAMetalLayer layer]; }
@end

@interface SerenaMacInputRegionState : NSObject {
 @public
  pthread_mutex_t mutex;
  int mutexInitialized;
#if __has_feature(objc_arc)
  __weak NSWindow *targetWindow;
#else
  NSWindow *targetWindow;
#endif
  SerenaMacRect *rects;
  size_t rectCount;
  uint8_t passThroughDefault;
  int stopped;
}
- (void)handleWindowWillClose:(NSNotification *)note;
@end

@implementation SerenaMacInputRegionState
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
- (void)handleWindowWillClose:(NSNotification *)note {
  pthread_mutex_lock(&self->mutex);
  if ([note object] == self->targetWindow) {
    self->targetWindow = nil;
    self->stopped = 1;
  }
  pthread_mutex_unlock(&self->mutex);
}
- (void)dealloc {
  [[NSNotificationCenter defaultCenter] removeObserver:self];
  if (self->rects) { free(self->rects); self->rects = NULL; }
  if (self->mutexInitialized) { pthread_mutex_destroy(&self->mutex); self->mutexInitialized = 0; }
#if !__has_feature(objc_arc)
  [super dealloc];
#endif
}
@end

@interface SerenaMacInputRegionMonitorBox : NSObject {
 @public
  void *state;
  void *localMonitor;
  void *globalMonitor;
}
@end

@implementation SerenaMacInputRegionMonitorBox
- (void)dealloc {
  if (self->state) {
    SerenaMacInputRegionState *st = (SerenaMacInputRegionState *)SERENA_BRIDGE(self->state);
    [[NSNotificationCenter defaultCenter] removeObserver:st];
    pthread_mutex_lock(&st->mutex);
    st->stopped = 1;
    st->targetWindow = nil;
    pthread_mutex_unlock(&st->mutex);
    if (self->localMonitor) {
      [NSEvent removeMonitor:SERENA_BRIDGE(self->localMonitor)];
      serena_release_handle(self->localMonitor);
      self->localMonitor = NULL;
    }
    if (self->globalMonitor) {
      [NSEvent removeMonitor:SERENA_BRIDGE(self->globalMonitor)];
      serena_release_handle(self->globalMonitor);
      self->globalMonitor = NULL;
    }
    serena_release_handle(self->state);
    self->state = NULL;
  }
#if !__has_feature(objc_arc)
  [super dealloc];
#endif
}
@end

static NSWindow *serena_validate_window(void *ns_window) {
  if (!ns_window || ![NSThread isMainThread]) return nil;
  id obj = SERENA_BRIDGE(ns_window);
  return [obj isKindOfClass:[NSWindow class]] ? (NSWindow *)obj : nil;
}

static NSWindowLevel serena_map_window_level(uint8_t level) {
  switch (level) {
    case SERENA_MAC_LEVEL_FLOATING: return NSFloatingWindowLevel;
    case SERENA_MAC_LEVEL_STATUS: return NSStatusWindowLevel;
    case SERENA_MAC_LEVEL_OVERLAY: return (NSWindowLevel)27;
    default: return NSNormalWindowLevel;
  }
}

static CGFloat serena_primary_screen_height(void) {
  NSArray<NSScreen *> *screens = [NSScreen screens];
  if (screens.count > 0) return screens[0].frame.size.height;
  NSScreen *mainScreen = [NSScreen mainScreen];
  return mainScreen ? mainScreen.frame.size.height : 0.0;
}

static NSView *serena_find_subview_by_id(NSView *parent, NSUserInterfaceItemIdentifier ident) {
  for (NSView *sub in [parent subviews]) {
    if ([[sub identifier] isEqualToString:ident]) return sub;
  }
  return nil;
}

static NSView *serena_find_metal_subview(NSView *parent) {
  NSView *byID = serena_find_subview_by_id(parent, kSerenaMetalHostViewID);
  if (byID) return byID;
  for (NSView *sub in [parent subviews]) {
    if ([[sub layer] isKindOfClass:[CAMetalLayer class]]) return sub;
  }
  return nil;
}

static BOOL serena_point_inside_regions(SerenaMacInputRegionState *st, NSWindow *win) {
  NSPoint screenPt = [NSEvent mouseLocation];
  NSRect winFrame = [win frame];
  if (!NSPointInRect(screenPt, winFrame)) return NO;
  NSView *cv = [win contentView];
  NSRect bounds = cv ? [cv bounds] : [win contentRectForFrameRect:winFrame];
  NSPoint winPt = [win convertPointFromScreen:screenPt];
  NSPoint local = cv ? [cv convertPoint:winPt fromView:nil] : winPt;
  float topY = (cv && [cv isFlipped])
      ? (float)local.y : (float)(bounds.size.height - local.y);
  float lx = (float)local.x;
  for (size_t i = 0; i < st->rectCount; ++i) {
    SerenaMacRect r = st->rects[i];
    if (lx >= r.x && lx < (r.x + r.width) && topY >= r.y && topY < (r.y + r.height)) return YES;
  }
  return NO;
}

static void serena_sync_input_region_hit_test(SerenaMacInputRegionState *st) {
  if (!st || ![NSThread isMainThread]) return;
  pthread_mutex_lock(&st->mutex);
  NSWindow *win = (!st->stopped) ? st->targetWindow : nil;
  if (!win) { pthread_mutex_unlock(&st->mutex); return; }
  BOOL shouldIgnore = (st->rectCount == 0)
      ? (st->passThroughDefault != 0) : !serena_point_inside_regions(st, win);
  pthread_mutex_unlock(&st->mutex);
  if ([win ignoresMouseEvents] != shouldIgnore) [win setIgnoresMouseEvents:shouldIgnore];
}

static NSVisualEffectMaterial serena_map_effect_material(uint8_t material) {
  switch (material) {
    case SERENA_MAC_MATERIAL_SIDEBAR: return NSVisualEffectMaterialSidebar;
    case SERENA_MAC_MATERIAL_POPOVER: return NSVisualEffectMaterialPopover;
    case SERENA_MAC_MATERIAL_MENU: return NSVisualEffectMaterialMenu;
    default: return NSVisualEffectMaterialHUDWindow;
  }
}

void *serena_mac_panel_create_native(
    float x, float y, float width, float height,
    uint8_t level, uint8_t non_activating, uint8_t can_become_key
) {
  if (![NSThread isMainThread]) return NULL;
  if (!isfinite(x) || !isfinite(y) || !isfinite(width) || !isfinite(height)) return NULL;
  if (width < 1.0f || height < 1.0f) return NULL;
  @autoreleasepool {
    CGFloat screenH = serena_primary_screen_height();
    CGFloat nsY = (screenH > 0.0) ? (screenH - ((CGFloat)y + (CGFloat)height)) : (CGFloat)y;
    NSRect frame = NSMakeRect((CGFloat)x, nsY, (CGFloat)width, (CGFloat)height);
    NSWindowStyleMask mask = NSWindowStyleMaskBorderless
        | (non_activating != 0 ? NSWindowStyleMaskNonactivatingPanel : 0);
    SerenaMacOverlayPanel *panel = [[SerenaMacOverlayPanel alloc]
        initWithContentRect:frame styleMask:mask backing:NSBackingStoreBuffered defer:NO];
    if (!panel) return NULL;
    panel->serenaCanBecomeKey = (can_become_key != 0);
    [panel setReleasedWhenClosed:NO];
    NSRect bounds = NSMakeRect(0, 0, width, height);
    NSView *container = [[NSView alloc] initWithFrame:bounds];
    [container setWantsLayer:YES];
    [container setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    SerenaMacMetalHostView *metalView = [[SerenaMacMetalHostView alloc] initWithFrame:bounds];
    [metalView setIdentifier:kSerenaMetalHostViewID];
    [metalView setWantsLayer:YES];
    [metalView setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [container addSubview:metalView];
    [panel setContentView:container];
    serena_drop_local(metalView);
    serena_drop_local(container);
    void *raw = serena_take_owned(panel);
    serena_mac_panel_configure_overlay(raw, level, non_activating, 0u, can_become_key, 0.0f);
    return raw;
  }
}

void *serena_mac_panel_get_metal_layer(void *ns_window) {
  NSWindow *win = serena_validate_window(ns_window);
  if (!win) return NULL;
  @autoreleasepool {
    NSView *cv = [win contentView];
    if (!cv) return NULL;
    NSView *metalView = serena_find_metal_subview(cv);
    if (metalView) {
      if (![metalView wantsLayer]) [metalView setWantsLayer:YES];
      CALayer *layer = [metalView layer];
      if ([layer isKindOfClass:[CAMetalLayer class]]) return SERENA_TO_VOID(layer);
    }
    if (![cv wantsLayer]) [cv setWantsLayer:YES];
    CALayer *rootLayer = [cv layer];
    return [rootLayer isKindOfClass:[CAMetalLayer class]] ? SERENA_TO_VOID(rootLayer) : NULL;
  }
}

void serena_mac_panel_destroy_native(void *ns_window) {
  NSWindow *win = serena_validate_window(ns_window);
  if (!win) return;
  @autoreleasepool {
    [win orderOut:nil];
    [win close];
  }
  serena_release_handle(ns_window);
}

uint8_t serena_mac_panel_configure_overlay(
    void *ns_window, uint8_t level, uint8_t non_activating,
    uint8_t pass_through, uint8_t can_become_key, float corner_radius
) {
  NSWindow *win = serena_validate_window(ns_window);
  if (!win) return 0u;
  @autoreleasepool {
    [win setLevel:serena_map_window_level(level)];
    [win setOpaque:NO];
    [win setBackgroundColor:[NSColor clearColor]];
    [win setHasShadow:YES];
    [win setHidesOnDeactivate:NO];
    [win setAnimationBehavior:NSWindowAnimationBehaviorNone];
    [win setCollectionBehavior:(NSWindowCollectionBehaviorCanJoinAllSpaces
        | NSWindowCollectionBehaviorFullScreenAuxiliary
        | NSWindowCollectionBehaviorStationary)];
    [win setIgnoresMouseEvents:(pass_through != 0)];
    if ([win isKindOfClass:[NSPanel class]]) {
      NSPanel *panel = (NSPanel *)win;
      [panel setFloatingPanel:YES];
      [panel setBecomesKeyOnlyIfNeeded:(can_become_key == 0)];
      NSWindowStyleMask mask = [panel styleMask];
      if (non_activating != 0) mask |= NSWindowStyleMaskNonactivatingPanel;
      else mask &= ~NSWindowStyleMaskNonactivatingPanel;
      [panel setStyleMask:mask];
    }
    if ([win isKindOfClass:[SerenaMacOverlayPanel class]]) {
      ((SerenaMacOverlayPanel *)win)->serenaCanBecomeKey = (can_become_key != 0);
    }
    NSView *cv = [win contentView];
    if (cv) {
      [cv setWantsLayer:YES];
      CALayer *layer = [cv layer];
      if (layer) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        layer.opaque = NO;
        layer.backgroundColor = CGColorGetConstantColor(kCGColorClear);
        float safeR = (isfinite(corner_radius) && corner_radius > 0.0f) ? corner_radius : 0.0f;
        layer.cornerRadius = (CGFloat)safeR;
        layer.masksToBounds = (safeR > 0.0f);
        [CATransaction commit];
      }
    }
    return 1u;
  }
}

uint8_t serena_mac_panel_set_frame(
    void *ns_window, float x, float y, float width, float height
) {
  NSWindow *win = serena_validate_window(ns_window);
  if (!win || !isfinite(x) || !isfinite(y) || !isfinite(width) || !isfinite(height)) return 0u;
  if (width < 1.0f || height < 1.0f) return 0u;
  @autoreleasepool {
    CGFloat screenH = serena_primary_screen_height();
    CGFloat nsY = (screenH > 0.0) ? (screenH - ((CGFloat)y + (CGFloat)height)) : (CGFloat)y;
    NSRect rect = NSMakeRect((CGFloat)x, nsY, (CGFloat)width, (CGFloat)height);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [win setFrame:rect display:NO];
    [CATransaction commit];
    return 1u;
  }
}

uint8_t serena_mac_panel_get_frame(void *ns_window, SerenaMacRect *out_rect) {
  if (out_rect) memset(out_rect, 0, sizeof(*out_rect));
  NSWindow *win = serena_validate_window(ns_window);
  if (!win || !out_rect) return 0u;
  @autoreleasepool {
    NSRect frame = [win frame];
    CGFloat screenH = serena_primary_screen_height();
    CGFloat topY = (screenH > 0.0)
        ? (screenH - (frame.origin.y + frame.size.height)) : frame.origin.y;
    out_rect->x = (float)frame.origin.x;
    out_rect->y = (float)topY;
    out_rect->width = (float)frame.size.width;
    out_rect->height = (float)frame.size.height;
    return 1u;
  }
}

uint8_t serena_mac_panel_set_visible(void *ns_window, uint8_t visible, uint8_t non_activating) {
  NSWindow *win = serena_validate_window(ns_window);
  if (!win) return 0u;
  @autoreleasepool {
    if (visible != 0) {
      if (non_activating != 0) [win orderFrontRegardless];
      else [win makeKeyAndOrderFront:nil];
    } else {
      [win orderOut:nil];
    }
    return 1u;
  }
}

static void serena_replace_region_rects(
    SerenaMacInputRegionState *st, NSWindow *win,
    const SerenaMacRect *rects, size_t count, uint8_t pass_through_default
) {
  SerenaMacRect *copy = NULL;
  if (count > 0 && rects != NULL) {
    copy = (SerenaMacRect *)malloc(sizeof(SerenaMacRect) * count);
    if (copy) memcpy(copy, rects, sizeof(SerenaMacRect) * count);
    else count = 0;
  } else {
    count = 0;
  }
  pthread_mutex_lock(&st->mutex);
  if (st->rects) free(st->rects);
  st->rects = copy;
  st->rectCount = count;
  st->passThroughDefault = pass_through_default;
  st->targetWindow = win;
  st->stopped = 0;
  pthread_mutex_unlock(&st->mutex);
  [[NSNotificationCenter defaultCenter] removeObserver:st];
  if (win) {
    [[NSNotificationCenter defaultCenter] addObserver:st
        selector:@selector(handleWindowWillClose:) name:NSWindowWillCloseNotification object:win];
  }
}

void *serena_mac_panel_set_input_regions(
    void *ns_window, void *existing_monitor,
    const SerenaMacRect *rects, size_t count, uint8_t pass_through_default
) {
  NSWindow *win = serena_validate_window(ns_window);
  if (!win) return existing_monitor;
  @autoreleasepool {
    if (count == 0 || rects == NULL) {
      if (existing_monitor) serena_mac_panel_destroy_input_regions(existing_monitor);
      [win setIgnoresMouseEvents:(pass_through_default != 0)];
      return NULL;
    }
    [win setAcceptsMouseMovedEvents:YES];
    if (existing_monitor) {
      SerenaMacInputRegionMonitorBox *box =
          (SerenaMacInputRegionMonitorBox *)SERENA_BRIDGE(existing_monitor);
      if ([box isKindOfClass:[SerenaMacInputRegionMonitorBox class]] && box->state) {
        SerenaMacInputRegionState *st = (SerenaMacInputRegionState *)SERENA_BRIDGE(box->state);
        serena_replace_region_rects(st, win, rects, count, pass_through_default);
        serena_sync_input_region_hit_test(st);
        return existing_monitor;
      }
    }
    SerenaMacInputRegionState *st = [[SerenaMacInputRegionState alloc] init];
    if (!st) return NULL;
    serena_replace_region_rects(st, win, rects, count, pass_through_default);
    NSEventMask mask = NSEventMaskMouseMoved | NSEventMaskLeftMouseDragged
        | NSEventMaskRightMouseDragged | NSEventMaskOtherMouseDragged;
    id localMon = [NSEvent addLocalMonitorForEventsMatchingMask:mask
        handler:^NSEvent *(NSEvent *event) {
          serena_sync_input_region_hit_test(st);
          return event;
        }];
    id globalMon = [NSEvent addGlobalMonitorForEventsMatchingMask:mask
        handler:^(__unused NSEvent *event) { serena_sync_input_region_hit_test(st); }];
    SerenaMacInputRegionMonitorBox *box = [[SerenaMacInputRegionMonitorBox alloc] init];
    if (!box) {
      if (localMon) [NSEvent removeMonitor:localMon];
      if (globalMon) [NSEvent removeMonitor:globalMon];
      serena_drop_local(st);
      return NULL;
    }
    box->state = serena_take_owned(st);
    box->localMonitor = serena_retain_borrowed(localMon);
    box->globalMonitor = serena_retain_borrowed(globalMon);
    serena_sync_input_region_hit_test(st);
    return serena_take_owned(box);
  }
}

void serena_mac_panel_destroy_input_regions(void *monitor_handle) {
  if (!monitor_handle || ![NSThread isMainThread]) return;
  @autoreleasepool { serena_release_handle(monitor_handle); }
}

uint8_t serena_mac_panel_set_behind_window_material(
    void *ns_window, uint8_t material, float corner_radius
) {
  NSWindow *win = serena_validate_window(ns_window);
  if (!win) return 0u;
  @autoreleasepool {
    NSView *cv = [win contentView];
    if (!cv) return 0u;
    NSView *existing = serena_find_subview_by_id(cv, kSerenaBackdropViewID);
    if (material == SERENA_MAC_MATERIAL_NONE) {
      [existing removeFromSuperview];
      return 1u;
    }
    Class glassClass = (material == SERENA_MAC_MATERIAL_GLASS)
        ? NSClassFromString(@"NSGlassEffectView") : Nil;
    NSView *backdrop = nil;
    BOOL newlyAllocated = NO;
    if (glassClass != Nil && [glassClass isSubclassOfClass:[NSView class]]) {
      if (existing && [existing isKindOfClass:glassClass]) backdrop = existing;
      else {
        [existing removeFromSuperview];
        backdrop = [[glassClass alloc] initWithFrame:[cv bounds]];
        newlyAllocated = (backdrop != nil);
      }
    } else {
      NSVisualEffectView *vev = (existing && [existing isKindOfClass:[NSVisualEffectView class]])
          ? (NSVisualEffectView *)existing : nil;
      if (!vev) {
        [existing removeFromSuperview];
        vev = [[NSVisualEffectView alloc] initWithFrame:[cv bounds]];
        newlyAllocated = (vev != nil);
      }
      [vev setMaterial:serena_map_effect_material(material)];
      [vev setBlendingMode:NSVisualEffectBlendingModeBehindWindow];
      [vev setState:NSVisualEffectStateActive];
      backdrop = vev;
    }
    if (!backdrop) return 0u;
    [backdrop setIdentifier:kSerenaBackdropViewID];
    [backdrop setAutoresizingMask:(NSViewWidthSizable | NSViewHeightSizable)];
    [backdrop setFrame:[cv bounds]];
    [backdrop setWantsLayer:YES];
    float safeR = (isfinite(corner_radius) && corner_radius > 0.0f) ? corner_radius : 0.0f;
    if ([backdrop layer]) {
      [backdrop layer].cornerRadius = (CGFloat)safeR;
      [backdrop layer].masksToBounds = (safeR > 0.0f);
    }
    if ([backdrop respondsToSelector:@selector(setCornerRadius:)]) {
      [backdrop setValue:@(safeR) forKey:@"cornerRadius"];
    }
    if ([backdrop superview] == nil) {
      NSView *anchor = serena_find_metal_subview(cv) ?: [[cv subviews] firstObject];
      if (anchor) [cv addSubview:backdrop positioned:NSWindowBelow relativeTo:anchor];
      else [cv addSubview:backdrop];
    }
    if (newlyAllocated) serena_drop_local(backdrop);
    return 1u;
  }
}

uint8_t serena_mac_panel_verify_layout_state(
    void *ns_window, uint8_t expect_backdrop_below_metal, uint8_t expect_becomes_key_only_if_needed
) {
  NSWindow *win = serena_validate_window(ns_window);
  if (!win) return 0u;
  @autoreleasepool {
    if ([win isKindOfClass:[NSPanel class]]) {
      BOOL actual = [(NSPanel *)win becomesKeyOnlyIfNeeded];
      if (actual != (expect_becomes_key_only_if_needed != 0)) return 0u;
    }
    if (expect_backdrop_below_metal != 0) {
      NSView *cv = [win contentView];
      NSView *backdrop = cv ? serena_find_subview_by_id(cv, kSerenaBackdropViewID) : nil;
      NSView *metalView = cv ? serena_find_metal_subview(cv) : nil;
      if (!backdrop || !metalView) return 0u;
      NSUInteger bIdx = [[cv subviews] indexOfObjectIdenticalTo:backdrop];
      NSUInteger mIdx = [[cv subviews] indexOfObjectIdenticalTo:metalView];
      if (bIdx == NSNotFound || mIdx == NSNotFound || bIdx >= mIdx) return 0u;
    }
    return 1u;
  }
}

uint8_t serena_mac_panel_verify_safety(void) {
  if (![NSThread isMainThread]) return 0u;
  @autoreleasepool {
    NSObject *notWindow = [[NSObject alloc] init];
    void *bad = SERENA_TO_VOID(notWindow);
    SerenaMacRect rect;
    uint8_t ok = 1u;
    if (serena_mac_panel_configure_overlay(bad, 1u, 1u, 1u, 0u, 8.0f) != 0u) ok = 0u;
    if (serena_mac_panel_set_frame(bad, 10.0f, 10.0f, 100.0f, 100.0f) != 0u) ok = 0u;
    if (serena_mac_panel_get_frame(bad, &rect) != 0u) ok = 0u;
    if (serena_mac_panel_set_visible(bad, 1u, 1u) != 0u) ok = 0u;
    if (serena_mac_panel_set_behind_window_material(bad, 2u, 12.0f) != 0u) ok = 0u;
    if (serena_mac_panel_get_metal_layer(bad) != NULL) ok = 0u;
    if (serena_mac_panel_set_input_regions(bad, NULL, &rect, 1u, 1u) != NULL) ok = 0u;
    serena_drop_local(notWindow);
    return ok;
  }
}
