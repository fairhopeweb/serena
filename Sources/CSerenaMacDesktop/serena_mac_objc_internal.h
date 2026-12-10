#ifndef SERENA_CSERENA_MAC_OBJC_INTERNAL_H_
#define SERENA_CSERENA_MAC_OBJC_INTERNAL_H_

#import <Foundation/Foundation.h>

#if __has_feature(objc_arc)
#define SERENA_BRIDGE(p) ((__bridge id)(p))
#define SERENA_TO_VOID(o) ((__bridge void *)(o))
static inline void *serena_take_owned(id o) {
  return o ? (__bridge_retained void *)o : NULL;
}
static inline void *serena_retain_borrowed(id o) {
  return o ? (__bridge_retained void *)o : NULL;
}
static inline void serena_drop_local(id o) { (void)o; }
static inline void serena_release_handle(void *p) {
  if (p) {
    id o = (__bridge_transfer id)p;
    (void)o;
  }
}
#else
#define SERENA_BRIDGE(p) ((id)(p))
#define SERENA_TO_VOID(o) ((void *)(o))
static inline void *serena_take_owned(id o) { return (void *)o; }
static inline void *serena_retain_borrowed(id o) { return o ? (void *)[o retain] : NULL; }
static inline void serena_drop_local(id o) { [o release]; }
static inline void serena_release_handle(void *p) {
  if (p) {
    [(id)p release];
  }
}
#endif

#endif /* SERENA_CSERENA_MAC_OBJC_INTERNAL_H_ */
