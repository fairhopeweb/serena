#include "include/cserenafonts.h"

#if defined(__clang__)
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wc23-extensions"
#endif

static const uint8_t kInterRegularTTF[] = {
#embed "fonts/Inter-Regular.ttf"
};

static const uint8_t kInterBoldTTF[] = {
#embed "fonts/Inter-Bold.ttf"
};

static const uint8_t kJetBrainsMonoRegularTTF[] = {
#embed "fonts/JetBrainsMono-Regular.ttf"
};

static const uint8_t kJetBrainsMonoBoldTTF[] = {
#embed "fonts/JetBrainsMono-Bold.ttf"
};

#if defined(__clang__)
#pragma clang diagnostic pop
#endif

SerenaEmbeddedFontBlob serena_font_inter_regular(void) {
  SerenaEmbeddedFontBlob blob = { kInterRegularTTF, sizeof(kInterRegularTTF) };
  return blob;
}

SerenaEmbeddedFontBlob serena_font_inter_bold(void) {
  SerenaEmbeddedFontBlob blob = { kInterBoldTTF, sizeof(kInterBoldTTF) };
  return blob;
}

SerenaEmbeddedFontBlob serena_font_jetbrains_mono_regular(void) {
  SerenaEmbeddedFontBlob blob = { kJetBrainsMonoRegularTTF, sizeof(kJetBrainsMonoRegularTTF) };
  return blob;
}

SerenaEmbeddedFontBlob serena_font_jetbrains_mono_bold(void) {
  SerenaEmbeddedFontBlob blob = { kJetBrainsMonoBoldTTF, sizeof(kJetBrainsMonoBoldTTF) };
  return blob;
}
