#ifndef SERENA_DISPLAY_OBSERVER_H
#define SERENA_DISPLAY_OBSERVER_H

#include <stdint.h>

#if defined(__linux__) || defined(_WIN32)
typedef struct {
  uint8_t reduced_motion;
  uint8_t reduce_transparency;
  uint8_t increase_contrast;
  uint8_t screen_reader;
  uint32_t accent_argb;
} SerenaDisplayOptions;

typedef struct {
  uintptr_t handle;
  SerenaDisplayOptions initial;
} SerenaDisplayConnection;

typedef void (*SerenaDisplayChanged)(uintptr_t token, SerenaDisplayOptions values);
SerenaDisplayConnection serena_display_observe(uintptr_t token, int report_initial,
                                                SerenaDisplayChanged changed);
void serena_display_stop(uintptr_t handle);
#endif
#endif
