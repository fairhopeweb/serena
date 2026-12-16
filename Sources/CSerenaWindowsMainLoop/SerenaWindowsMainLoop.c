#include "include/SerenaWindowsMainLoop.h"

#if defined(_WIN32)
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <bcrypt.h>
#include <string.h>

// Swift 6.4.4 x64 dispatch.dll. The ABI test, staging check, and hash must move together.
// libdispatch owns the auto-reset event. Consuming a signalled event owes exactly one drain.
typedef HANDLE (*GetMainQueueEvent)(void);
typedef void (*DrainMainQueue)(void *);
static HANDLE queue_event;
static DrainMainQueue drain_main;
static HHOOK message_observer;
static bool quit_requested;
static DWORD entry_thread;

// Clang emits a CRT initializer in the executable. Capture before Swift user code runs,
// including a first launch attempt made from an arbitrary worker.
__attribute__((constructor)) static void capture_entry_thread(void) {
  entry_thread = GetCurrentThreadId();
}

bool serena_windows_is_initial_thread(void) {
  return entry_thread != 0 && entry_thread == GetCurrentThreadId();
}

static bool matches_runtime(HMODULE module) {
  static const unsigned char expected[32] = {
    0xf8, 0xb3, 0x9f, 0xd7, 0x15, 0x46, 0xec, 0xcf,
    0xcf, 0x2c, 0xb4, 0x40, 0x94, 0x0e, 0x5e, 0xf7,
    0x0b, 0x9e, 0x37, 0xa7, 0x1b, 0x3e, 0x8c, 0xd7,
    0x3b, 0xdf, 0xcc, 0xaa, 0xcd, 0x9a, 0x3b, 0x15,
  };
  WCHAR path[32768];
  DWORD length = GetModuleFileNameW(module, path, ARRAYSIZE(path));
  if (!length || length >= ARRAYSIZE(path)) return false;
  HANDLE file = CreateFileW(path, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_DELETE, NULL,
                            OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN, NULL);
  if (file == INVALID_HANDLE_VALUE) return false;
  BCRYPT_ALG_HANDLE alg = NULL;
  BCRYPT_HASH_HANDLE hash = NULL;
  unsigned char buffer[16384], actual[32];
  bool matches = false;
  if (BCryptOpenAlgorithmProvider(&alg, BCRYPT_SHA256_ALGORITHM, NULL, 0) < 0) goto done;
  if (BCryptCreateHash(alg, &hash, NULL, 0, NULL, 0, 0) < 0) goto done;
  for (;;) {
    DWORD count;
    if (!ReadFile(file, buffer, sizeof(buffer), &count, NULL)) goto done;
    if (count == 0) break;
    if (BCryptHashData(hash, buffer, count, 0) < 0) goto done;
  }
  if (BCryptFinishHash(hash, actual, sizeof(actual), 0) >= 0) {
    matches = memcmp(actual, expected, sizeof(expected)) == 0;
  }
done:
  if (hash) BCryptDestroyHash(hash);
  if (alg) BCryptCloseAlgorithmProvider(alg, 0);
  CloseHandle(file);
  return matches;
}

// Observe removals by SDL on this thread only. DispatchMessage has no HWND to deliver
// WM_QUIT to. Leave the message untouched, including for all other observers.
static LRESULT CALLBACK observe_message(int code, WPARAM action, LPARAM value) {
  if (code == HC_ACTION && action == PM_REMOVE && ((const MSG *)value)->message == WM_QUIT) {
    quit_requested = true;
  }
  return CallNextHookEx(NULL, code, action, value);
}

int32_t serena_windows_loop_begin(void) {
  if (!serena_windows_is_initial_thread() || queue_event || InSendMessage()) return 1;
  HMODULE module = GetModuleHandleW(L"dispatch.dll");
  if (!module || !matches_runtime(module)) return 2;
  GetMainQueueEvent port =
      (GetMainQueueEvent)GetProcAddress(module, "_dispatch_get_main_queue_port_4CF");
  DrainMainQueue callback =
      (DrainMainQueue)GetProcAddress(module, "_dispatch_main_queue_callback_4CF");
  if (!port || !callback) return 3;
  HANDLE event = port();
  if (!event || event == INVALID_HANDLE_VALUE) return 4;
  message_observer = SetWindowsHookExW(WH_GETMESSAGE, observe_message, NULL, entry_thread);
  if (!message_observer) return 5;
  quit_requested = false;
  queue_event = event;
  drain_main = callback;
  return 0;
}

void serena_windows_loop_end(void) {
  if (message_observer) UnhookWindowsHookEx(message_observer);
  message_observer = NULL;
  queue_event = NULL;
  drain_main = NULL;
  quit_requested = false;
}

static bool finish_wait(DWORD result) {
  if (result == WAIT_OBJECT_0) {
    drain_main(NULL);
    return true;
  }
  return result == WAIT_TIMEOUT || result == WAIT_OBJECT_0 + 1;
}

bool serena_windows_service_queue(void) {
  // Even a zero-time PeekMessage can call a window procedure, including modal move/size.
  return queue_event && finish_wait(WaitForSingleObject(queue_event, 0));
}

bool serena_windows_wait(int32_t timeout_ms) {
  if (!queue_event) return false;
  if (quit_requested) return true;
  DWORD timeout = timeout_ms < 0 ? INFINITE : (DWORD)timeout_ms;
  return finish_wait(MsgWaitForMultipleObjectsEx(1, &queue_event, timeout,
                                                QS_ALLINPUT, MWMO_INPUTAVAILABLE));
}

bool serena_windows_finish_messages(bool has_native_pump) {
  if (!has_native_pump) {
    MSG msg;
    for (int i = 0; i < 64 && PeekMessageW(&msg, NULL, 0, 0, PM_REMOVE); ++i) {
      if (msg.message == WM_QUIT) break;
      TranslateMessage(&msg);
      DispatchMessageW(&msg);
    }
  }
  bool stop = quit_requested;
  quit_requested = false;
  return stop;
}
#endif
