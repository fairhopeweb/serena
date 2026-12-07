#ifndef SERENA_CSERENA_ACCESSKIT_BRIDGE_H_
#define SERENA_CSERENA_ACCESSKIT_BRIDGE_H_

/*
 * Thin static proc-table bridge over CAccessKitBin (accesskit-c 0.23.2).
 * Exposes upstream accesskit-c 0.23.2 symbols directly and verifies exact ABI
 * layout parity with Serena's header-only CAccessKit definitions.
 */
const void *serena_accesskit_bundled_symbol(const char *name);

#endif /* SERENA_CSERENA_ACCESSKIT_BRIDGE_H_ */
