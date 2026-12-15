#if defined(__linux__)
#include "include/display_observer.h"
#include <dlfcn.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

/* Optional GIO. Isolate the settings subscriptions on a private thread-default main
 * context so neither SDL nor an embedded toolkit has to dispatch these signals. */
typedef struct {
  void *(*g_settings_schema_source_get_default)(void);
  void *(*g_settings_schema_source_lookup)(void *, const char *, int);
  int (*g_settings_schema_has_key)(void *, const char *);
  void (*g_settings_schema_unref)(void *);
  void *(*g_settings_new_full)(void *, void *, const char *);
  int (*g_settings_get_boolean)(void *, const char *);
  char *(*g_settings_get_string)(void *, const char *);
  void (*g_free)(void *);
  void (*g_object_unref)(void *);
  unsigned long (*g_signal_connect_data)(void *, const char *, void (*)(void), void *,
                                         void (*)(void *, void *), unsigned);
  void (*g_signal_handler_disconnect)(void *, unsigned long);
  void *(*g_main_context_new)(void);
  void (*g_main_context_push_thread_default)(void *);
  void (*g_main_context_pop_thread_default)(void *);
  int (*g_main_context_iteration)(void *, int);
  void (*g_main_context_wakeup)(void *);
  void (*g_main_context_unref)(void *);
} SettingsFunctions;

static SettingsFunctions gio;
static pthread_once_t load_once = PTHREAD_ONCE_INIT;
static bool available;

static void load_settings(void) {
  /* GLib retains registered types and a shared D-Bus worker for the process lifetime. */
  void *lib = dlopen("libgio-2.0.so.0", RTLD_LOCAL | RTLD_LAZY);
  if (!lib) return;
#define LOAD(name) if (!(gio.name = dlsym(lib, #name))) return
  LOAD(g_settings_schema_source_get_default);
  LOAD(g_settings_schema_source_lookup);
  LOAD(g_settings_schema_has_key);
  LOAD(g_settings_schema_unref);
  LOAD(g_settings_new_full);
  LOAD(g_settings_get_boolean);
  LOAD(g_settings_get_string);
  LOAD(g_free);
  LOAD(g_object_unref);
  LOAD(g_signal_connect_data);
  LOAD(g_signal_handler_disconnect);
  LOAD(g_main_context_new);
  LOAD(g_main_context_push_thread_default);
  LOAD(g_main_context_pop_thread_default);
  LOAD(g_main_context_iteration);
  LOAD(g_main_context_wakeup);
  LOAD(g_main_context_unref);
#undef LOAD
  available = true;
}

typedef struct {
  void *schema;
  void *settings;
  unsigned long handler;
} Group;

typedef struct {
  Group ui, accessibility, apps;
  void *context;
  pthread_t thread;
  atomic_bool stopped;
  uintptr_t token;
  SerenaDisplayChanged changed;
  int report_initial;
  int dispose_on_exit; /* accessed only by the listener thread */
  SerenaDisplayOptions previous;
} Observer;

static bool has_key(Group g, const char *key) {
  return g.settings && gio.g_settings_schema_has_key(g.schema, key);
}

static bool flag(Group g, const char *key, bool fallback) {
  return has_key(g, key) ? gio.g_settings_get_boolean(g.settings, key) != 0 : fallback;
}

static uint32_t accent(Group ui) {
  if (!has_key(ui, "accent-color")) return 0;
  char *value = gio.g_settings_get_string(ui.settings, "accent-color");
  if (!value) return 0;
  const char *names[] = {"blue", "teal", "green", "yellow", "orange",
                         "red", "pink", "purple", "slate"};
  const uint32_t colors[] = {0x3584e4, 0x2190a4, 0x3a944a, 0xc88800, 0xed5b00,
                             0xe62d42, 0xd56199, 0x9141ac, 0x6f8396};
  uint32_t result = 0;
  for (size_t i = 0; i < sizeof(colors) / sizeof(colors[0]); ++i) {
    if (strcmp(names[i], value) == 0) result = 0xff000000u | colors[i];
  }
  gio.g_free(value);
  return result;
}

static SerenaDisplayOptions snapshot(Observer *o) {
  bool contrast = flag(o->accessibility, "high-contrast", false);
  return (SerenaDisplayOptions){
    !flag(o->ui, "enable-animations", true),
    contrast || flag(o->accessibility, "reduce-transparency", false),
    contrast, flag(o->apps, "screen-reader-enabled", false), accent(o->ui)
  };
}

static void changed(void *settings, const char *key, void *user) {
  (void)settings;
  (void)key;
  Observer *o = user;
  if (atomic_load(&o->stopped)) return;
  SerenaDisplayOptions next = snapshot(o);
  if (memcmp(&o->previous, &next, sizeof(next)) == 0) return;
  o->previous = next;
  o->changed(o->token, next);
}

static Group subscribe(Observer *o, void *source, const char *name) {
  Group g = {0};
  g.schema = gio.g_settings_schema_source_lookup(source, name, 1);
  if (!g.schema) return g;
  g.settings = gio.g_settings_new_full(g.schema, NULL, NULL);
  if (g.settings) {
    g.handler = gio.g_signal_connect_data(g.settings, "changed", (void (*)(void))changed,
                                          o, NULL, 0);
  }
  return g;
}

static void unsubscribe(Group g) {
  if (g.handler) gio.g_signal_handler_disconnect(g.settings, g.handler);
  if (g.settings) gio.g_object_unref(g.settings);
  if (g.schema) gio.g_settings_schema_unref(g.schema);
}

static void destroy(Observer *o);

static void *dispatch(void *user) {
  Observer *o = user;
  gio.g_main_context_push_thread_default(o->context);
  if (o->report_initial && !atomic_load(&o->stopped)) o->changed(o->token, o->previous);
  while (!atomic_load(&o->stopped)) gio.g_main_context_iteration(o->context, 1);
  gio.g_main_context_pop_thread_default(o->context);
  if (o->dispose_on_exit) destroy(o);
  return NULL;
}

static void destroy(Observer *o) {
  unsubscribe(o->ui);
  unsubscribe(o->accessibility);
  unsubscribe(o->apps);
  gio.g_main_context_unref(o->context);
  free(o);
}

SerenaDisplayConnection serena_display_observe(uintptr_t token, int report_initial,
                                                SerenaDisplayChanged callback) {
  SerenaDisplayConnection connection = {0};
  pthread_once(&load_once, load_settings);
  if (!available) return connection;
  void *source = gio.g_settings_schema_source_get_default();
  if (!source) return connection;
  Observer *o = calloc(1, sizeof(*o));
  if (!o) return connection;
  atomic_init(&o->stopped, false);
  o->token = token;
  o->changed = callback;
  o->report_initial = report_initial;
  o->context = gio.g_main_context_new();
  gio.g_main_context_push_thread_default(o->context);
  o->ui = subscribe(o, source, "org.gnome.desktop.interface");
  o->accessibility = subscribe(o, source, "org.gnome.desktop.a11y.interface");
  o->apps = subscribe(o, source, "org.gnome.desktop.a11y.applications");
  connection.initial = o->previous = snapshot(o);
  gio.g_main_context_pop_thread_default(o->context);
  if ((!o->ui.handler && !o->accessibility.handler && !o->apps.handler) ||
      pthread_create(&o->thread, NULL, dispatch, o) != 0) {
    destroy(o);
    return connection;
  }
  connection.handle = (uintptr_t)o;
  return connection;
}

void serena_display_stop(uintptr_t handle) {
  Observer *o = (Observer *)handle;
  if (!o) return;
  atomic_store(&o->stopped, true);
  gio.g_main_context_wakeup(o->context);
  /* A callback may release its own observer. Unsubscribe only after the current
   * GSettings dispatch has unwound and its thread-default context is popped. */
  if (pthread_equal(o->thread, pthread_self())) {
    o->dispose_on_exit = 1;
    pthread_detach(o->thread);
    return;
  }
  if (pthread_join(o->thread, NULL) == 0) destroy(o);
}
#endif
