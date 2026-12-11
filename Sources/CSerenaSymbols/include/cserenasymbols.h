#ifndef SERENA_CSYMBOLS_H_
#define SERENA_CSYMBOLS_H_

#include <stddef.h>
#include <stdint.h>

typedef struct SerenaEmbeddedSymbolBlob {
  const uint8_t *bytes;
  size_t length;
} SerenaEmbeddedSymbolBlob;

SerenaEmbeddedSymbolBlob serena_starter_symbols_blob(void);

#endif /* SERENA_CSYMBOLS_H_ */
