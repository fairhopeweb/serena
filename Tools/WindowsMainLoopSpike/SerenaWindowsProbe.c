#include "include/SerenaWindowsProbe.h"

#if defined(_WIN32)
#include <windows.h>
#include <SerenaWindowsMainLoop.h>

static const WCHAR window_class[] = L"SerenaWindowsMessageProbe";
static HWND receiver;
static HHOOK observer;
static int chars_seen;
static int thread_posts;
static const UINT probe_message = WM_APP + 137;

static LRESULT CALLBACK receive(HWND window, UINT msg, WPARAM wp, LPARAM lp) {
  if (msg == WM_CHAR) {
    chars_seen += (wp == 0x6771) ? 1 : -1;
    return 0;
  }
  return DefWindowProcW(window, msg, wp, lp);
}

static LRESULT CALLBACK observe(int code, WPARAM action, LPARAM value) {
  if (code == HC_ACTION && action == PM_REMOVE) {
    const MSG *msg = (const MSG *)value;
    if (!msg->hwnd && msg->message == probe_message && msg->wParam == 81) ++thread_posts;
  }
  return CallNextHookEx(NULL, code, action, value);
}

bool serena_probe_begin(void) {
  chars_seen = thread_posts = 0;
  WNDCLASSW cls = {0};
  cls.lpfnWndProc = receive;
  cls.hInstance = GetModuleHandleW(NULL);
  cls.lpszClassName = window_class;
  if (!RegisterClassW(&cls)) return false;
  receiver = CreateWindowExW(0, window_class, L"", 0, 0, 0, 0, 0, HWND_MESSAGE, NULL,
                             cls.hInstance, NULL);
  DWORD owner = GetCurrentThreadId();
  observer = SetWindowsHookExW(WH_GETMESSAGE, observe, NULL, owner);
  return receiver && observer && IsWindowUnicode(receiver)
      && PostMessageW(receiver, WM_CHAR, 0x6771, 0)
      && PostThreadMessageW(owner, probe_message, 81, 0);
}

bool serena_probe_delivered(void) {
  return chars_seen == 1 && thread_posts == 1;
}

void serena_probe_end(void) {
  UnhookWindowsHookEx(observer);
  DestroyWindow(receiver);
  UnregisterClassW(window_class, GetModuleHandleW(NULL));
}

bool serena_probe_post_quit(uint32_t tid) {
  return PostThreadMessageW(tid, WM_QUIT, 0, 0) != 0;
}

bool serena_probe_queue_isolation(void) {
  if (serena_windows_loop_begin() != 0) return false;
  if (!serena_probe_begin()) return false;
  ULONGLONG start = GetTickCount64();
  bool ok = serena_windows_service_queue() && serena_windows_wait(1500)
         && GetTickCount64() - start < 1000
         && chars_seen == 0 && thread_posts == 0
         && !serena_windows_finish_messages(false) && serena_probe_delivered();
  serena_probe_end();
  serena_windows_loop_end();
  return ok;
}
#endif
