#include "include/cserenasymbols.h"

#if defined(__clang__)
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wc23-extensions"
#endif

static const uint8_t kStarterSymbolsBin[] = {
#embed "data/starter_symbols.bin"
};

#if defined(__clang__)
#pragma clang diagnostic pop
#endif

SerenaEmbeddedSymbolBlob serena_starter_symbols_blob(void) {
  SerenaEmbeddedSymbolBlob blob = { kStarterSymbolsBin, sizeof(kStarterSymbolsBin) };
  return blob;
}
