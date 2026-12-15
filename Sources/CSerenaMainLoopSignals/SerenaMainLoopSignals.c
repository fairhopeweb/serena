#if defined(__linux__)
#define _POSIX_C_SOURCE 200809L
#include "SerenaMainLoopSignals.h"

#include <errno.h>
#include <signal.h>
#include <stdatomic.h>
#include <sys/eventfd.h>
#include <unistd.h>

// A process-lifetime eventfd prevents a delayed signal handler from writing to a recycled fd.
// Its counter is only a wake. The low bit of the active generation holds the actual quit request.
_Static_assert(ATOMIC_INT_LOCK_FREE == 2, "Signal delivery requires lock-free atomics");
static atomic_int wake_fd = -1;
static atomic_uint state;
static unsigned int generation;

static struct signal_slot {
  int number;
  bool installed;
  struct sigaction previous;
} slots[] = {{.number = SIGINT}, {.number = SIGTERM}};

static void request_stop(int number) {
  (void)number;
  int saved_errno = errno;
  unsigned int active = atomic_load(&state);
  if (active && !(active & 1) &&
      atomic_compare_exchange_strong(&state, &active, active | 1)) {
    const uint64_t wake = 1;
    int fd = atomic_load(&wake_fd);
    while (write(fd, &wake, sizeof(wake)) < 0 && errno == EINTR) {}
  }
  errno = saved_errno;
}

static void drain_wake(int fd) {
  uint64_t wake;
  while (read(fd, &wake, sizeof(wake)) < 0 && errno == EINTR) {}
}

void serena_termination_signals_stop(SerenaTerminationSignals owner) {
  if (!owner.generation || owner.generation != (atomic_load(&state) & ~1u)) return;
  atomic_store(&state, 0);
  for (size_t index = 0; index < sizeof(slots) / sizeof(slots[0]); ++index) {
    struct signal_slot *slot = &slots[index];
    struct sigaction current;
    if (slot->installed && sigaction(slot->number, NULL, &current) == 0 &&
        current.sa_handler == request_stop) {
      sigaction(slot->number, &slot->previous, NULL);
    }
    slot->installed = false;
  }
}

SerenaTerminationSignals serena_termination_signals_start(void) {
  if (atomic_load(&state)) return (SerenaTerminationSignals){-EBUSY, 0};
  int fd = atomic_load(&wake_fd);
  if (fd < 0) {
    fd = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC);
    if (fd < 0) return (SerenaTerminationSignals){-errno, 0};
    atomic_store(&wake_fd, fd);
  }
  drain_wake(fd);
  generation += 2;
  if (!generation) generation = 2;
  SerenaTerminationSignals owner = {fd, generation};
  atomic_store(&state, generation);

  struct sigaction action = {.sa_handler = request_stop, .sa_flags = SA_RESTART};
  sigemptyset(&action.sa_mask);
  for (size_t index = 0; index < sizeof(slots) / sizeof(slots[0]); ++index) {
    struct signal_slot *slot = &slots[index];
    if (sigaction(slot->number, NULL, &slot->previous) != 0) goto failure;
    // Match SDL's policy of leaving inherited ignores and application handlers alone.
    if (slot->previous.sa_handler != SIG_DFL) continue;
    if (sigaction(slot->number, &action, NULL) != 0) goto failure;
    slot->installed = true;
  }
  return owner;

failure: {
    int error = errno;
    serena_termination_signals_stop(owner);
    return (SerenaTerminationSignals){-error, 0};
  }
}

bool serena_termination_signals_consume(SerenaTerminationSignals owner) {
  // A queued callback from another owner must leave this owner's eventfd untouched.
  if (!owner.generation || owner.generation != (atomic_load(&state) & ~1u)) return false;
  drain_wake(owner.descriptor);
  return (atomic_fetch_and(&state, ~1u) & 1) != 0;
}
#endif
