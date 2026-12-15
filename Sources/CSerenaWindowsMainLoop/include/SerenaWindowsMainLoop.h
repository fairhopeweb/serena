#ifndef SERENA_WINDOWS_MAIN_LOOP_H
#define SERENA_WINDOWS_MAIN_LOOP_H
#if defined(_WIN32)
#include <stdbool.h>
#include <stdint.h>

// The owner is exclusive. All calls must be made by the initial process thread.
bool serena_windows_is_initial_thread(void);
int32_t serena_windows_loop_begin(void);
void serena_windows_loop_end(void);
bool serena_windows_service_queue(void);
bool serena_windows_wait(int32_t timeout_ms);
bool serena_windows_finish_messages(bool has_native_pump);
#endif
#endif
