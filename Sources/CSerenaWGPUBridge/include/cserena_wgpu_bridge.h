#ifndef SERENA_CSERENA_WGPU_BRIDGE_H_
#define SERENA_CSERENA_WGPU_BRIDGE_H_

/*
 * Thin static proc-table bridge over CWGPUNativeBin (wgpu-native v29.0.1.1).
 * Exposes a single symbol lookup entry point with zero CWebGPU header overlap
 * so SwiftPM --enable-dead-strip retains only the exact symbols Serena uses.
 */
const void *serena_wgpu_bundled_symbol(const char *name);

#endif /* SERENA_CSERENA_WGPU_BRIDGE_H_ */
