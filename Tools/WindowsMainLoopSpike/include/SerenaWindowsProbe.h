#ifndef SERENA_WINDOWS_PROBE_H
#define SERENA_WINDOWS_PROBE_H
#if defined(_WIN32)
#include <stdbool.h>
#include <stdint.h>
bool serena_probe_begin(void);
bool serena_probe_delivered(void);
void serena_probe_end(void);
bool serena_probe_post_quit(uint32_t tid);
bool serena_probe_queue_isolation(void);
#endif
#endif
