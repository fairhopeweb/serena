#ifndef SERENA_CSERENA_ACCESSKIT_BRIDGE_H_
#define SERENA_CSERENA_ACCESSKIT_BRIDGE_H_

/*
 * Thin static proc-table bridge over CAccessKitBin (accesskit-c 0.23.2).
 * Translates upstream accesskit-c 0.23.2 action requests and tree_info
 * symbols cleanly into Serena's header-only CAccessKit ABI.
 */
const void *serena_accesskit_bundled_symbol(const char *name);

#endif /* SERENA_CSERENA_ACCESSKIT_BRIDGE_H_ */
