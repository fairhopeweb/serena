#ifndef C_SERENA_WEBVIEW_H
#define C_SERENA_WEBVIEW_H
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>

/// Only integer handles, borrowed UTF-8 and synchronous callbacks cross the Swift/C boundary.
typedef struct SerenaNativeWeb SerenaNativeWeb;
typedef struct {
  uintptr_t token;
  void (*release)(uintptr_t token);
  /// WebView2 arms the next main-frame decision on its STA. NULL revokes an unmatched load.
  void (*prepare_html)(uintptr_t token, const char *html);
  bool (*navigation)(uintptr_t token, const char *url, bool is_main_frame);
  void (*changed)(uintptr_t token, const char *url, const char *title, bool loading,
                  bool can_back, bool can_forward, const char *error);
  void (*evaluated)(uintptr_t token, uint64_t operation, const char *json);
} SerenaWebCallbacks;

enum { SERENA_WEB_WIN32 = 1, SERENA_WEB_X11 = 2, SERENA_WEB_WAYLAND = 3 };
enum {
  SERENA_WEB_BACK = 1, SERENA_WEB_FORWARD, SERENA_WEB_RELOAD, SERENA_WEB_STOP,
  SERENA_WEB_ZOOM, SERENA_WEB_HIDE
};

#if defined(__linux__)
/// Optional Thread 0 Wayland setup, before SDL_Init, and bounded GLib integration.
uintptr_t serena_web_wayland_display(void);
bool serena_web_pump(void);
/// Release pending native children on the owner, without dispatching unrelated events.
void serena_web_drain_retired(void);
#elif defined(_WIN32)
bool serena_web_probe_windows(void);
/// Borrowed until the next WebView2 creation attempt on the calling thread.
const char *serena_web_creation_error_windows(void);
#endif

/// Takes ownership of callbacks.token only on success. All other arguments are borrowed.
SerenaNativeWeb *serena_web_create(int backend, uintptr_t display, uintptr_t parent,
                                   bool javascript, const char *user_agent,
                                   SerenaWebCallbacks callbacks);
void serena_web_place(SerenaNativeWeb *, int x, int y, int width, int height,
                      int offset_x, int offset_y, int viewport_width, int viewport_height,
                      bool visible);
/// Exclude the parent compositor's foreground from browser painting and hit testing.
typedef struct { int x, y, width, height; } SerenaWebBand;
void serena_web_compose(SerenaNativeWeb *, int width, int height, const SerenaWebBand *, size_t);
/// Query the native clipping window's region at a point in its local coordinates.
bool serena_web_contains(SerenaNativeWeb *, int x, int y);
/// Read back the allocated page bounds in the clipping window's coordinate space.
typedef struct { int x, y, width, height; bool mapped; } SerenaWebViewport;
SerenaWebViewport serena_web_viewport(SerenaNativeWeb *);
bool serena_web_load(SerenaNativeWeb *, const char *uri, const char *html);
void serena_web_command(SerenaNativeWeb *, int command, double value);
void serena_web_evaluate(SerenaNativeWeb *, const char *script, uint64_t operation);
void serena_web_destroy(SerenaNativeWeb *);
#endif
