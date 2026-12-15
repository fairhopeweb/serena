#include "CSerenaWebView.h"
#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN 1
#include <windows.h>
#include <objbase.h>
#include <stdlib.h>
#include <stdio.h>
#include <stdatomic.h>
#include <wchar.h>
#include <string.h>

// WebView2 uses immutable COM interfaces. These slots refer to the original interfaces
// (WebView2.h 1.0.2210.55). Never assume a later interface is present without QueryInterface.
typedef struct Object { void **methods; } Object;
#define METHOD(o, n, ...) ((HRESULT (STDMETHODCALLTYPE *)(Object *, __VA_ARGS__))(o)->methods[n])
#define SIMPLE(o, n) ((HRESULT (STDMETHODCALLTYPE *)(Object *))(o)->methods[n])(o)
static void retain(Object *o) {
  ((ULONG (STDMETHODCALLTYPE *)(Object *))o->methods[1])(o);
}
static void release(Object *o) {
  if (o) ((ULONG (STDMETHODCALLTYPE *)(Object *))o->methods[2])(o);
}

enum {
  SETTINGS = 3, SOURCE = 4, NAVIGATE = 5, HTML = 6, START = 7, DONE = 15, FRAME_START = 17,
  SCRIPT = 29, RELOAD = 31, CAN_BACK = 38, CAN_FORWARD = 39, BACK = 40, FORWARD = 41,
  STOP = 43, POPUP = 44, TITLE_CHANGED = 46, TITLE = 48
};
enum { VISIBLE = 4, BOUNDS = 6, ZOOM = 8, CLOSE = 24, CORE = 25 };
enum { ENVIRONMENT, CONTROLLER, STARTING, COMPLETED, EVALUATED, NEW_WINDOW, TITLE_EVENT };
static const GUID callback_iids[] = {
  {0x4e8a3389,0xc9d8,0x4bd2,{0xb6,0xb5,0x12,0x4f,0xee,0x6c,0xc1,0x4d}},
  {0x6c4819f3,0xc9b7,0x4260,{0x81,0x27,0xc9,0xf5,0xbd,0xe7,0xf6,0x8c}},
  {0x9adbe429,0xf36d,0x432b,{0x9d,0xdc,0xf8,0x88,0x1f,0xbd,0x76,0xe3}},
  {0xd33a35bf,0x1c49,0x4f98,{0x93,0xab,0x00,0x6e,0x05,0x33,0xfe,0x1c}},
  {0x49511172,0xcc67,0x4bca,{0x99,0x23,0x13,0x71,0x12,0xf4,0xc4,0xcc}},
  {0xd4c185fe,0xc81c,0x4989,{0x97,0xaf,0x2d,0x3f,0xa7,0xab,0x56,0x51}},
  {0xf5f2b923,0x953e,0x4042,{0x9f,0x95,0xf3,0xa1,0x18,0xe1,0xaf,0xd4}}
};
static const GUID unknown_iid = {0,0,0,{0xc0,0,0,0,0,0,0,0x46}};
static const GUID settings2_iid =
  {0xee9a0f68,0xf46c,0x4e32,{0xac,0x23,0xef,0x8c,0xac,0x22,0x4d,0x2a}};

typedef struct EventToken { INT64 value; } EventToken;
typedef struct Action {
  int kind;
  double number;
  uint64_t operation, placement;
  wchar_t *text;
  struct Action *next;
} Action;
enum { LOAD_URI = 100, LOAD_HTML, EVAL, DISPATCH = WM_APP + 143 };
struct SerenaNativeWeb {
  LONG refs;
  SRWLOCK lock;
  HWND frame;
  _Atomic bool closed;
  _Atomic uint64_t placement;
  bool javascript, visible, loading, failed;
  RECT bounds;
  Object *controller, *core;
  wchar_t *agent;
  Action *head, *tail;
  SerenaWebCallbacks callbacks;
};
typedef struct Callback {
  const void *const *methods;
  LONG refs;
  SerenaNativeWeb *web;
  int kind;
  uint64_t operation;
  bool is_frame;
} Callback;

static wchar_t *widen(const char *utf8) {
  if (!utf8) return NULL;
  int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8, -1, NULL, 0);
  if (!count) return NULL;
  wchar_t *wide = calloc((size_t)count, sizeof(wchar_t));
  if (!wide) return NULL;
  if (MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8, -1, wide, count)) return wide;
  free(wide);
  return NULL;
}
static char *narrow(const wchar_t *wide) {
  if (!wide) return NULL;
  int n = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, wide, -1, NULL, 0, NULL, NULL);
  char *result = n > 0 ? malloc((size_t)n) : NULL;
  if (!result) return NULL;
  if (WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, wide, -1, result, n, NULL, NULL))
    return result;
  free(result);
  return NULL;
}
static char *string_property(Object *o, int slot) {
  LPWSTR text = NULL;
  if (FAILED(METHOD(o, slot, LPWSTR *)(o, &text))) return NULL;
  char *utf8 = narrow(text);
  CoTaskMemFree(text);
  return utf8;
}
static void drop(SerenaNativeWeb *web) {
  if (InterlockedDecrement(&web->refs)) return;
  if (web->callbacks.token) web->callbacks.release(web->callbacks.token);
  free(web->agent);
  free(web);
}
static ULONG STDMETHODCALLTYPE callback_add(Callback *cb) {
  return (ULONG)InterlockedIncrement(&cb->refs);
}
static ULONG STDMETHODCALLTYPE callback_release(Callback *cb) {
  LONG refs = InterlockedDecrement(&cb->refs);
  if (!refs) {
    drop(cb->web);
    free(cb);
  }
  return (ULONG)refs;
}
static HRESULT STDMETHODCALLTYPE callback_query(Callback *cb, REFIID iid, void **output) {
  if (!output) return E_POINTER;
  *output = NULL;
  if (memcmp(iid, &unknown_iid, sizeof(GUID)) &&
      memcmp(iid, &callback_iids[cb->kind], sizeof(GUID))) return E_NOINTERFACE;
  *output = cb;
  callback_add(cb);
  return S_OK;
}

static void notify(SerenaNativeWeb *web, const char *error) {
  if (!web->frame || web->closed) return;
  Object *core = web->core;
  BOOL back = FALSE, forward = FALSE;
  char *url = NULL, *title = NULL;
  if (core) {
    url = string_property(core, SOURCE);
    title = string_property(core, TITLE);
    METHOD(core, CAN_BACK, BOOL *)(core, &back);
    METHOD(core, CAN_FORWARD, BOOL *)(core, &forward);
  }
  web->callbacks.changed(web->callbacks.token, url, title, web->loading, back, forward, error);
  free(url);
  free(title);
}

static HRESULT STDMETHODCALLTYPE event(Callback *cb, Object *sender, Object *args) {
  SerenaNativeWeb *web = cb->web;
  if (cb->kind == NEW_WINDOW) return METHOD(args, 6, BOOL)(args, TRUE);
  if (cb->kind == STARTING) {
    char *url = string_property(args, 3);
    BOOL redirected = FALSE;
    if (!cb->is_frame && (!url || FAILED(METHOD(args, 5, BOOL *)(args, &redirected)) || redirected))
      web->callbacks.prepare_html(web->callbacks.token, NULL);
    bool allowed = !web->closed && web->frame && url &&
                   web->callbacks.navigation(web->callbacks.token, url, !cb->is_frame);
    if (!allowed) {
      METHOD(args, 8, BOOL)(args, TRUE);
      if (!cb->is_frame) {
        const char *reason = !url ? "WebView2 navigation URI unavailable" :
          !_strnicmp(url, "data:", 5) ? "WebView2 data navigation blocked" :
          "WebView2 navigation blocked";
        notify(web, reason);
      }
    } else if (!cb->is_frame) {
      web->loading = true;
      notify(web, NULL);
    }
    free(url);
  } else if (cb->kind == COMPLETED) {
    BOOL success = FALSE;
    METHOD(args, 3, BOOL *)(args, &success);
    web->loading = false;
    notify(web, success ? NULL : "WebView2 navigation failed");
  } else {
    notify(web, NULL);
  }
  (void)sender;
  return S_OK;
}

static HRESULT STDMETHODCALLTYPE created(Callback *, HRESULT, Object *);
static HRESULT STDMETHODCALLTYPE evaluated(Callback *cb, HRESULT code, LPCWSTR result) {
  SerenaNativeWeb *web = cb->web;
  if (!web->closed && web->frame) {
    char *json = SUCCEEDED(code) ? narrow(result) : NULL;
    web->callbacks.evaluated(web->callbacks.token, cb->operation, json);
    free(json);
  }
  return S_OK;
}
static Callback *callback(SerenaNativeWeb *web, int kind) {
  static const void *const events[] = {callback_query, callback_add, callback_release, event};
  static const void *const ready[] = {callback_query, callback_add, callback_release, created};
  static const void *const script[] = {callback_query, callback_add, callback_release, evaluated};
  Callback *cb = calloc(1, sizeof(*cb));
  if (!cb) return NULL;
  cb->methods = kind <= CONTROLLER ? ready : kind == EVALUATED ? script : events;
  cb->kind = kind;
  cb->refs = 1;
  cb->web = web;
  InterlockedIncrement(&web->refs);
  return cb;
}
// Copy before leaving the owner thread. Neither URLs nor user data paths enter the diagnostic.
static _Thread_local char creation_error[160];
const char *serena_web_creation_error_windows(void) { return creation_error; }
static SerenaNativeWeb *fail_creation(const char *stage, HRESULT hr) {
  snprintf(creation_error, sizeof(creation_error), "WebView2 %s failed (HRESULT 0x%08lX)",
           stage, (unsigned long)hr);
  return NULL;
}
static HRESULT system_error(void) {
  DWORD code = GetLastError();
  return code ? HRESULT_FROM_WIN32(code) : E_FAIL;
}
static HRESULT subscribe(SerenaNativeWeb *web, int slot, int kind) {
  Callback *cb = callback(web, kind);
  if (!cb) return E_OUTOFMEMORY;
  cb->is_frame = slot == FRAME_START;
  EventToken token;
  HRESULT hr = METHOD(web->core, slot, Callback *, EventToken *)(web->core, cb, &token);
  callback_release(cb);
  return hr;
}
static HRESULT configure(SerenaNativeWeb *web, Object *controller) {
  retain(controller);
  web->controller = controller;
  HRESULT hr = METHOD(controller, CORE, Object **)(controller, &web->core);
  if (FAILED(hr)) return hr;
  Object *settings = NULL;
  hr = METHOD(web->core, SETTINGS, Object **)(web->core, &settings);
  if (FAILED(hr)) return hr;
  hr = METHOD(settings, 4, BOOL)(settings, web->javascript);
  if (SUCCEEDED(hr)) hr = METHOD(settings, 6, BOOL)(settings, FALSE);
  if (SUCCEEDED(hr)) hr = METHOD(settings, 16, BOOL)(settings, FALSE);
  if (SUCCEEDED(hr) && web->agent) {
    Object *extended = NULL;
    hr = METHOD(settings, 0, REFIID, Object **)(settings, &settings2_iid, &extended);
    if (SUCCEEDED(hr)) {
      hr = METHOD(extended, 22, LPCWSTR)(extended, web->agent);
      release(extended);
    }
  }
  release(settings);
  if (SUCCEEDED(hr)) hr = subscribe(web, START, STARTING);
  if (SUCCEEDED(hr)) hr = subscribe(web, FRAME_START, STARTING);
  if (SUCCEEDED(hr)) hr = subscribe(web, DONE, COMPLETED);
  if (SUCCEEDED(hr)) hr = subscribe(web, POPUP, NEW_WINDOW);
  if (SUCCEEDED(hr)) hr = subscribe(web, TITLE_CHANGED, TITLE_EVENT);
  return hr;
}
static void layout(SerenaNativeWeb *web) {
  if (!web->controller || web->failed) return;
  METHOD(web->controller, BOUNDS, RECT)(web->controller, web->bounds);
  METHOD(web->controller, VISIBLE, BOOL)(web->controller, web->visible);
}
static HRESULT STDMETHODCALLTYPE created(Callback *cb, HRESULT code, Object *object) {
  SerenaNativeWeb *web = cb->web;
  if (!web->frame || web->closed) return S_OK;
  const char *stage = cb->kind == ENVIRONMENT ? "environment callback" : "controller callback";
  if (SUCCEEDED(code) && !object) code = E_POINTER;
  if (SUCCEEDED(code) && cb->kind == ENVIRONMENT) {
    Callback *next = callback(web, CONTROLLER);
    stage = "CreateCoreWebView2Controller";
    code = next ? METHOD(object, 3, HWND, Callback *)(object, web->frame, next) : E_OUTOFMEMORY;
    if (next) callback_release(next);
    if (SUCCEEDED(code)) return S_OK;
  } else if (SUCCEEDED(code)) {
    stage = "controller configuration";
    code = configure(web, object);
    if (SUCCEEDED(code)) layout(web);
  }
  web->failed = FAILED(code);
  if (web->failed) {
    fail_creation(stage, code);
    notify(web, creation_error);
  }
  PostMessageW(web->frame, DISPATCH, 0, 0);
  return S_OK;
}

static void perform(SerenaNativeWeb *web, Action *action) {
  Object *core = web->core;
  HRESULT hr = E_FAIL;
  if (core && !web->failed && !web->closed) {
    // Bind permission to the dispatched document, never to a queued or superseded load.
    if (action->kind == LOAD_URI || action->kind == SERENA_WEB_BACK ||
        action->kind == SERENA_WEB_FORWARD || action->kind == SERENA_WEB_RELOAD ||
        action->kind == SERENA_WEB_STOP)
      web->callbacks.prepare_html(web->callbacks.token, NULL);
    switch (action->kind) {
    case LOAD_URI: hr = METHOD(core, NAVIGATE, LPCWSTR)(core, action->text); break;
    case LOAD_HTML: {
      char *html = narrow(action->text);
      web->callbacks.prepare_html(web->callbacks.token, html);
      if (!html) break;
      free(html);
      hr = METHOD(core, HTML, LPCWSTR)(core, action->text);
      if (FAILED(hr)) web->callbacks.prepare_html(web->callbacks.token, NULL);
      break;
    }
    case SERENA_WEB_BACK: hr = SIMPLE(core, BACK); break;
    case SERENA_WEB_FORWARD: hr = SIMPLE(core, FORWARD); break;
    case SERENA_WEB_RELOAD: hr = SIMPLE(core, RELOAD); break;
    case SERENA_WEB_STOP: hr = SIMPLE(core, STOP); break;
    case SERENA_WEB_ZOOM:
      hr = METHOD(web->controller, ZOOM, double)(web->controller, action->number);
      break;
    case SERENA_WEB_HIDE:
      hr = S_OK;
      if (action->placement != atomic_load(&web->placement)) break;
      web->visible = false;
      layout(web);
      ShowWindow(web->frame, SW_HIDE);
      break;
    case EVAL: {
      Callback *cb = callback(web, EVALUATED);
      if (!cb) break;
      cb->operation = action->operation;
      hr = METHOD(core, SCRIPT, LPCWSTR, Callback *)(core, action->text, cb);
      callback_release(cb);
      break;
    }
    }
  }
  if (FAILED(hr) && !web->closed) {
    if (action->kind == EVAL)
      web->callbacks.evaluated(web->callbacks.token, action->operation, NULL);
    else if (!web->failed) notify(web, "WebView2 command failed");
  }
  free(action->text);
  free(action);
}

static void drain(SerenaNativeWeb *web) {
  AcquireSRWLockExclusive(&web->lock);
  Action *action = web->head;
  web->head = web->tail = NULL;
  ReleaseSRWLockExclusive(&web->lock);
  while (action) {
    Action *next = action->next;
    perform(web, action);
    action = next;
  }
}

static LRESULT CALLBACK window_proc(HWND window, UINT msg, WPARAM wparam, LPARAM lparam) {
  SerenaNativeWeb *web = (SerenaNativeWeb *)GetWindowLongPtrW(window, GWLP_USERDATA);
  if (msg == WM_NCCREATE) {
    web = (SerenaNativeWeb *)((CREATESTRUCTW *)lparam)->lpCreateParams;
    InterlockedIncrement(&web->refs);
    SetWindowLongPtrW(window, GWLP_USERDATA, (LONG_PTR)web);
    web->frame = window;
  }
  if (web && msg == DISPATCH) {
    if (web->closed) DestroyWindow(window);
    else if (web->core || web->failed) drain(web);
    return 0;
  }
  if (web && msg == WM_NCDESTROY) {
    SetWindowLongPtrW(window, GWLP_USERDATA, 0);
    AcquireSRWLockExclusive(&web->lock);
    web->closed = true;
    web->frame = NULL;
    ReleaseSRWLockExclusive(&web->lock);
    drain(web);
    if (web->controller) SIMPLE(web->controller, CLOSE);
    release(web->core);
    release(web->controller);
    web->core = web->controller = NULL;
    drop(web);
    CoUninitialize();
  }
  return DefWindowProcW(window, msg, wparam, lparam);
}

// The child HWND is also the STA dispatcher. No nested message loop or cross-thread COM access.
static const wchar_t class_name[] = L"SerenaWebView2Frame";
static INIT_ONCE once = INIT_ONCE_STATIC_INIT;
typedef HRESULT (STDAPICALLTYPE *Factory)(LPCWSTR, LPCWSTR, Object *, Callback *);
static Factory factory;
static BOOL CALLBACK load_runtime(PINIT_ONCE once_ptr, PVOID parameter, PVOID *context) {
  (void)once_ptr; (void)parameter; (void)context;
  HMODULE library = LoadLibraryExW(L"WebView2Loader.dll", NULL,
                                    LOAD_LIBRARY_SEARCH_DEFAULT_DIRS);
  if (!library) {
    fail_creation("LoadLibraryExW(WebView2Loader.dll)", system_error());
    return FALSE;
  }
  factory = (Factory)GetProcAddress(library, "CreateCoreWebView2EnvironmentWithOptions");
  WNDCLASSW window_class = {0};
  window_class.hInstance = GetModuleHandleW(NULL);
  window_class.lpfnWndProc = window_proc;
  window_class.lpszClassName = class_name;
  if (factory && RegisterClassW(&window_class)) return TRUE;
  fail_creation(factory ? "RegisterClassW" : "GetProcAddress",
                factory ? system_error() : HRESULT_FROM_WIN32(ERROR_PROC_NOT_FOUND));
  factory = NULL;
  FreeLibrary(library);
  return FALSE;
}
bool serena_web_probe_windows(void) {
  return InitOnceExecuteOnce(&once, load_runtime, NULL, NULL);
}
SerenaNativeWeb *serena_web_create(int backend, uintptr_t display, uintptr_t parent,
                                   bool javascript, const char *agent,
                                   SerenaWebCallbacks callbacks) {
  (void)display;
  creation_error[0] = 0;
  if (backend != SERENA_WEB_WIN32 || !parent) return fail_creation("parent handle", E_INVALIDARG);
  DWORD owner = GetWindowThreadProcessId((HWND)parent, NULL);
  if (!owner) return fail_creation("GetWindowThreadProcessId", system_error());
  if (owner != GetCurrentThreadId())
    return fail_creation("window owner thread", RPC_E_WRONG_THREAD);
  if (!serena_web_probe_windows()) return NULL;
  SerenaNativeWeb *web = calloc(1, sizeof(*web));
  if (!web) return fail_creation("allocation", E_OUTOFMEMORY);
  web->refs = 1;
  atomic_init(&web->closed, false);
  atomic_init(&web->placement, 0);
  web->agent = widen(agent);
  web->javascript = javascript;
  if (agent && !web->agent) {
    drop(web);
    return fail_creation("user-agent conversion", E_INVALIDARG);
  }
  HRESULT apartment = CoInitializeEx(NULL, COINIT_APARTMENTTHREADED);
  if (FAILED(apartment)) {
    drop(web);
    return fail_creation("CoInitializeEx(STA)", apartment);
  }
  HWND frame = CreateWindowExW(0, class_name, L"", WS_CHILD | WS_CLIPCHILDREN | WS_CLIPSIBLINGS,
                               0, 0, 1, 1, (HWND)parent, NULL, GetModuleHandleW(NULL), web);
  if (!frame) {
    HRESULT hr = system_error();
    if (!web->closed) CoUninitialize();
    drop(web);
    return fail_creation("CreateWindowExW", hr);
  }
  web->callbacks = callbacks;
  Callback *cb = callback(web, ENVIRONMENT);
  HRESULT hr = cb ? factory(NULL, NULL, NULL, cb) : E_OUTOFMEMORY;
  if (cb) callback_release(cb);
  if (FAILED(hr)) {
    web->callbacks.token = 0;
    DestroyWindow(frame);
    drop(web);
    return fail_creation("CreateCoreWebView2EnvironmentWithOptions", hr);
  }
  return web;
}
static bool enqueue(SerenaNativeWeb *web, int kind, const char *text, double number,
                    uint64_t operation) {
  Action *action = calloc(1, sizeof(*action));
  if (!action) return false;
  action->placement = atomic_load(&web->placement);
  action->kind = kind;
  action->number = number;
  action->operation = operation;
  action->text = widen(text);
  AcquireSRWLockExclusive(&web->lock);
  if (web->closed || !web->frame || (text && !action->text) ||
      !PostMessageW(web->frame, DISPATCH, 0, 0)) {
    ReleaseSRWLockExclusive(&web->lock);
    free(action->text);
    free(action);
    return false;
  }
  if (web->tail) web->tail->next = action;
  else web->head = action;
  web->tail = action;
  ReleaseSRWLockExclusive(&web->lock);
  return true;
}
void serena_web_place(SerenaNativeWeb *web, int x, int y, int width, int height,
                      int offset_x, int offset_y, int viewport_width, int viewport_height,
                      bool visible) {
  if (!web->frame || web->closed) return;
  atomic_fetch_add(&web->placement, 1);
  web->visible = visible && width > 0 && height > 0;
  web->bounds = (RECT){-offset_x, -offset_y, viewport_width - offset_x,
                       viewport_height - offset_y};
  SetWindowPos(web->frame, HWND_TOP, x, y, width, height, SWP_NOACTIVATE |
               (web->visible ? SWP_SHOWWINDOW : SWP_HIDEWINDOW));
  layout(web);
}
void serena_web_compose(SerenaNativeWeb *web, int width, int height,
                         const SerenaWebBand *bands, size_t count) {
  if (!web->frame || web->closed) return;
  if (!count) {
    SetWindowRgn(web->frame, NULL, TRUE);
    return;
  }
  HRGN visible = CreateRectRgn(0, 0, width, height);
  if (!visible) return;
  for (size_t i = 0; i < count; ++i) {
    const SerenaWebBand b = bands[i];
    HRGN cutout = CreateRectRgn(b.x, b.y, b.x + b.width, b.y + b.height);
    if (!cutout) continue;
    CombineRgn(visible, visible, cutout, RGN_DIFF);
    DeleteObject(cutout);
  }
  // On success, ownership passes to the window manager.
  if (!SetWindowRgn(web->frame, visible, TRUE)) DeleteObject(visible);
}
bool serena_web_contains(SerenaNativeWeb *web, int x, int y) {
  if (!web->frame || web->closed) return false;
  RECT bounds;
  if (!GetClientRect(web->frame, &bounds) || !PtInRect(&bounds, (POINT){x, y})) return false;
  HRGN region = CreateRectRgn(0, 0, 0, 0);
  if (!region) return false;
  // GetWindowRgn returns ERROR when the window has its natural rectangular extent.
  bool hit = GetWindowRgn(web->frame, region) == ERROR || PtInRegion(region, x, y);
  DeleteObject(region);
  return hit;
}
SerenaWebViewport serena_web_viewport(SerenaNativeWeb *web) {
  SerenaWebViewport result = {0};
  if (!web->controller || !web->frame || web->closed) return result;
  RECT bounds = {0};
  BOOL visible = FALSE;
  METHOD(web->controller, BOUNDS - 1, RECT *)(web->controller, &bounds);
  METHOD(web->controller, VISIBLE - 1, BOOL *)(web->controller, &visible);
  result.x = bounds.left;
  result.y = bounds.top;
  result.width = bounds.right - bounds.left;
  result.height = bounds.bottom - bounds.top;
  result.mapped = visible && IsWindowVisible(web->frame);
  return result;
}
bool serena_web_load(SerenaNativeWeb *web, const char *uri, const char *html) {
  return enqueue(web, html ? LOAD_HTML : LOAD_URI, html ? html : uri, 0, 0);
}
void serena_web_command(SerenaNativeWeb *web, int command, double value) {
  enqueue(web, command, NULL, value, 0);
}
void serena_web_evaluate(SerenaNativeWeb *web, const char *script, uint64_t operation) {
  if (!enqueue(web, EVAL, script, 0, operation))
    web->callbacks.evaluated(web->callbacks.token, operation, NULL);
}
void serena_web_destroy(SerenaNativeWeb *web) {
  AcquireSRWLockExclusive(&web->lock);
  web->closed = true;
  HWND frame = web->frame;
  if (frame) PostMessageW(frame, DISPATCH, 0, 0);
  ReleaseSRWLockExclusive(&web->lock);
  drop(web);
}
#endif
