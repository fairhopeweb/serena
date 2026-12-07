#ifndef SERENA_CSERENA_SDL3_BRIDGE_H_
#define SERENA_CSERENA_SDL3_BRIDGE_H_

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * Thin static proc-table bridge over CSDL3Bin (lean video-only SDL3 3.4.22).
 * Exposes a single symbol lookup entry point with zero CSDL3 header overlap.
 */
const void *serena_sdl3_bundled_symbol(const char *name);

#ifdef __cplusplus
}
#endif

#endif /* SERENA_CSERENA_SDL3_BRIDGE_H_ */
