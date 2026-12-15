#if defined(_WIN32)
#include "include/display_observer.h"
#include <windows.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
  HANDLE stopped;
  HANDLE thread;
  uintptr_t token;
  SerenaDisplayChanged changed;
  int report_initial;
  int dispose_on_exit; /* accessed only by the listener thread */
  SerenaDisplayOptions previous;
} Observer;

static DWORD dword(const wchar_t *key, const wchar_t *name, DWORD fallback) {
  DWORD value, bytes = sizeof(value);
  LONG status = RegGetValueW(HKEY_CURRENT_USER, key, name, RRF_RT_REG_DWORD, NULL,
                             &value, &bytes);
  return status == ERROR_SUCCESS ? value : fallback;
}

static SerenaDisplayOptions snapshot(void) {
  HIGHCONTRASTW contrast = {sizeof(HIGHCONTRASTW), 0, NULL};
  BOOL animation = TRUE, reader = FALSE;
  SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof(contrast), &contrast, 0);
  SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &animation, 0);
  SystemParametersInfoW(SPI_GETSCREENREADER, 0, &reader, 0);
  int high = (contrast.dwFlags & HCF_HIGHCONTRASTON) != 0;
  DWORD transparent = dword(
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize", L"EnableTransparency", 1);
  DWORD accent = dword(L"Software\\Microsoft\\Windows\\DWM", L"AccentColor",
                        GetSysColor(COLOR_HIGHLIGHT));
  return (SerenaDisplayOptions){
    !animation, high || !transparent, high, reader != FALSE,
    0xff000000u | (GetRValue(accent) << 16) | (GetGValue(accent) << 8) | GetBValue(accent)
  };
}

static void destroy(Observer *o) {
  CloseHandle(o->thread);
  CloseHandle(o->stopped);
  free(o);
}

/* Wait for registry notifications instead of installing a competing window procedure.
 * Re-arm before reading to include updates arriving during the snapshot. */
static DWORD WINAPI dispatch(LPVOID user) {
  Observer *o = user;
  const wchar_t *paths[] = {
    L"Control Panel", L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes",
    L"Software\\Microsoft\\Windows\\DWM"
  };
  HANDLE events[4] = {o->stopped};
  HKEY keys[4] = {0};
  DWORD count = 1;
  for (size_t i = 0; i < 3; ++i) {
    if (RegOpenKeyExW(HKEY_CURRENT_USER, paths[i], 0, KEY_NOTIFY, &keys[count])) continue;
    events[count] = CreateEventW(NULL, FALSE, FALSE, NULL);
    if (!events[count] ||
        RegNotifyChangeKeyValue(keys[count], TRUE, REG_NOTIFY_CHANGE_LAST_SET,
                                events[count], TRUE)) {
      RegCloseKey(keys[count]);
      if (events[count]) CloseHandle(events[count]);
      continue;
    }
    count++;
  }
  if (o->report_initial) o->changed(o->token, o->previous);
  while (WaitForSingleObject(o->stopped, 0) == WAIT_TIMEOUT) {
    SerenaDisplayOptions next = snapshot();
    if (memcmp(&o->previous, &next, sizeof(next)) != 0) {
      o->previous = next;
      o->changed(o->token, next);
    }
    DWORD event = WaitForMultipleObjects(count, events, FALSE, INFINITE);
    if (event == WAIT_OBJECT_0 || event >= WAIT_OBJECT_0 + count) break;
    DWORD index = event - WAIT_OBJECT_0;
    if (RegNotifyChangeKeyValue(keys[index], TRUE, REG_NOTIFY_CHANGE_LAST_SET,
                                events[index], TRUE)) break;
  }
  for (DWORD i = 1; i < count; ++i) {
    RegCloseKey(keys[i]);
    CloseHandle(events[i]);
  }
  if (o->dispose_on_exit) destroy(o);
  return 0;
}

SerenaDisplayConnection serena_display_observe(uintptr_t token, int report_initial,
                                                SerenaDisplayChanged callback) {
  SerenaDisplayConnection connection = {0, snapshot()};
  Observer *o = calloc(1, sizeof(*o));
  if (!o) return connection;
  o->previous = connection.initial;
  o->token = token;
  o->changed = callback;
  o->report_initial = report_initial;
  o->stopped = CreateEventW(NULL, TRUE, FALSE, NULL);
  if (o->stopped) o->thread = CreateThread(NULL, 0, dispatch, o, 0, NULL);
  if (!o->thread) {
    if (o->stopped) CloseHandle(o->stopped);
    free(o);
    return connection;
  }
  connection.handle = (uintptr_t)o;
  return connection;
}

void serena_display_stop(uintptr_t handle) {
  Observer *o = (Observer *)handle;
  if (!o) return;
  SetEvent(o->stopped);
  /* A callback may release its own observer. Finish closing the registry
   * watches and the stop event after the callback returns. */
  if (GetCurrentThreadId() == GetThreadId(o->thread)) {
    o->dispose_on_exit = 1;
    return;
  }
  if (WaitForSingleObject(o->thread, INFINITE) == WAIT_OBJECT_0) destroy(o);
}
#endif
