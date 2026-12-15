#ifndef SERENA_CSDL3_H_
#define SERENA_CSDL3_H_

/*
 * Header-only SDL3 C ABI subset (verified against SDL 3.0-3.4 ABI).
 * Zero link-time dependency: Serena loads libSDL3.{dylib,so.0} dynamically
 * via dlopen/dlsym inside @safe leaf types.
 */

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef uint32_t SerenaSDLInitFlags;
typedef uint64_t SerenaSDLWindowFlags;
typedef uint32_t SerenaSDLWindowID;
typedef uint32_t SerenaSDLPropertiesID;
typedef uint32_t SerenaSDLEventType;
typedef uint32_t SerenaSDLKeycode;
typedef uint32_t SerenaSDLScancode;
typedef uint16_t SerenaSDLKeymod;
typedef uint32_t SerenaSDLMouseButtonFlags;

enum {
  SERENA_SDL_INIT_VIDEO = 0x00000020u
};

enum {
  SERENA_SDL_WINDOW_OCCLUDED = 0x00000004ull,
  SERENA_SDL_WINDOW_HIDDEN = 0x00000008ull,
  SERENA_SDL_WINDOW_BORDERLESS = 0x00000010ull,
  SERENA_SDL_WINDOW_RESIZABLE = 0x00000020ull,
  SERENA_SDL_WINDOW_MINIMIZED = 0x00000040ull,
  SERENA_SDL_WINDOW_INPUT_FOCUS = 0x00000200ull,
  SERENA_SDL_WINDOW_HIGH_PIXEL_DENSITY = 0x00002000ull,
  SERENA_SDL_WINDOW_ALWAYS_ON_TOP = 0x00010000ull,
  SERENA_SDL_WINDOW_UTILITY = 0x00020000ull,
  SERENA_SDL_WINDOW_VULKAN = 0x10000000ull,
  SERENA_SDL_WINDOW_METAL = 0x20000000ull,
  SERENA_SDL_WINDOW_TRANSPARENT = 0x40000000ull,
  SERENA_SDL_WINDOW_NOT_FOCUSABLE = 0x80000000ull
};

enum {
  SERENA_SDL_EVENT_QUIT = 0x100u,
  SERENA_SDL_EVENT_SYSTEM_THEME_CHANGED = 0x108u,
  SERENA_SDL_EVENT_WINDOW_SHOWN = 0x202u,
  SERENA_SDL_EVENT_WINDOW_HIDDEN = 0x203u,
  SERENA_SDL_EVENT_WINDOW_EXPOSED = 0x204u,
  SERENA_SDL_EVENT_WINDOW_RESIZED = 0x206u,
  SERENA_SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED = 0x207u,
  SERENA_SDL_EVENT_WINDOW_METAL_VIEW_RESIZED = 0x208u,
  SERENA_SDL_EVENT_WINDOW_MINIMIZED = 0x209u,
  SERENA_SDL_EVENT_WINDOW_RESTORED = 0x20Bu,
  SERENA_SDL_EVENT_WINDOW_MOUSE_ENTER = 0x20Cu,
  SERENA_SDL_EVENT_WINDOW_MOUSE_LEAVE = 0x20Du,
  SERENA_SDL_EVENT_WINDOW_FOCUS_GAINED = 0x20Eu,
  SERENA_SDL_EVENT_WINDOW_FOCUS_LOST = 0x20Fu,
  SERENA_SDL_EVENT_WINDOW_CLOSE_REQUESTED = 0x210u,
  SERENA_SDL_EVENT_WINDOW_DISPLAY_SCALE_CHANGED = 0x214u,
  SERENA_SDL_EVENT_WINDOW_OCCLUDED = 0x216u,
  SERENA_SDL_EVENT_KEY_DOWN = 0x300u,
  SERENA_SDL_EVENT_KEY_UP = 0x301u,
  SERENA_SDL_EVENT_TEXT_EDITING = 0x302u,
  SERENA_SDL_EVENT_TEXT_INPUT = 0x303u,
  SERENA_SDL_EVENT_MOUSE_MOTION = 0x400u,
  SERENA_SDL_EVENT_MOUSE_BUTTON_DOWN = 0x401u,
  SERENA_SDL_EVENT_MOUSE_BUTTON_UP = 0x402u,
  SERENA_SDL_EVENT_MOUSE_WHEEL = 0x403u,
  SERENA_SDL_EVENT_FINGER_DOWN = 0x700u,
  SERENA_SDL_EVENT_FINGER_UP = 0x701u,
  SERENA_SDL_EVENT_FINGER_CANCELED = 0x703u,
  SERENA_SDL_EVENT_PINCH_BEGIN = 0x710u,
  SERENA_SDL_EVENT_PINCH_UPDATE = 0x711u,
  SERENA_SDL_EVENT_PINCH_END = 0x712u,
  SERENA_SDL_EVENT_CLIPBOARD_UPDATE = 0x900u,
  SERENA_SDL_EVENT_DROP_FILE = 0x1000u,
  SERENA_SDL_EVENT_DROP_TEXT = 0x1001u,
  SERENA_SDL_EVENT_DROP_BEGIN = 0x1002u,
  SERENA_SDL_EVENT_DROP_COMPLETE = 0x1003u,
  SERENA_SDL_EVENT_DROP_POSITION = 0x1004u,
  SERENA_SDL_EVENT_USER = 0x8000u
};

enum {
  SERENA_SDL_SYSTEM_THEME_UNKNOWN = 0,
  SERENA_SDL_SYSTEM_THEME_LIGHT = 1,
  SERENA_SDL_SYSTEM_THEME_DARK = 2
};

enum {
  SERENA_SDL_SYSTEM_CURSOR_DEFAULT = 0,
  SERENA_SDL_SYSTEM_CURSOR_TEXT = 1,
  SERENA_SDL_SYSTEM_CURSOR_WAIT = 2,
  SERENA_SDL_SYSTEM_CURSOR_CROSSHAIR = 3,
  SERENA_SDL_SYSTEM_CURSOR_NWSE_RESIZE = 5,
  SERENA_SDL_SYSTEM_CURSOR_NESW_RESIZE = 6,
  SERENA_SDL_SYSTEM_CURSOR_EW_RESIZE = 7,
  SERENA_SDL_SYSTEM_CURSOR_NS_RESIZE = 8,
  SERENA_SDL_SYSTEM_CURSOR_MOVE = 9,
  SERENA_SDL_SYSTEM_CURSOR_NOT_ALLOWED = 10,
  SERENA_SDL_SYSTEM_CURSOR_POINTER = 11
};

enum {
  SERENA_SDL_KMOD_LSHIFT = 0x0001u,
  SERENA_SDL_KMOD_RSHIFT = 0x0002u,
  SERENA_SDL_KMOD_LCTRL = 0x0040u,
  SERENA_SDL_KMOD_RCTRL = 0x0080u,
  SERENA_SDL_KMOD_LALT = 0x0100u,
  SERENA_SDL_KMOD_RALT = 0x0200u,
  SERENA_SDL_KMOD_LGUI = 0x0400u,
  SERENA_SDL_KMOD_RGUI = 0x0800u
};

enum {
  SERENA_SDL_BUTTON_LEFT = 1u,
  SERENA_SDL_BUTTON_MIDDLE = 2u,
  SERENA_SDL_BUTTON_RIGHT = 3u,
  SERENA_SDL_BUTTON_X1 = 4u,
  SERENA_SDL_BUTTON_X2 = 5u
};

enum {
  SERENA_SDL_MOUSEWHEEL_NORMAL = 0u,
  SERENA_SDL_MOUSEWHEEL_FLIPPED = 1u
};

typedef struct SerenaSDLRect {
  int32_t x;
  int32_t y;
  int32_t w;
  int32_t h;
} SerenaSDLRect;

typedef struct SerenaSDLCommonEvent {
  uint32_t type;
  uint32_t reserved;
  uint64_t timestamp;
} SerenaSDLCommonEvent;

typedef struct SerenaSDLWindowEvent {
  uint32_t type;
  uint32_t reserved;
  uint64_t timestamp;
  SerenaSDLWindowID windowID;
  int32_t data1;
  int32_t data2;
} SerenaSDLWindowEvent;

typedef struct SerenaSDLKeyboardEvent {
  uint32_t type;
  uint32_t reserved;
  uint64_t timestamp;
  SerenaSDLWindowID windowID;
  uint32_t which;
  SerenaSDLScancode scancode;
  SerenaSDLKeycode key;
  SerenaSDLKeymod mod;
  uint16_t raw;
  bool down;
  bool repeat;
} SerenaSDLKeyboardEvent;

typedef struct SerenaSDLTextEditingEvent {
  uint32_t type;
  uint32_t reserved;
  uint64_t timestamp;
  SerenaSDLWindowID windowID;
  const char *text;
  int32_t start;
  int32_t length;
} SerenaSDLTextEditingEvent;

typedef struct SerenaSDLTextInputEvent {
  uint32_t type;
  uint32_t reserved;
  uint64_t timestamp;
  SerenaSDLWindowID windowID;
  const char *text;
} SerenaSDLTextInputEvent;

typedef struct SerenaSDLMouseMotionEvent {
  uint32_t type;
  uint32_t reserved;
  uint64_t timestamp;
  SerenaSDLWindowID windowID;
  uint32_t which;
  SerenaSDLMouseButtonFlags state;
  float x;
  float y;
  float xrel;
  float yrel;
} SerenaSDLMouseMotionEvent;

typedef struct SerenaSDLMouseButtonEvent {
  uint32_t type;
  uint32_t reserved;
  uint64_t timestamp;
  SerenaSDLWindowID windowID;
  uint32_t which;
  uint8_t button;
  bool down;
  uint8_t clicks;
  uint8_t padding;
  float x;
  float y;
} SerenaSDLMouseButtonEvent;

typedef struct SerenaSDLPinchFingerEvent {
  uint32_t type;
  uint32_t reserved;
  uint64_t timestamp;
  float scale;
  uint32_t windowID;
} SerenaSDLPinchFingerEvent;

typedef struct SerenaSDLMouseWheelEvent {
  uint32_t type;
  uint32_t reserved;
  uint64_t timestamp;
  SerenaSDLWindowID windowID;
  uint32_t which;
  float x;
  float y;
  uint32_t direction;
  float mouse_x;
  float mouse_y;
  int32_t integer_x;
  int32_t integer_y;
  uint32_t reserved_tail;
} SerenaSDLMouseWheelEvent;

typedef struct SerenaSDLTouchFingerEvent {
  uint32_t type;
  uint32_t reserved;
  uint64_t timestamp;
  uint64_t touchID;
  uint64_t fingerID;
  float x;
  float y;
  float dx;
  float dy;
  float pressure;
  SerenaSDLWindowID windowID;
} SerenaSDLTouchFingerEvent;

typedef struct SerenaSDLDropEvent {
  uint32_t type;
  uint32_t reserved;
  uint64_t timestamp;
  SerenaSDLWindowID windowID;
  float x;
  float y;
  const char *source;
  const char *data;
} SerenaSDLDropEvent;

typedef struct SerenaSDLUserEvent {
  uint32_t type;
  uint32_t reserved;
  uint64_t timestamp;
  SerenaSDLWindowID windowID;
  int32_t code;
  void *data1;
  void *data2;
} SerenaSDLUserEvent;

typedef union SerenaSDLEvent {
  uint32_t type;
  SerenaSDLCommonEvent common;
  SerenaSDLWindowEvent window;
  SerenaSDLKeyboardEvent key;
  SerenaSDLTextEditingEvent edit;
  SerenaSDLTextInputEvent text;
  SerenaSDLMouseMotionEvent motion;
  SerenaSDLMouseButtonEvent button;
  SerenaSDLMouseWheelEvent wheel;
  SerenaSDLPinchFingerEvent pinch;
  SerenaSDLTouchFingerEvent tfinger;
  SerenaSDLDropEvent drop;
  SerenaSDLUserEvent user;
  uint8_t padding[128];
} SerenaSDLEvent;

/* Function pointer typedefs for dynamic SDL3 dlsym loading. */
typedef bool (*SerenaSDLProcInit)(SerenaSDLInitFlags flags);
typedef void (*SerenaSDLProcQuit)(void);
typedef int32_t (*SerenaSDLProcGetVersion)(void);
typedef const char *(*SerenaSDLProcGetError)(void);
typedef const char *(*SerenaSDLProcGetCurrentVideoDriver)(void);
enum {
  SERENA_SDL_HINT_NORMAL = 1u,
  SERENA_SDL_HINT_OVERRIDE = 2u
};
typedef bool (*SerenaSDLProcSetHintWithPriority)(
    const char *name, const char *value, uint32_t priority);
typedef void *(*SerenaSDLProcCreateWindow)(
    const char *title,
    int32_t w,
    int32_t h,
    SerenaSDLWindowFlags flags);
typedef void (*SerenaSDLProcDestroyWindow)(void *window);
typedef SerenaSDLWindowID (*SerenaSDLProcGetWindowID)(void *window);
typedef bool (*SerenaSDLProcGetWindowSize)(void *window, int32_t *w, int32_t *h);
typedef bool (*SerenaSDLProcGetWindowSizeInPixels)(void *window, int32_t *w, int32_t *h);
typedef float (*SerenaSDLProcGetWindowDisplayScale)(void *window);
typedef bool (*SerenaSDLProcSetWindowTitle)(void *window, const char *title);
typedef bool (*SerenaSDLProcShowWindow)(void *window);
typedef bool (*SerenaSDLProcHideWindow)(void *window);
typedef SerenaSDLWindowFlags (*SerenaSDLProcGetWindowFlags)(void *window);
typedef SerenaSDLPropertiesID (*SerenaSDLProcGetWindowProperties)(void *window);
typedef SerenaSDLPropertiesID (*SerenaSDLProcGetGlobalProperties)(void);
typedef bool (*SerenaSDLProcSetPointerProperty)(
  SerenaSDLPropertiesID properties, const char *name, void *value);
typedef void *(*SerenaSDLProcGetPointerProperty)(
    SerenaSDLPropertiesID props,
    const char *name,
    void *defaultValue);
typedef int64_t (*SerenaSDLProcGetNumberProperty)(
    SerenaSDLPropertiesID props,
    const char *name,
    int64_t defaultValue);
typedef int32_t (*SerenaSDLProcGetSystemTheme)(void);
typedef bool (*SerenaSDLProcPollEvent)(SerenaSDLEvent *event);
typedef bool (*SerenaSDLProcWaitEventTimeout)(SerenaSDLEvent *event, int32_t timeoutMS);
typedef uint32_t (*SerenaSDLProcRegisterEvents)(int32_t numevents);
typedef bool (*SerenaSDLProcPushEvent)(SerenaSDLEvent *event);
typedef uint64_t (*SerenaSDLProcGetTicksNS)(void);
typedef bool (*SerenaSDLProcClearComposition)(void *window);
typedef bool (*SerenaSDLProcStartTextInput)(void *window);
typedef bool (*SerenaSDLProcStopTextInput)(void *window);
typedef bool (*SerenaSDLProcSetTextInputArea)(
    void *window,
    const SerenaSDLRect *rect,
    int32_t cursor);
typedef char *(*SerenaSDLProcGetClipboardText)(void);
typedef const void *(*SerenaSDLClipboardDataCallback)(void *, const char *, size_t *);
typedef void (*SerenaSDLClipboardCleanupCallback)(void *);
typedef bool (*SerenaSDLProcSetClipboardData)(SerenaSDLClipboardDataCallback,
                                              SerenaSDLClipboardCleanupCallback,
                                              void *, const char *const *, size_t);
typedef void *(*SerenaSDLProcGetClipboardData)(const char *, size_t *);
typedef bool (*SerenaSDLProcHasClipboardData)(const char *);
typedef char **(*SerenaSDLProcGetClipboardMimeTypes)(size_t *);
typedef bool (*SerenaSDLProcClearClipboardData)(void);
typedef bool (*SerenaSDLProcSetClipboardText)(const char *text);
typedef void (*SerenaSDLProcFree)(void *mem);
typedef void *(*SerenaSDLProcCreateSystemCursor)(int32_t id);
typedef bool (*SerenaSDLProcSetCursor)(void *cursor);
typedef void (*SerenaSDLProcDestroyCursor)(void *cursor);
typedef void *(*SerenaSDLProcMetalCreateView)(void *window);
typedef void *(*SerenaSDLProcMetalGetLayer)(void *view);
typedef void (*SerenaSDLProcMetalDestroyView)(void *view);

#endif /* SERENA_CSDL3_H_ */
