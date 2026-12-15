#include "include/cserenaalloc.h"

#if defined(__APPLE__)
#include <os/signpost.h>
#include <pthread.h>

static pthread_once_t g_log_once = PTHREAD_ONCE_INIT;
static os_log_t g_log;

static void serena_create_log(void) {
  g_log = os_log_create("org.serena.perf", OS_LOG_CATEGORY_POINTS_OF_INTEREST);
}
#endif

bool serena_signposts_enabled(void) {
#if defined(__APPLE__)
  pthread_once(&g_log_once, serena_create_log);
  return os_signpost_enabled(g_log);
#else
  return false;
#endif
}

uint64_t serena_signpost_begin(const char *name) {
#if defined(__APPLE__)
  if (serena_signposts_enabled()) {
    os_signpost_id_t identifier = os_signpost_id_generate(g_log);
    os_signpost_interval_begin(g_log, identifier, "PerfSpan", "%{public}s", name);
    return identifier;
  }
#else
  (void)name;
#endif
  return 0;
}

void serena_signpost_end(uint64_t identifier) {
#if defined(__APPLE__)
  if (identifier != 0) {
    os_signpost_interval_end(g_log, identifier, "PerfSpan");
  }
#else
  (void)identifier;
#endif
}
