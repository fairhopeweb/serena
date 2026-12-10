#include "include/cserena_mac_desktop.h"

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#include <errno.h>
#include <fcntl.h>
#include <mach/mach_time.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

typedef struct SerenaMacDisplayLinkCtx {
  CVDisplayLinkRef link;
  SerenaMacDesktopWakeFn wake_fn;
  void *wake_context;
  double host_time_to_seconds;
  _Atomic uint64_t seqlock;
  _Atomic uint64_t target_scanout_bits;
  _Atomic uint64_t fired_at_bits;
  _Atomic uint64_t nominal_refresh_bits;
  _Atomic uint64_t tick_count;
  _Atomic uint32_t running;
  _Atomic uint32_t stopped;
  int wake_read_fd;
  _Atomic int wake_write_fd;
  pthread_t wake_thread;
  int wake_thread_started;
} SerenaMacDisplayLinkCtx;

static inline uint64_t serena_d2u(double v) {
  uint64_t bits = 0u;
  memcpy(&bits, &v, sizeof(bits));
  return bits;
}

static inline double serena_u2d(uint64_t bits) {
  double v = 0.0;
  memcpy(&v, &bits, sizeof(v));
  return v;
}

static inline void serena_displaylink_publish_seqlock(
    SerenaMacDisplayLinkCtx *ctx,
    double target_sec,
    double fired_sec,
    double hz
) {
  uint64_t seq = atomic_load_explicit(&ctx->seqlock, memory_order_relaxed);
  atomic_store_explicit(&ctx->seqlock, seq + 1u, memory_order_relaxed);
  atomic_thread_fence(memory_order_release);
  atomic_store_explicit(&ctx->target_scanout_bits, serena_d2u(target_sec), memory_order_relaxed);
  atomic_store_explicit(&ctx->fired_at_bits, serena_d2u(fired_sec), memory_order_relaxed);
  atomic_store_explicit(&ctx->nominal_refresh_bits, serena_d2u(hz), memory_order_relaxed);
  uint64_t next_tick = atomic_load_explicit(&ctx->tick_count, memory_order_relaxed) + 1u;
  atomic_store_explicit(&ctx->tick_count, next_tick, memory_order_relaxed);
  atomic_store_explicit(&ctx->seqlock, seq + 2u, memory_order_release);
}

static void *serena_displaylink_wake_thread_main(void *arg) {
  SerenaMacDisplayLinkCtx *ctx = (SerenaMacDisplayLinkCtx *)arg;
  uint8_t buf[64];
  for (;;) {
    ssize_t n = read(ctx->wake_read_fd, buf, sizeof(buf));
    if (n > 0) {
      if (atomic_load_explicit(&ctx->stopped, memory_order_acquire) != 0u) {
        break;
      }
      if (ctx->wake_fn) {
        ctx->wake_fn(ctx->wake_context);
      }
      continue;
    }
    if (n < 0 && errno == EINTR) {
      continue;
    }
    break;
  }
  return NULL;
}

/* Real-time CVDisplayLink callback: ZERO ObjC, ZERO Swift/ARC, ZERO locks, ZERO allocs. */
static CVReturn serena_displaylink_output_callback(
    CVDisplayLinkRef __unused displayLink,
    const CVTimeStamp *inNow,
    const CVTimeStamp *inOutputTime,
    CVOptionFlags __unused flagsIn,
    CVOptionFlags * __unused flagsOut,
    void *displayLinkContext
) {
  SerenaMacDisplayLinkCtx *ctx = (SerenaMacDisplayLinkCtx *)displayLinkContext;
  if (!ctx || atomic_load_explicit(&ctx->stopped, memory_order_acquire) != 0u) {
    return kCVReturnSuccess;
  }
  double fired_sec = (inNow != NULL)
      ? ((double)inNow->hostTime * ctx->host_time_to_seconds)
      : ((double)mach_absolute_time() * ctx->host_time_to_seconds);
  double target_sec = (inOutputTime != NULL)
      ? ((double)inOutputTime->hostTime * ctx->host_time_to_seconds)
      : (fired_sec + (1.0 / 60.0));
  double hz = 60.0;
  if (inOutputTime != NULL && inOutputTime->videoRefreshPeriod > 0
      && inOutputTime->videoTimeScale > 0) {
    double computed = (double)inOutputTime->videoTimeScale
        / (double)inOutputTime->videoRefreshPeriod;
    if (isfinite(computed) && computed >= 1.0 && computed <= 480.0) {
      hz = computed;
    }
  }
  serena_displaylink_publish_seqlock(ctx, target_sec, fired_sec, hz);

  int wfd = atomic_load_explicit(&ctx->wake_write_fd, memory_order_acquire);
  if (wfd >= 0 && atomic_load_explicit(&ctx->stopped, memory_order_acquire) == 0u) {
    uint8_t byte = 1u;
    (void)write(wfd, &byte, 1u);
  }
  return kCVReturnSuccess;
}

static void serena_displaylink_setup_wake_pipe(SerenaMacDisplayLinkCtx *ctx) {
  if (!ctx->wake_fn) return;
  int fds[2] = {-1, -1};
  if (pipe(fds) != 0) return;
  int flags = fcntl(fds[1], F_GETFL, 0);
  if (flags >= 0) {
    (void)fcntl(fds[1], F_SETFL, flags | O_NONBLOCK);
  }
  (void)fcntl(fds[0], F_SETFD, FD_CLOEXEC);
  (void)fcntl(fds[1], F_SETFD, FD_CLOEXEC);
  ctx->wake_read_fd = fds[0];
  atomic_store_explicit(&ctx->wake_write_fd, fds[1], memory_order_release);
  if (pthread_create(&ctx->wake_thread, NULL, serena_displaylink_wake_thread_main, ctx) == 0) {
    ctx->wake_thread_started = 1;
  } else {
    atomic_store_explicit(&ctx->wake_write_fd, -1, memory_order_release);
    close(fds[0]);
    close(fds[1]);
    ctx->wake_read_fd = -1;
  }
}

void *serena_mac_displaylink_create(
    SerenaMacDesktopWakeFn wake_fn,
    void *wake_context
) {
  SerenaMacDisplayLinkCtx *ctx = (SerenaMacDisplayLinkCtx *)calloc(1u, sizeof(*ctx));
  if (!ctx) return NULL;
  mach_timebase_info_data_t tb;
  memset(&tb, 0, sizeof(tb));
  mach_timebase_info(&tb);
  ctx->host_time_to_seconds = (tb.denom == 0u)
      ? 1e-9 : (((double)tb.numer / (double)tb.denom) * 1e-9);
  ctx->wake_fn = wake_fn;
  ctx->wake_context = wake_context;
  ctx->wake_read_fd = -1;
  atomic_init(&ctx->wake_write_fd, -1);
  atomic_init(&ctx->seqlock, 0u);
  atomic_init(&ctx->target_scanout_bits, serena_d2u(0.0));
  atomic_init(&ctx->fired_at_bits, serena_d2u(0.0));
  atomic_init(&ctx->nominal_refresh_bits, serena_d2u(60.0));
  atomic_init(&ctx->tick_count, 0u);
  atomic_init(&ctx->running, 0u);
  atomic_init(&ctx->stopped, 0u);

  CVReturn rc = CVDisplayLinkCreateWithActiveCGDisplays(&ctx->link);
  if (rc != kCVReturnSuccess || ctx->link == NULL) {
    free(ctx);
    return NULL;
  }
  serena_displaylink_setup_wake_pipe(ctx);
  rc = CVDisplayLinkSetOutputCallback(ctx->link, &serena_displaylink_output_callback, ctx);
  if (rc != kCVReturnSuccess) {
    serena_mac_displaylink_destroy(ctx);
    return NULL;
  }
  return (void *)ctx;
}

uint8_t serena_mac_displaylink_start(void *link_handle) {
  if (!link_handle) return 0u;
  SerenaMacDisplayLinkCtx *ctx = (SerenaMacDisplayLinkCtx *)link_handle;
  if (atomic_load_explicit(&ctx->stopped, memory_order_acquire) != 0u || !ctx->link) {
    return 0u;
  }
  if (atomic_load_explicit(&ctx->running, memory_order_acquire) != 0u) {
    return 1u;
  }
  CVReturn rc = CVDisplayLinkStart(ctx->link);
  if (rc == kCVReturnSuccess || CVDisplayLinkIsRunning(ctx->link)) {
    atomic_store_explicit(&ctx->running, 1u, memory_order_release);
    return 1u;
  }
  return 0u;
}

uint8_t serena_mac_displaylink_stop(void *link_handle) {
  if (!link_handle) return 0u;
  SerenaMacDisplayLinkCtx *ctx = (SerenaMacDisplayLinkCtx *)link_handle;
  if (!ctx->link) return 0u;
  if (CVDisplayLinkIsRunning(ctx->link)) {
    (void)CVDisplayLinkStop(ctx->link);
  }
  atomic_store_explicit(&ctx->running, 0u, memory_order_release);
  return 1u;
}

uint8_t serena_mac_displaylink_read_snapshot(
    void *link_handle,
    SerenaMacDisplayLinkSnapshot *out_snapshot
) {
  if (out_snapshot) {
    memset(out_snapshot, 0, sizeof(*out_snapshot));
  }
  if (!link_handle || !out_snapshot) return 0u;
  SerenaMacDisplayLinkCtx *ctx = (SerenaMacDisplayLinkCtx *)link_handle;
  for (int attempt = 0; attempt < 32; ++attempt) {
    uint64_t seq1 = atomic_load_explicit(&ctx->seqlock, memory_order_acquire);
    if ((seq1 & 1u) != 0u) {
      continue;
    }
    uint64_t t_bits = atomic_load_explicit(&ctx->target_scanout_bits, memory_order_relaxed);
    uint64_t f_bits = atomic_load_explicit(&ctx->fired_at_bits, memory_order_relaxed);
    uint64_t h_bits = atomic_load_explicit(&ctx->nominal_refresh_bits, memory_order_relaxed);
    uint64_t ticks = atomic_load_explicit(&ctx->tick_count, memory_order_relaxed);
    atomic_thread_fence(memory_order_acquire);
    uint64_t seq2 = atomic_load_explicit(&ctx->seqlock, memory_order_relaxed);
    if (seq1 == seq2) {
      out_snapshot->target_scanout_seconds = serena_u2d(t_bits);
      out_snapshot->fired_at_seconds = serena_u2d(f_bits);
      out_snapshot->nominal_refresh_hz = serena_u2d(h_bits);
      out_snapshot->tick_count = ticks;
      return 1u;
    }
  }
  return 0u;
}

uint8_t serena_mac_displaylink_simulate_tick(
    void *link_handle,
    double target_scanout_seconds,
    double fired_at_seconds,
    double nominal_refresh_hz
) {
  if (!link_handle) return 0u;
  SerenaMacDisplayLinkCtx *ctx = (SerenaMacDisplayLinkCtx *)link_handle;
  if (atomic_load_explicit(&ctx->stopped, memory_order_acquire) != 0u) return 0u;
  serena_displaylink_publish_seqlock(
      ctx, target_scanout_seconds, fired_at_seconds, nominal_refresh_hz
  );
  return 1u;
}

uint8_t serena_mac_displaylink_query_env(SerenaMacDisplayEnvInfo *out_info) {
  if (!out_info) return 0u;
  memset(out_info, 0, sizeof(*out_info));
  out_info->max_refresh_hz = 60.0;
  @autoreleasepool {
    NSProcessInfo *proc = [NSProcessInfo processInfo];
    out_info->is_low_power_mode = [proc isLowPowerModeEnabled] ? 1u : 0u;
    switch ([proc thermalState]) {
      case NSProcessInfoThermalStateFair: out_info->thermal_state = 1u; break;
      case NSProcessInfoThermalStateSerious: out_info->thermal_state = 2u; break;
      case NSProcessInfoThermalStateCritical: out_info->thermal_state = 3u; break;
      default: out_info->thermal_state = 0u; break;
    }
    double hz = 0.0;
    if ([NSThread isMainThread]) {
      NSScreen *screen = [NSScreen mainScreen];
      if (screen && [screen respondsToSelector:@selector(maximumFramesPerSecond)]) {
        NSInteger fps = [screen maximumFramesPerSecond];
        if (fps > 0) hz = (double)fps;
      }
    }
    if (hz <= 0.0) {
      CGDisplayModeRef mode = CGDisplayCopyDisplayMode(CGMainDisplayID());
      if (mode != NULL) {
        double rate = CGDisplayModeGetRefreshRate(mode);
        CGDisplayModeRelease(mode);
        if (isfinite(rate) && rate > 0.0) hz = rate;
      }
    }
    out_info->max_refresh_hz = (isfinite(hz) && hz >= 1.0 && hz <= 480.0) ? hz : 60.0;
    return 1u;
  }
}

void serena_mac_displaylink_destroy(void *link_handle) {
  if (!link_handle) return;
  SerenaMacDisplayLinkCtx *ctx = (SerenaMacDisplayLinkCtx *)link_handle;
  atomic_store_explicit(&ctx->stopped, 1u, memory_order_release);
  if (ctx->link) {
    if (CVDisplayLinkIsRunning(ctx->link)) {
      (void)CVDisplayLinkStop(ctx->link);
    }
    CVDisplayLinkRelease(ctx->link);
    ctx->link = NULL;
  }
  atomic_store_explicit(&ctx->running, 0u, memory_order_release);
  int wfd = atomic_exchange_explicit(&ctx->wake_write_fd, -1, memory_order_acq_rel);
  if (wfd >= 0) {
    close(wfd);
  }
  if (ctx->wake_thread_started) {
    (void)pthread_join(ctx->wake_thread, NULL);
    ctx->wake_thread_started = 0;
  }
  if (ctx->wake_read_fd >= 0) {
    close(ctx->wake_read_fd);
    ctx->wake_read_fd = -1;
  }
  free(ctx);
}

#pragma clang diagnostic pop
