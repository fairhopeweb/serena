#ifndef SERENA_CWEBGPU_H_
#define SERENA_CWEBGPU_H_

/*
 * Header-only WebGPU C ABI (wgpu-native v29.0.1.1) for dynamic dlopen loading.
 * WGPU_SKIP_DECLARATIONS omits direct extern prototypes so Serena links zero
 * GPU libraries at compile time and dispatches all calls through @safe
 * dlsym-loaded WGPUProc function pointers.
 */
#define WGPU_SKIP_DECLARATIONS 1
#include "webgpu/webgpu.h"
#include "webgpu/wgpu.h"

/* Function pointer typedefs for wgpu-native extension functions from wgpu.h. */
typedef WGPUBool (*SerenaWGPUProcDevicePoll)(
    WGPUDevice device,
    WGPUBool wait,
    WGPUSubmissionIndex const *submissionIndex);

typedef void (*SerenaWGPUProcSetLogLevel)(WGPULogLevel level);

typedef void (*SerenaWGPUProcSetLogCallback)(
    WGPULogCallback callback,
    void *userdata);

typedef uint32_t (*SerenaWGPUProcGetVersion)(void);

typedef WGPUSubmissionIndex (*SerenaWGPUProcQueueSubmitForIndex)(
    WGPUQueue queue,
    size_t commandCount,
    WGPUCommandBuffer const *commands);

#endif /* SERENA_CWEBGPU_H_ */
