#include "include/cserena_sdl3_bridge.h"
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#if __has_include("csdl3bin.h")
#include "csdl3bin.h"

typedef struct SerenaSDL3SymEntry {
  const char *name;
  const void *addr;
} SerenaSDL3SymEntry;

#define SERENA_SDL3_SYM(fn) { #fn, (const void *)(uintptr_t)&fn }

static const SerenaSDL3SymEntry kSerenaSDL3Symbols[] = {
  SERENA_SDL3_SYM(SDL_Init),
  SERENA_SDL3_SYM(SDL_Quit),
  SERENA_SDL3_SYM(SDL_GetVersion),
  SERENA_SDL3_SYM(SDL_GetError),
  SERENA_SDL3_SYM(SDL_GetCurrentVideoDriver),
  SERENA_SDL3_SYM(SDL_SetHintWithPriority),
  SERENA_SDL3_SYM(SDL_GetHint),
  SERENA_SDL3_SYM(SDL_GetKeyFromScancode),
  SERENA_SDL3_SYM(SDL_CreateWindow),
  SERENA_SDL3_SYM(SDL_DestroyWindow),
  SERENA_SDL3_SYM(SDL_GetWindowID),
  SERENA_SDL3_SYM(SDL_GetWindowSize),
  SERENA_SDL3_SYM(SDL_SetWindowSize),
  SERENA_SDL3_SYM(SDL_GetWindowPosition),
  SERENA_SDL3_SYM(SDL_SetWindowPosition),
  SERENA_SDL3_SYM(SDL_GetWindowSizeInPixels),
  SERENA_SDL3_SYM(SDL_GetWindowDisplayScale),
  SERENA_SDL3_SYM(SDL_SetWindowTitle),
  SERENA_SDL3_SYM(SDL_ShowWindow),
  SERENA_SDL3_SYM(SDL_HideWindow),
  SERENA_SDL3_SYM(SDL_GetWindowFlags),
  SERENA_SDL3_SYM(SDL_GetWindowProperties),
  SERENA_SDL3_SYM(SDL_GetGlobalProperties),
  SERENA_SDL3_SYM(SDL_SetPointerProperty),
  SERENA_SDL3_SYM(SDL_GetPointerProperty),
  SERENA_SDL3_SYM(SDL_GetNumberProperty),
  SERENA_SDL3_SYM(SDL_GetSystemTheme),
  SERENA_SDL3_SYM(SDL_PollEvent),
  SERENA_SDL3_SYM(SDL_WaitEventTimeout),
  SERENA_SDL3_SYM(SDL_HasEvents),
  SERENA_SDL3_SYM(SDL_RegisterEvents),
  SERENA_SDL3_SYM(SDL_PushEvent),
  SERENA_SDL3_SYM(SDL_GetTicksNS),
  SERENA_SDL3_SYM(SDL_ClearComposition),
  SERENA_SDL3_SYM(SDL_StartTextInput),
  SERENA_SDL3_SYM(SDL_StopTextInput),
  SERENA_SDL3_SYM(SDL_SetTextInputArea),
  SERENA_SDL3_SYM(SDL_GetClipboardText),
  SERENA_SDL3_SYM(SDL_GetClipboardData),
  SERENA_SDL3_SYM(SDL_SetClipboardData),
  SERENA_SDL3_SYM(SDL_HasClipboardData),
  SERENA_SDL3_SYM(SDL_GetClipboardMimeTypes),
  SERENA_SDL3_SYM(SDL_ClearClipboardData),
  SERENA_SDL3_SYM(SDL_SetClipboardText),
  SERENA_SDL3_SYM(SDL_free),
  SERENA_SDL3_SYM(SDL_CreateSystemCursor),
  SERENA_SDL3_SYM(SDL_SetCursor),
  SERENA_SDL3_SYM(SDL_DestroyCursor),
  SERENA_SDL3_SYM(SDL_SetWindowMinimumSize),
  SERENA_SDL3_SYM(SDL_SetWindowMaximumSize),
  SERENA_SDL3_SYM(SDL_SetWindowResizable),
  SERENA_SDL3_SYM(SDL_GetWindowSafeArea),
  SERENA_SDL3_SYM(SDL_SetWindowHitTest),
  SERENA_SDL3_SYM(SDL_AddEventWatch),
  SERENA_SDL3_SYM(SDL_RemoveEventWatch),
  SERENA_SDL3_SYM(SDL_RaiseWindow),
  SERENA_SDL3_SYM(SDL_SetWindowFullscreen),
  SERENA_SDL3_SYM(SDL_SetWindowOpacity),
  SERENA_SDL3_SYM(SDL_RestoreWindow),
  SERENA_SDL3_SYM(SDL_GetDisplayForWindow),
  SERENA_SDL3_SYM(SDL_GetGlobalMouseState),
  SERENA_SDL3_SYM(SDL_GetDisplays),
  SERENA_SDL3_SYM(SDL_GetDisplayBounds),
  SERENA_SDL3_SYM(SDL_GetDisplayUsableBounds),
#if defined(__APPLE__)
  SERENA_SDL3_SYM(SDL_CreateWindowWithProperties),
  SERENA_SDL3_SYM(SDL_CreateProperties),
  SERENA_SDL3_SYM(SDL_DestroyProperties),
  SERENA_SDL3_SYM(SDL_SetNumberProperty),
  SERENA_SDL3_SYM(SDL_Metal_CreateView),
  SERENA_SDL3_SYM(SDL_Metal_GetLayer),
  SERENA_SDL3_SYM(SDL_Metal_DestroyView),
#endif
};

const void *serena_sdl3_bundled_symbol(const char *name) {
  if (!name) {
    return NULL;
  }
  const size_t count = sizeof(kSerenaSDL3Symbols) / sizeof(kSerenaSDL3Symbols[0]);
  for (size_t i = 0; i < count; ++i) {
    if (strcmp(kSerenaSDL3Symbols[i].name, name) == 0) {
      return kSerenaSDL3Symbols[i].addr;
    }
  }
  return NULL;
}
#else
const void *serena_sdl3_bundled_symbol(const char *name) {
  (void)name;
  return NULL;
}
#endif
