#include "include/caccesskit.h"
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#include <windows.h>
#else
#include <pthread.h>
#endif

_Static_assert(sizeof(serena_accesskit_rect) == 32, "accesskit_rect must be 32 bytes (4 doubles)");
_Static_assert(
  sizeof(serena_accesskit_raw_tree_id) == 16,
  "accesskit_tree_id must be 16 bytes"
);
#if defined(__LP64__) || defined(_WIN64)
_Static_assert(
  offsetof(serena_accesskit_raw_action_request, target_node) == 24,
  "accesskit_action_request.target_node must be at offset 24 on 64-bit targets"
);
_Static_assert(
  offsetof(serena_accesskit_raw_action_request, data) == 32,
  "accesskit_action_request.data must be at offset 32 on 64-bit targets"
);
#endif

int serena_caccesskit_header_abi_marker(void) {
  return (int)sizeof(serena_accesskit_rect);
}

void serena_accesskit_translate_action_request(
  const void *raw_request,
  serena_accesskit_action_request *out_translated
) {
  if (!out_translated) {
    return;
  }
  memset(out_translated, 0, sizeof(*out_translated));
  if (!raw_request) {
    return;
  }
  const serena_accesskit_raw_action_request *req =
    (const serena_accesskit_raw_action_request *)raw_request;
  out_translated->action = req->action;
  out_translated->target = req->target_node;
  if (!req->data.has_value) {
    return;
  }
  switch (req->data.value.tag) {
  case SERENA_ACCESSKIT_RAW_ACTION_DATA_VALUE:
    out_translated->has_data = 1;
    if (req->data.value.payload.value_variant.value != NULL) {
      out_translated->has_string_value = 1;
      out_translated->string_value = req->data.value.payload.value_variant.value;
    }
    break;
  case SERENA_ACCESSKIT_RAW_ACTION_DATA_NUMERIC_VALUE:
    out_translated->has_data = 1;
    out_translated->has_numeric_value = 1;
    out_translated->numeric_value = req->data.value.payload.numeric_value_variant.numeric_value;
    break;
  case SERENA_ACCESSKIT_RAW_ACTION_DATA_CUSTOM_ACTION:
    out_translated->has_data = 1;
    out_translated->has_numeric_value = 1;
    out_translated->numeric_value =
      (double)req->data.value.payload.custom_action_variant.custom_action;
    break;
  default:
    /* Unhandled action data variants keep has_data = 0 to avoid fabricating payloads. */
    break;
  }
}

struct serena_ak_condvar {
#if defined(_WIN32)
  SRWLOCK lock;
  CONDITION_VARIABLE cond;
#else
  pthread_mutex_t mutex;
  pthread_cond_t cond;
#endif
};

serena_ak_condvar *serena_ak_condvar_create(void) {
  serena_ak_condvar *cv = (serena_ak_condvar *)calloc(1, sizeof(serena_ak_condvar));
  if (!cv) {
    return NULL;
  }
#if defined(_WIN32)
  InitializeSRWLock(&cv->lock);
  InitializeConditionVariable(&cv->cond);
#else
  if (pthread_mutex_init(&cv->mutex, NULL) != 0) {
    free(cv);
    return NULL;
  }
  if (pthread_cond_init(&cv->cond, NULL) != 0) {
    pthread_mutex_destroy(&cv->mutex);
    free(cv);
    return NULL;
  }
#endif
  return cv;
}

void serena_ak_condvar_destroy(serena_ak_condvar *cv) {
  if (!cv) {
    return;
  }
#if !defined(_WIN32)
  pthread_cond_destroy(&cv->cond);
  pthread_mutex_destroy(&cv->mutex);
#endif
  free(cv);
}

void serena_ak_condvar_lock(serena_ak_condvar *cv) {
  if (!cv) {
    return;
  }
#if defined(_WIN32)
  AcquireSRWLockExclusive(&cv->lock);
#else
  pthread_mutex_lock(&cv->mutex);
#endif
}

void serena_ak_condvar_unlock(serena_ak_condvar *cv) {
  if (!cv) {
    return;
  }
#if defined(_WIN32)
  ReleaseSRWLockExclusive(&cv->lock);
#else
  pthread_mutex_unlock(&cv->mutex);
#endif
}

void serena_ak_condvar_wait(serena_ak_condvar *cv) {
  if (!cv) {
    return;
  }
#if defined(_WIN32)
  SleepConditionVariableSRW(&cv->cond, &cv->lock, INFINITE, 0);
#else
  pthread_cond_wait(&cv->cond, &cv->mutex);
#endif
}

void serena_ak_condvar_broadcast(serena_ak_condvar *cv) {
  if (!cv) {
    return;
  }
#if defined(_WIN32)
  WakeAllConditionVariable(&cv->cond);
#else
  pthread_cond_broadcast(&cv->cond);
#endif
}

uint64_t serena_ak_current_thread_id(void) {
#if defined(_WIN32)
  uint64_t tid = (uint64_t)GetCurrentThreadId();
#elif defined(__APPLE__)
  uint64_t tid = 0;
  if (pthread_threadid_np(NULL, &tid) != 0 || tid == 0) {
    tid = (uint64_t)(uintptr_t)pthread_self();
  }
#else
  uint64_t tid = (uint64_t)(uintptr_t)pthread_self();
#endif
  return tid == 0 ? 1u : tid;
}
