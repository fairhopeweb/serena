#ifndef SERENA_CFONTS_H_
#define SERENA_CFONTS_H_

#include <stddef.h>
#include <stdint.h>

typedef struct SerenaEmbeddedFontBlob {
  const uint8_t *bytes;
  size_t length;
} SerenaEmbeddedFontBlob;

SerenaEmbeddedFontBlob serena_font_inter_regular(void);
SerenaEmbeddedFontBlob serena_font_inter_bold(void);
SerenaEmbeddedFontBlob serena_font_jetbrains_mono_regular(void);
SerenaEmbeddedFontBlob serena_font_jetbrains_mono_bold(void);

#endif /* SERENA_CFONTS_H_ */
