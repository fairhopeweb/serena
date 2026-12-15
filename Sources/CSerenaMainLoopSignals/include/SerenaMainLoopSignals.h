#ifndef SERENA_MAIN_LOOP_SIGNALS_H
#define SERENA_MAIN_LOOP_SIGNALS_H

#if defined(__linux__)
#include <stdbool.h>
#include <stdint.h>

typedef struct {
  int descriptor;        // Borrowed process eventfd, or negative errno on failure.
  uint32_t generation;
} SerenaTerminationSignals;

// These operations run serially on the initial thread. Only the signal handler runs concurrently.
SerenaTerminationSignals serena_termination_signals_start(void);
bool serena_termination_signals_consume(SerenaTerminationSignals owner);
void serena_termination_signals_stop(SerenaTerminationSignals owner);
#endif

#endif
