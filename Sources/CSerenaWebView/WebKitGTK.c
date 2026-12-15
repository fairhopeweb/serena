#include "CSerenaWebView.h"
#if defined(__linux__)
#include <dlfcn.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

// All GObject calls run on the SDL owner thread. GTK does not run its own main loop.
// Function pointers are dynamically resolved to keep WebKitGTK an optional runtime.
typedef void *P;
typedef const char *Text;
typedef unsigned long XID;
typedef void (*Signal)(void);
typedef void (*Completion)(P, P, P);
typedef int (*Idle)(P);
#define COMMON_API(X) \
  X(int, g_main_context_iteration, P, int) \
  X(unsigned, g_idle_add_full, int, Idle, P, void (*)(P)) \
  X(unsigned long, g_signal_connect_data, P, Text, Signal, P, Signal, int) \
  X(unsigned, g_signal_handlers_disconnect_matched, P, unsigned, unsigned, unsigned, P, P, P) \
  X(void, g_object_unref, P) \
  X(void, g_free, P) \
  X(void, gdk_set_allowed_backends, Text) \
  X(P, gdk_display_get_default, void) \
  X(void, gtk_widget_unrealize, P) \
  X(void, gtk_widget_realize, P) \
  X(void, gtk_widget_set_visible, P, int) \
  X(void, gtk_widget_set_size_request, P, int, int) \
  X(int, gtk_widget_get_mapped, P) \
  X(int, gtk_widget_get_allocated_width, P) \
  X(int, gtk_widget_get_allocated_height, P) \
  X(P, gtk_overlay_new, void) \
  X(void, gtk_overlay_add_overlay, P, P) \
  X(P, gtk_fixed_new, void) \
  X(void, gtk_window_set_decorated, P, int) \
  X(P, webkit_web_view_new, void) \
  X(P, webkit_web_view_get_settings, P) \
  X(void, webkit_settings_set_enable_javascript, P, int) \
  X(void, webkit_settings_set_user_agent, P, Text) \
  X(void, webkit_settings_set_javascript_can_open_windows_automatically, P, int) \
  X(Text, webkit_web_view_get_uri, P) \
  X(Text, webkit_web_view_get_title, P) \
  X(int, webkit_web_view_is_loading, P) \
  X(int, webkit_web_view_can_go_back, P) \
  X(int, webkit_web_view_can_go_forward, P) \
  X(void, webkit_web_view_load_uri, P, Text) \
  X(void, webkit_web_view_load_html, P, Text, Text) \
  X(void, webkit_web_view_go_back, P) \
  X(void, webkit_web_view_go_forward, P) \
  X(void, webkit_web_view_reload, P) \
  X(void, webkit_web_view_reload_bypass_cache, P) \
  X(void, webkit_web_view_stop_loading, P) \
  X(void, webkit_web_view_set_zoom_level, P, double) \
  X(void, webkit_web_view_evaluate_javascript, P, Text, ptrdiff_t, Text, Text, P, Completion, P) \
  X(P, webkit_web_view_evaluate_javascript_finish, P, P, P) \
  X(char *, jsc_value_to_json, P, unsigned) \
  X(int, jsc_value_is_undefined, P) \
  X(void, webkit_policy_decision_ignore, P) \
  X(P, webkit_navigation_policy_decision_get_navigation_action, P) \
  X(P, webkit_navigation_action_get_request, P) \
  X(Text, webkit_uri_request_get_uri, P)
#define GTK3_API(X) \
  X(int, gtk_init_check, int *, char ***) \
  X(P, gtk_window_new, int) \
  X(void, gtk_container_check_resize, P) \
  X(void, gtk_container_add, P, P) \
  X(void, gtk_widget_destroy, P) \
  X(void, gtk_fixed_put, P, P, int, int) \
  X(void, gtk_fixed_move, P, P, int, int) \
  X(int, gtk_widget_translate_coordinates, P, P, int, int, int *, int *) \
  X(P, gtk_widget_get_window, P) \
  X(void, gtk_window_resize, P, int, int)
#define WAYLAND_API(X) \
  X(P, gdk_wayland_display_get_wl_display, P) \
  X(void, gdk_wayland_window_set_use_custom_surface, P) \
  X(P, gdk_wayland_window_get_wl_surface, P) \
  X(P, wl_proxy_marshal_flags, P, uint32_t, P, uint32_t, uint32_t, ...) \
  X(uint32_t, wl_proxy_get_version, P) \
  X(void, wl_proxy_destroy, P) \
  X(int, wl_proxy_add_listener, P, Signal *, P) \
  X(int, wl_display_roundtrip, P)
#define X11_API(X) \
  X(P, gdk_x11_display_get_xdisplay, P) \
  X(int, XReparentWindow, P, XID, XID, int, int) \
  X(int, XMoveResizeWindow, P, XID, int, int, unsigned, unsigned) \
  X(int, XFlush, P)

#define FIELD(type, name, ...) type (*name)(__VA_ARGS__);
static struct {
  COMMON_API(FIELD)
  GTK3_API(FIELD)
  WAYLAND_API(FIELD)
  X11_API(FIELD)
  int (*gtk4_init_check)(void);
  P (*gtk4_window_new)(void);
  void (*gtk4_fixed_put)(P, P, double, double);
  void (*gtk4_fixed_move)(P, P, double, double);
  int (*gtk4_translate_coordinates)(P, P, double, double, double *, double *);
  XID (*get_xid)(P);
  P registry_interface, subcompositor_interface, subsurface_interface;
  P display, subcompositor;
  bool gtk4;
  int backend;
  pthread_t owner;
} api;
static _Atomic unsigned active;

struct SerenaNativeWeb {
  _Atomic unsigned refs;
  _Atomic bool closed;
  _Atomic uint64_t placement;
  SerenaNativeWeb *next_retired;
  P window, overlay, fixed, view, subsurface;
  XID xid;
  uintptr_t parent;
  SerenaWebCallbacks callbacks;
  P input_region;
  SerenaWebBand *bands;
  size_t band_count;
};

#include "GTKForeground.h"

static void wayland_global(P data, P registry, uint32_t name, Text interface, uint32_t version) {
  (void)data;
  if (version && !strcmp(interface, "wl_subcompositor") && !api.subcompositor) {
    api.subcompositor = api.wl_proxy_marshal_flags(registry, 0, api.subcompositor_interface,
                                                 1u, 0u, name, interface, 1u, NULL);
  }
}
static void wayland_remove(P data, P registry, uint32_t name) {
  (void)data; (void)registry; (void)name;
}
static bool bind_wayland(P library, P display) {
#define LOAD(type, name, ...) if (!(api.name = dlsym(library, #name))) return false;
  WAYLAND_API(LOAD)
  api.registry_interface = dlsym(library, "wl_registry_interface");
  api.subcompositor_interface = dlsym(library, "wl_subcompositor_interface");
  api.subsurface_interface = dlsym(library, "wl_subsurface_interface");
  if (!api.registry_interface || !api.subcompositor_interface || !api.subsurface_interface)
    return false;
  api.display = api.gdk_wayland_display_get_wl_display(display);
  if (!api.display) return false;
  P registry = api.wl_proxy_marshal_flags(api.display, 1, api.registry_interface,
                                         api.wl_proxy_get_version(api.display), 0u, NULL);
  if (!registry) return false;
  static Signal listener[] = {(Signal)wayland_global, (Signal)wayland_remove};
  bool ok = !api.wl_proxy_add_listener(registry, listener, NULL) &&
            api.wl_display_roundtrip(api.display) >= 0 && api.subcompositor;
  api.wl_proxy_destroy(registry);
  return ok;
}

static bool initialize(int backend) {
  if (api.backend) return api.backend == backend && pthread_equal(api.owner, pthread_self());
  if (backend != SERENA_WEB_X11 && backend != SERENA_WEB_WAYLAND) return false;
  static P library;
  if (!library) {
    library = dlopen("libwebkit2gtk-4.1.so.0", RTLD_NOW | RTLD_LOCAL);
    if (!library) library = dlopen("libwebkit2gtk-4.1.so", RTLD_NOW | RTLD_LOCAL);
    if (!library && backend == SERENA_WEB_X11) {
      library = dlopen("libwebkitgtk-6.0.so.4", RTLD_NOW | RTLD_LOCAL);
      if (!library) library = dlopen("libwebkitgtk-6.0.so", RTLD_NOW | RTLD_LOCAL);
      api.gtk4 = library != NULL;
    }
  }
  if (!library || (api.gtk4 && backend != SERENA_WEB_X11)) return false;
  if (!bind_foreground(library, backend)) return false;
  COMMON_API(LOAD)
  api.gdk_set_allowed_backends(backend == SERENA_WEB_X11 ? "x11" : "wayland");
  if (api.gtk4) {
    if (!(api.gtk4_init_check = dlsym(library, "gtk_init_check")) ||
        !(api.gtk4_window_new = dlsym(library, "gtk_window_new")) ||
        !(api.gtk4_fixed_put = dlsym(library, "gtk_fixed_put")) ||
        !(api.gtk4_fixed_move = dlsym(library, "gtk_fixed_move")) ||
        !(api.gtk4_translate_coordinates = dlsym(library, "gtk_widget_translate_coordinates")) ||
        !(api.gtk_container_add = dlsym(library, "gtk_window_set_child")) ||
        !(api.gtk_widget_destroy = dlsym(library, "gtk_window_destroy")) ||
        !(api.gtk_widget_get_window = dlsym(library, "gtk_native_get_surface")) ||
        !(api.gtk_window_resize = dlsym(library, "gtk_window_set_default_size")) ||
        !api.gtk4_init_check()) return false;
  } else {
    GTK3_API(LOAD)
    if (!api.gtk_init_check(NULL, NULL)) return false;
  }
  P display = api.gdk_display_get_default();
  if (!display) return false;
  if (backend == SERENA_WEB_X11) {
    X11_API(LOAD)
    api.get_xid = dlsym(library, api.gtk4 ? "gdk_x11_surface_get_xid" : "gdk_x11_window_get_xid");
    api.display = api.gdk_x11_display_get_xdisplay(display);
    if (!api.display || !api.get_xid) return false;
  } else if (!bind_wayland(library, display)) return false;
  api.owner = pthread_self();
  api.backend = backend;
  return true;
}
#undef LOAD

uintptr_t serena_web_wayland_display(void) {
  if (!getenv("WAYLAND_DISPLAY") && !getenv("WAYLAND_SOCKET")) return 0;
  const char *driver = getenv("SDL_VIDEO_DRIVER");
  if (!driver) driver = getenv("SDL_VIDEODRIVER");
  if (driver && !strcmp(driver, "x11")) return 0;
  return initialize(SERENA_WEB_WAYLAND) ? (uintptr_t)api.display : 0;
}

bool serena_web_pump(void) {
  if (!atomic_load(&active) || !pthread_equal(api.owner, pthread_self())) return false;
  serena_web_drain_retired();
  // Limit work so a busy document never starves SDL input or rendering.
  for (int i = 0; i < 16 && api.g_main_context_iteration(NULL, 0); ++i) {}
  return atomic_load(&active) != 0;
}

static void drop(SerenaNativeWeb *web) {
  if (atomic_fetch_sub(&web->refs, 1) != 1) return;
  free(web);
  atomic_fetch_sub(&active, 1);
}
static void changed(SerenaNativeWeb *web, Text error) {
  if (atomic_load(&web->closed)) return;
  P view = web->view;
  web->callbacks.changed(web->callbacks.token, api.webkit_web_view_get_uri(view),
    api.webkit_web_view_get_title(view), api.webkit_web_view_is_loading(view),
    api.webkit_web_view_can_go_back(view), api.webkit_web_view_can_go_forward(view), error);
}
static void property(P view, P parameter, SerenaNativeWeb *web) {
  (void)view; (void)parameter;
  changed(web, NULL);
}
static int failed(P view, int event, Text uri, P error, SerenaNativeWeb *web) {
  (void)view; (void)event; (void)uri; (void)error;
  changed(web, "WebKitGTK navigation failed");
  return 1;
}
static int policy(P view, P decision, int kind, SerenaNativeWeb *web) {
  (void)view;
  if (kind == 2) return 0; // response
  if (kind == 0 && !atomic_load(&web->closed)) {
    P action = api.webkit_navigation_policy_decision_get_navigation_action(decision);
    P request = action ? api.webkit_navigation_action_get_request(action) : NULL;
    Text url = request ? api.webkit_uri_request_get_uri(request) : NULL;
    if (url && web->callbacks.navigation(web->callbacks.token, url, true)) return 0;
  }
  api.webkit_policy_decision_ignore(decision);
  changed(web, "WebKitGTK navigation blocked");
  return 1;
}
static void connect_signal(SerenaNativeWeb *web, Text name, Signal signal) {
  api.g_signal_connect_data(web->view, name, signal, web, NULL, 0);
}
static bool attach(SerenaNativeWeb *web, uintptr_t parent) {
  api.gtk_widget_realize(web->window);
  P native = api.gtk_widget_get_window(web->window);
  if (!native) return false;
  if (api.backend == SERENA_WEB_X11) {
    web->xid = api.get_xid(native);
    if (!web->xid) return false;
    api.XReparentWindow(api.display, web->xid, parent, 0, 0);
    api.XFlush(api.display);
  } else {
    api.gdk_wayland_window_set_use_custom_surface(native);
    P child = api.gdk_wayland_window_get_wl_surface(native);
    if (!child) return false;
    web->subsurface = api.wl_proxy_marshal_flags(api.subcompositor, 1, api.subsurface_interface,
                                                1u, 0u, NULL, child, (P)parent);
    if (!web->subsurface) return false;
    api.wl_proxy_marshal_flags(web->subsurface, 5, NULL, 1u, 0u); // set_desync
  }
  return true;
}

SerenaNativeWeb *serena_web_create(int backend, uintptr_t display, uintptr_t parent,
                                   bool javascript, Text agent, SerenaWebCallbacks callbacks) {
  if (!parent || !initialize(backend) ||
      (backend == SERENA_WEB_WAYLAND && (uintptr_t)api.display != display)) return NULL;
  SerenaNativeWeb *web = calloc(1, sizeof(*web));
  if (!web) return NULL;
  atomic_init(&web->refs, 1);
  atomic_init(&web->closed, false);
  atomic_init(&web->placement, 0);
  web->parent = parent;
  web->window = api.gtk4 ? api.gtk4_window_new() : api.gtk_window_new(1);
  if (!web->window) { free(web); return NULL; }
  api.gtk_window_set_decorated(web->window, 0);
  prepare_foreground(web);
  // Only the overlay contributes to the outer window's preferred size. A larger
  // document in the fixed layer can scroll past the clip without a viewport resize.
  web->overlay = api.gtk_overlay_new();
  if (!web->overlay) goto fail;
  api.gtk_container_add(web->window, web->overlay);
  web->fixed = api.gtk_fixed_new();
  if (!web->fixed) goto fail;
  api.gtk_overlay_add_overlay(web->overlay, web->fixed);
  web->view = api.webkit_web_view_new();
  if (!web->view) goto fail;
  if (api.gtk4) api.gtk4_fixed_put(web->fixed, web->view, 0, 0);
  else api.gtk_fixed_put(web->fixed, web->view, 0, 0);
  api.gtk_widget_set_visible(web->overlay, 1);
  api.gtk_widget_set_visible(web->fixed, 1);
  P settings = api.webkit_web_view_get_settings(web->view);
  api.webkit_settings_set_enable_javascript(settings, javascript);
  api.webkit_settings_set_javascript_can_open_windows_automatically(settings, 0);
  if (agent) api.webkit_settings_set_user_agent(settings, agent);
  if (!attach(web, parent)) goto fail;
  web->callbacks = callbacks;
  connect_signal(web, "decide-policy", (Signal)policy);
  connect_signal(web, "load-failed", (Signal)failed);
  connect_signal(web, "notify::is-loading", (Signal)property);
  connect_signal(web, "notify::title", (Signal)property);
  connect_signal(web, "notify::uri", (Signal)property);
  api.gtk_widget_set_visible(web->view, 1);
  atomic_fetch_add(&active, 1);
  return web;
fail:
  api.gtk_widget_destroy(web->window);
  free(web);
  return NULL;
}

static void hide(SerenaNativeWeb *web) {
  // GTK drops its wl_surface on unmap. Release the role first, and recreate the native
  // window before remapping the same WebKit document under the SDL parent.
  if (web->subsurface) {
    api.wl_proxy_marshal_flags(web->subsurface, 0, NULL, 1u, 1u);
    web->subsurface = NULL;
    api.gtk_widget_set_visible(web->window, 0);
    api.gtk_widget_unrealize(web->window);
  } else {
    api.gtk_widget_set_visible(web->window, 0);
  }
}

void serena_web_place(SerenaNativeWeb *web, int x, int y, int width, int height,
                      int offset_x, int offset_y, int viewport_width, int viewport_height,
                      bool visible) {
  if (atomic_load(&web->closed) || !pthread_equal(api.owner, pthread_self())) return;
  atomic_fetch_add(&web->placement, 1);
  if (!visible || width <= 0 || height <= 0) {
    hide(web);
    return;
  }
  if (api.backend == SERENA_WEB_WAYLAND && !web->subsurface && !attach(web, web->parent)) {
    changed(web, "Unable to reattach the Wayland subsurface");
    return;
  }
  api.gtk_widget_set_size_request(web->overlay, width, height);
  api.gtk_widget_set_size_request(web->view, viewport_width, viewport_height);
  if (api.gtk4) api.gtk4_fixed_move(web->fixed, web->view, -offset_x, -offset_y);
  else api.gtk_fixed_move(web->fixed, web->view, -offset_x, -offset_y);
  api.gtk_window_resize(web->window, width, height);
  api.gtk_widget_set_visible(web->window, 1);
  // A newly remapped Wayland child can be waiting for its parent's next frame callback.
  // Allocate the clipped view now even if that frame has no other content to redraw.
  if (!api.gtk4) api.gtk_container_check_resize(web->window);
  if (web->subsurface) {
    api.wl_proxy_marshal_flags(web->subsurface, 1, NULL, 1u, 0u, x, y); // set_position
  } else {
    api.XMoveResizeWindow(api.display, web->xid, x, y, (unsigned)width, (unsigned)height);
    api.XFlush(api.display);
  }
}

SerenaWebViewport serena_web_viewport(SerenaNativeWeb *web) {
  SerenaWebViewport result = {0};
  if (atomic_load(&web->closed) || !pthread_equal(api.owner, pthread_self())) return result;
  result.mapped = api.gtk_widget_get_mapped(web->view);
  result.width = api.gtk_widget_get_allocated_width(web->view);
  result.height = api.gtk_widget_get_allocated_height(web->view);
  if (api.gtk4) {
    double x = 0, y = 0;
    api.gtk4_translate_coordinates(web->view, web->overlay, 0, 0, &x, &y);
    result.x = (int)x;
    result.y = (int)y;
  } else {
    api.gtk_widget_translate_coordinates(web->view, web->overlay, 0, 0, &result.x, &result.y);
  }
  return result;
}

bool serena_web_load(SerenaNativeWeb *web, Text uri, Text html) {
  if (atomic_load(&web->closed) || !pthread_equal(api.owner, pthread_self())) return false;
  if (html) api.webkit_web_view_load_html(web->view, html, uri);
  else api.webkit_web_view_load_uri(web->view, uri);
  return true;
}

typedef struct Action {
  SerenaNativeWeb *web;
  int kind;
  double number;
  uint64_t operation, placement;
  char *script;
} Action;

static void finish(Action *action, Text json) {
  SerenaNativeWeb *web = action->web;
  if (action->script && !atomic_load(&web->closed))
    web->callbacks.evaluated(web->callbacks.token, action->operation, json);
  free(action->script);
  free(action);
  drop(web);
}
static void evaluated(P view, P result, P data) {
  P value = api.webkit_web_view_evaluate_javascript_finish(view, result, NULL);
  bool undefined = value && api.jsc_value_is_undefined(value);
  char *json = value && !undefined ? api.jsc_value_to_json(value, 0) : NULL;
  finish(data, undefined ? "null" : json);
  if (value) api.g_object_unref(value);
  api.g_free(json);
}

static int perform(P data) {
  Action *action = data;
  SerenaNativeWeb *web = action->web;
  if (!atomic_load(&web->closed)) {
    P view = web->view;
    switch (action->kind) {
    case SERENA_WEB_BACK: api.webkit_web_view_go_back(view); break;
    case SERENA_WEB_FORWARD: api.webkit_web_view_go_forward(view); break;
    case SERENA_WEB_RELOAD:
      if (action->number) api.webkit_web_view_reload_bypass_cache(view);
      else api.webkit_web_view_reload(view);
      break;
    case SERENA_WEB_STOP: api.webkit_web_view_stop_loading(view); break;
    case SERENA_WEB_ZOOM: api.webkit_web_view_set_zoom_level(view, action->number); break;
    case SERENA_WEB_HIDE:
      if (action->placement == atomic_load(&web->placement)) hide(web);
      break;
    default:
      if (action->script) {
        api.webkit_web_view_evaluate_javascript(view, action->script, -1, NULL, NULL, NULL,
                                                evaluated, action);
        return 0;
      }
    }
  }
  finish(action, NULL);
  return 0;
}
static bool enqueue(SerenaNativeWeb *web, int kind, double value, Text script, uint64_t op) {
  Action *action = calloc(1, sizeof(*action));
  if (!action) return false;
  action->placement = atomic_load(&web->placement);
  action->kind = kind;
  action->number = value;
  action->operation = op;
  action->web = web;
  if (script && !(action->script = strdup(script))) {
    free(action);
    return false;
  }
  atomic_fetch_add(&web->refs, 1);
  if (pthread_equal(api.owner, pthread_self())) perform(action);
  else api.g_idle_add_full(0, perform, action, NULL);
  return true;
}
void serena_web_command(SerenaNativeWeb *web, int command, double value) {
  enqueue(web, command, value, NULL, 0);
}
void serena_web_evaluate(SerenaNativeWeb *web, Text script, uint64_t operation) {
  if (!enqueue(web, 0, 0, script, operation))
    web->callbacks.evaluated(web->callbacks.token, operation, NULL);
}
// Queue only retirements. Window close must never run arbitrary GLib callbacks.
static pthread_mutex_t retired_lock = PTHREAD_MUTEX_INITIALIZER;
static SerenaNativeWeb *retired;

static void destroy(SerenaNativeWeb *web) {
  if (web->subsurface) api.wl_proxy_marshal_flags(web->subsurface, 0, NULL, 1u, 1u);
  // The engine can retain its widget until asynchronous JavaScript callbacks complete.
  // Disconnect this lease's signal data before dropping the final reference.
  api.g_signal_handlers_disconnect_matched(web->view, 1u << 4, 0, 0, NULL, NULL, web);
  api.webkit_web_view_stop_loading(web->view);
  api.g_signal_handlers_disconnect_matched(web->window, 1u << 4, 0, 0, NULL, NULL, web);
  if (web->input_region) foreground.cairo_region_destroy(web->input_region);
  free(web->bands);
  api.gtk_widget_destroy(web->window);
  if (web->xid) api.XFlush(api.display);
  web->callbacks.release(web->callbacks.token);
  drop(web);
}

void serena_web_drain_retired(void) {
  if (!atomic_load(&active) || !pthread_equal(api.owner, pthread_self())) return;
  pthread_mutex_lock(&retired_lock);
  SerenaNativeWeb *web = retired;
  retired = NULL;
  pthread_mutex_unlock(&retired_lock);
  while (web) {
    SerenaNativeWeb *next = web->next_retired;
    destroy(web);
    web = next;
  }
}

void serena_web_destroy(SerenaNativeWeb *web) {
  atomic_store(&web->closed, true);
  if (pthread_equal(api.owner, pthread_self())) {
    destroy(web);
  } else {
    pthread_mutex_lock(&retired_lock);
    web->next_retired = retired;
    retired = web;
    pthread_mutex_unlock(&retired_lock);
  }
}
#endif
