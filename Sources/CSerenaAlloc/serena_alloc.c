#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE
#endif

#include "include/cserenaalloc.h"

#include <stddef.h>

#if defined(__APPLE__)
#include <mach/mach.h>
#include <malloc/malloc.h>
#elif defined(__linux__)
#include <errno.h>
#include <fcntl.h>
#include <sys/resource.h>
#include <unistd.h>
#if defined(__GLIBC__)
#include <malloc.h>
#endif
#elif defined(_WIN32)
#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#ifndef PSAPI_VERSION
#define PSAPI_VERSION 2
#endif
#include <psapi.h>
#endif

static volatile uint64_t g_serena_sink = 0;

void serena_black_box_u64(uint64_t value) {
  g_serena_sink = value;
}

#if defined(__linux__)
static bool serena_parse_statm_resident_pages(
    const char *buf,
    size_t len,
    uint64_t *out_pages) {
  size_t i = 0;
  while (i < len && (buf[i] == ' ' || buf[i] == '\t')) {
    i++;
  }
  size_t field1_start = i;
  while (i < len && buf[i] >= '0' && buf[i] <= '9') {
    i++;
  }
  if (i == field1_start) {
    return false;
  }
  size_t sep_start = i;
  while (i < len && (buf[i] == ' ' || buf[i] == '\t')) {
    i++;
  }
  if (i == sep_start) {
    return false;
  }
  size_t field2_start = i;
  uint64_t pages = 0;
  while (i < len && buf[i] >= '0' && buf[i] <= '9') {
    uint64_t digit = (uint64_t)(buf[i] - '0');
    if (pages > (UINT64_MAX - digit) / 10ull) {
      return false;
    }
    pages = pages * 10ull + digit;
    i++;
  }
  if (i == field2_start) {
    return false;
  }
  *out_pages = pages;
  return true;
}
#endif

uint64_t serena_read_process_rss_bytes(void) {
#if defined(__APPLE__)
  struct mach_task_basic_info info;
  mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
  kern_return_t kr = task_info(
      mach_task_self(),
      MACH_TASK_BASIC_INFO,
      (task_info_t)&info,
      &count);
  if (kr == KERN_SUCCESS) {
    return (uint64_t)info.resident_size;
  }
  return 0;
#elif defined(__linux__)
  int flags = O_RDONLY;
#ifdef O_CLOEXEC
  flags |= O_CLOEXEC;
#endif
  int fd = open("/proc/self/statm", flags);
  if (fd >= 0) {
    char buf[128];
    ssize_t n = 0;
    do {
      n = read(fd, buf, sizeof(buf) - 1);
    } while (n < 0 && errno == EINTR);
    close(fd);
    if (n > 0) {
      uint64_t resident_pages = 0;
      if (serena_parse_statm_resident_pages(buf, (size_t)n, &resident_pages)) {
        long page_size = sysconf(_SC_PAGESIZE);
        if (page_size > 0) {
          uint64_t ps = (uint64_t)page_size;
          if (resident_pages > UINT64_MAX / ps) {
            return UINT64_MAX;
          }
          return resident_pages * ps;
        }
      }
    }
  }
  struct rusage usage;
  if (getrusage(RUSAGE_SELF, &usage) == 0 && usage.ru_maxrss > 0) {
    uint64_t kb = (uint64_t)usage.ru_maxrss;
    if (kb > UINT64_MAX / 1024ull) {
      return UINT64_MAX;
    }
    return kb * 1024ull;
  }
  return 0;
#elif defined(_WIN32)
  PROCESS_MEMORY_COUNTERS pmc;
  pmc.cb = (DWORD)sizeof(pmc);
  if (GetProcessMemoryInfo(GetCurrentProcess(), &pmc, (DWORD)sizeof(pmc))) {
    return (uint64_t)pmc.WorkingSetSize;
  }
  return 0;
#else
  return 0;
#endif
}

SerenaHeapStats serena_read_heap_stats(void) {
  SerenaHeapStats out = { 0, 0, 0, false, false };
#if defined(__APPLE__)
  malloc_statistics_t stats;
  stats.blocks_in_use = 0;
  stats.size_in_use = 0;
  malloc_zone_statistics(NULL, &stats);
  out.blocks_in_use = (uint64_t)stats.blocks_in_use;
  out.bytes_in_use = (uint64_t)stats.size_in_use;
  out.has_block_counter = true;
  out.has_byte_counter = true;
#elif defined(__linux__) && defined(__GLIBC__) && \
    (__GLIBC__ > 2 || (__GLIBC__ == 2 && __GLIBC_MINOR__ >= 33))
  struct mallinfo2 mi = mallinfo2();
  uint64_t arena_bytes = (uint64_t)mi.uordblks;
  uint64_t mmap_bytes = (uint64_t)mi.hblkhd;
  out.blocks_in_use = 0;
  out.bytes_in_use = (arena_bytes > UINT64_MAX - mmap_bytes)
      ? UINT64_MAX
      : (arena_bytes + mmap_bytes);
  out.has_block_counter = false;
  out.has_byte_counter = true;
#endif
  out.resident_bytes = serena_read_process_rss_bytes();
  return out;
}
