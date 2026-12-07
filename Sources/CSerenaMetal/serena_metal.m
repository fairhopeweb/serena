#import "cserena_metal.h"

#import <Metal/Metal.h>
#import <QuartzCore/CAMetalLayer.h>
#include <TargetConditionals.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

#if __has_feature(objc_arc)
#define SERENA_BRIDGE(p) ((__bridge id)(p))
static inline void *serena_take_owned(id o) { return o ? (__bridge_retained void *)o : NULL; }
static inline void *serena_retain_borrowed(id o) { return o ? (__bridge_retained void *)o : NULL; }
static inline void serena_drop_local(id o) { (void)o; }
static inline void serena_release_handle(void *p) {
  if (p) { id o = (__bridge_transfer id)p; (void)o; }
}
#else
#define SERENA_BRIDGE(p) ((id)(p))
static inline void *serena_take_owned(id o) { return (void *)o; }
static inline void *serena_retain_borrowed(id o) { return o ? (void *)[o retain] : NULL; }
static inline void serena_drop_local(id o) { [o release]; }
static inline void serena_release_handle(void *p) { if (p) [(id)p release]; }
#endif

#define SERENA_DEV(d) ((id<MTLDevice>)SERENA_BRIDGE((d)->device))
#define SERENA_QUEUE(d) ((id<MTLCommandQueue>)SERENA_BRIDGE((d)->queue))
#define SERENA_LIB(l) ((id<MTLLibrary>)SERENA_BRIDGE(l))
#define SERENA_PIPE(p) ((id<MTLRenderPipelineState>)SERENA_BRIDGE(p))
#define SERENA_BUF(b) ((id<MTLBuffer>)SERENA_BRIDGE(b))
#define SERENA_TEX(t) ((id<MTLTexture>)SERENA_BRIDGE(t))
#define SERENA_SMP(s) ((id<MTLSamplerState>)SERENA_BRIDGE(s))
#define SERENA_CMD(c) ((id<MTLCommandBuffer>)SERENA_BRIDGE(c))
#define SERENA_ENC(e) ((id<MTLRenderCommandEncoder>)SERENA_BRIDGE(e))
#define SERENA_DRW(d) ((id<CAMetalDrawable>)SERENA_BRIDGE(d))
#define SPOOL(...) do { @autoreleasepool { __VA_ARGS__; } } while (0)

struct SerenaMetalDeviceOpaque {
  void *device, *queue;
  uint64_t registry_id;
  int32_t has_unified_memory;
};

static void serena_release_pooled(void *p) { if (p) SPOOL(serena_release_handle(p)); }
static void serena_write_err_cstr(char *out, size_t cap, const char *msg) {
  if (!out || cap == 0) return;
  const char *text = msg ? msg : "Unknown Metal error";
  size_t len = strlen(text);
  if (len >= cap) len = cap - 1;
  memcpy(out, text, len); out[len] = '\0';
}
static void serena_write_nserror(NSError *err, char *out, size_t cap) {
  if (out && cap) serena_write_err_cstr(out, cap, err ? err.localizedDescription.UTF8String : NULL);
}
static MTLPixelFormat serena_to_mtl_format(uint32_t fmt) {
  static const MTLPixelFormat map[] = {
      MTLPixelFormatRGBA16Float, MTLPixelFormatRGBA8Unorm, MTLPixelFormatBGRA8Unorm,
      MTLPixelFormatBGRA8Unorm_sRGB, MTLPixelFormatR8Unorm, MTLPixelFormatRGBA8Unorm_sRGB,
      MTLPixelFormatRGBA32Uint,
  };
  return (fmt < 7u) ? map[fmt] : MTLPixelFormatInvalid;
}
static size_t serena_mtl_format_bpp(MTLPixelFormat fmt) {
  switch (fmt) {
    case MTLPixelFormatRGBA16Float: return 8u;
    case MTLPixelFormatRGBA8Unorm: case MTLPixelFormatBGRA8Unorm:
    case MTLPixelFormatBGRA8Unorm_sRGB: case MTLPixelFormatRGBA8Unorm_sRGB: return 4u;
    case MTLPixelFormatR8Unorm: return 1u;
    case MTLPixelFormatRGBA32Uint: return 16u;
    default: return 0u;
  }
}
static inline bool serena_cmd_is_open(id<MTLCommandBuffer> c) {
  return c && (c.status == MTLCommandBufferStatusNotEnqueued ||
               c.status == MTLCommandBufferStatusEnqueued);
}
static uint64_t serena_fnv1a64(const char *data, size_t len) {
  uint64_t h = 14695981039346656037ULL;
  for (size_t i = 0; i < len; i++) { h ^= (uint64_t)(unsigned char)data[i]; h *= 1099511628211ULL; }
  return h;
}
typedef struct SerenaLibCacheEntry {
  uint64_t registry_id, hash;
  size_t source_len;
  char *source_copy;
  void *library;
} SerenaLibCacheEntry;
#define SERENA_LIB_CACHE_CAP 16
static pthread_mutex_t g_lib_cache_mutex = PTHREAD_MUTEX_INITIALIZER;
static SerenaLibCacheEntry g_lib_cache[SERENA_LIB_CACHE_CAP];
static size_t g_lib_cache_count = 0;
static void *serena_cache_lookup_locked(uint64_t reg, uint64_t h, const char *s, size_t n) {
  for (size_t i = 0; i < g_lib_cache_count; i++) {
    SerenaLibCacheEntry *e = &g_lib_cache[i];
    if (e->registry_id == reg && e->hash == h && e->source_len == n &&
        memcmp(e->source_copy, s, n) == 0) {
      return serena_retain_borrowed(SERENA_BRIDGE(e->library));
    }
  }
  return NULL;
}
int32_t serena_metal_is_supported(void) {
  @autoreleasepool {
    id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
    if (!dev) return 0;
    serena_drop_local(dev); return 1;
  }
}
SerenaMetalDevice serena_metal_device_create(
    SerenaMetalDeviceInfo *info_out, char *err_out, size_t err_cap) {
  @autoreleasepool {
    if (info_out) memset(info_out, 0, sizeof(*info_out));
    id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
    if (!dev) { serena_write_err_cstr(err_out, err_cap, "No Metal device"); return NULL; }
    id<MTLCommandQueue> queue = [dev newCommandQueue];
    if (!queue) {
      serena_drop_local(dev);
      serena_write_err_cstr(err_out, err_cap, "Failed to create MTLCommandQueue");
      return NULL;
    }
    struct SerenaMetalDeviceOpaque *box = calloc(1, sizeof(*box));
    if (!box) {
      serena_drop_local(queue); serena_drop_local(dev);
      serena_write_err_cstr(err_out, err_cap, "Out of memory"); return NULL;
    }
    uint64_t regID = (uint64_t)dev.registryID;
    int32_t unified = dev.hasUnifiedMemory ? 1 : 0;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    uint32_t maxTex =
        ([dev supportsFamily:MTLGPUFamilyApple3] || [dev supportsFamily:MTLGPUFamilyMac2])
            ? 16384u : 8192u;
#pragma clang diagnostic pop
    int32_t ts = [dev supportsCounterSampling:MTLCounterSamplingPointAtStageBoundary] ? 1 : 0;
    if (info_out) {
      const char *u = dev.name.UTF8String;
      if (u) {
        size_t n = strlen(u);
        if (n >= sizeof(info_out->name)) n = sizeof(info_out->name) - 1;
        memcpy(info_out->name, u, n); info_out->name[n] = '\0';
      }
      info_out->registry_id = regID; info_out->max_tex_2d = maxTex;
      info_out->has_unified_memory = unified; info_out->supports_dual_src = 1;
      info_out->supports_timestamps = ts;
    }
    box->device = serena_take_owned(dev); box->queue = serena_take_owned(queue);
    box->registry_id = regID; box->has_unified_memory = unified;
    return box;
  }
}
void serena_metal_device_release(SerenaMetalDevice dev) {
  if (!dev) return;
  SPOOL(serena_release_handle(dev->queue); serena_release_handle(dev->device); free(dev));
}

SerenaMetalLibrary serena_metal_library_create(
    SerenaMetalDevice dev, const char *msl_source, char *err_out, size_t err_cap) {
  if (!dev || !msl_source) {
    serena_write_err_cstr(err_out, err_cap, "Invalid device or MSL source");
    return NULL;
  }
  @autoreleasepool {
    size_t len = strlen(msl_source);
    uint64_t hash = serena_fnv1a64(msl_source, len);
    pthread_mutex_lock(&g_lib_cache_mutex);
    void *cached = serena_cache_lookup_locked(dev->registry_id, hash, msl_source, len);
    pthread_mutex_unlock(&g_lib_cache_mutex);
    if (cached) return (SerenaMetalLibrary)cached;

    NSString *src = [[NSString alloc] initWithBytes:msl_source length:len
                                           encoding:NSUTF8StringEncoding];
    if (!src) { serena_write_err_cstr(err_out, err_cap, "Invalid UTF-8 MSL"); return NULL; }
    MTLCompileOptions *opts = [[MTLCompileOptions alloc] init];
    NSError *err = nil;
    id<MTLLibrary> lib = [SERENA_DEV(dev) newLibraryWithSource:src options:opts error:&err];
    serena_drop_local(opts); serena_drop_local(src);
    if (!lib) { serena_write_nserror(err, err_out, err_cap); return NULL; }

    pthread_mutex_lock(&g_lib_cache_mutex);
    void *raced = serena_cache_lookup_locked(dev->registry_id, hash, msl_source, len);
    if (raced) {
      pthread_mutex_unlock(&g_lib_cache_mutex);
      serena_drop_local(lib);
      return (SerenaMetalLibrary)raced;
    }
    if (g_lib_cache_count < SERENA_LIB_CACHE_CAP) {
      char *copy = (char *)malloc(len + 1);
      if (copy) {
        memcpy(copy, msl_source, len); copy[len] = '\0';
        g_lib_cache[g_lib_cache_count++] = (SerenaLibCacheEntry){
            dev->registry_id, hash, len, copy, serena_retain_borrowed(lib)};
      }
    }
    pthread_mutex_unlock(&g_lib_cache_mutex);
    return (SerenaMetalLibrary)serena_take_owned(lib);
  }
}
void serena_metal_library_release(SerenaMetalLibrary lib) { serena_release_pooled(lib); }
static void serena_configure_blend(
    MTLRenderPipelineColorAttachmentDescriptor *att, uint32_t blend_mode) {
  if (blend_mode == SERENA_MTL_BLEND_NONE) { att.blendingEnabled = NO; return; }
  att.blendingEnabled = YES;
  att.rgbBlendOperation = att.alphaBlendOperation = MTLBlendOperationAdd;
  att.sourceRGBBlendFactor = att.sourceAlphaBlendFactor = MTLBlendFactorOne;
  if (blend_mode == SERENA_MTL_BLEND_ADDITIVE) {
    att.destinationRGBBlendFactor = att.destinationAlphaBlendFactor = MTLBlendFactorOne;
  } else if (blend_mode == SERENA_MTL_BLEND_DUAL_SOURCE_LCD) {
    att.destinationRGBBlendFactor = MTLBlendFactorOneMinusSource1Color;
    att.destinationAlphaBlendFactor = MTLBlendFactorOneMinusSourceAlpha;
  } else {
    att.destinationRGBBlendFactor = att.destinationAlphaBlendFactor =
        MTLBlendFactorOneMinusSourceAlpha;
  }
}
SerenaMetalPipeline serena_metal_pipeline_create(
    SerenaMetalDevice dev, SerenaMetalLibrary lib, const SerenaMetalPipelineDesc *desc,
    char *err_out, size_t err_cap) {
  if (!dev || !lib || !desc || !desc->vertex_fn || !desc->fragment_fn) {
    serena_write_err_cstr(err_out, err_cap, "Invalid pipeline creation arguments"); return NULL;
  }
  @autoreleasepool {
    MTLPixelFormat mtlFmt = serena_to_mtl_format(desc->pixel_format);
    if (mtlFmt == MTLPixelFormatInvalid) {
      serena_write_err_cstr(err_out, err_cap, "Unsupported Metal pixel format"); return NULL;
    }
    NSString *vsName = [NSString stringWithUTF8String:desc->vertex_fn];
    NSString *fsName = [NSString stringWithUTF8String:desc->fragment_fn];
    if (!vsName || !fsName) {
      serena_write_err_cstr(err_out, err_cap, "Invalid UTF-8 shader entry name"); return NULL;
    }
    MTLFunctionConstantValues *fcv = [[MTLFunctionConstantValues alloc] init];
    float pinned = desc->has_pinned_kind ? desc->pinned_kind : -1.0f;
    bool useOut = desc->use_outline_tex != 0, subpx = desc->outline_subpixel != 0;
    uint32_t bMode = desc->blur_mode;
    bool bAdd = desc->blur_additive != 0;
    [fcv setConstantValue:&pinned type:MTLDataTypeFloat atIndex:0];
    [fcv setConstantValue:&useOut type:MTLDataTypeBool atIndex:1];
    [fcv setConstantValue:&subpx type:MTLDataTypeBool atIndex:2];
    [fcv setConstantValue:&bMode type:MTLDataTypeUInt atIndex:3];
    [fcv setConstantValue:&bAdd type:MTLDataTypeBool atIndex:4];
    NSError *err = nil;
    id<MTLLibrary> mtlLib = SERENA_LIB(lib);
    id<MTLFunction> vsFn = [mtlLib newFunctionWithName:vsName constantValues:fcv error:&err];
    id<MTLFunction> fsFn =
        vsFn ? [mtlLib newFunctionWithName:fsName constantValues:fcv error:&err] : nil;
    serena_drop_local(fcv);
    if (!vsFn || !fsFn) {
      if (vsFn) serena_drop_local(vsFn);
      serena_write_nserror(err, err_out, err_cap);
      return NULL;
    }
    MTLRenderPipelineDescriptor *rp = [[MTLRenderPipelineDescriptor alloc] init];
    rp.vertexFunction = vsFn; rp.fragmentFunction = fsFn;
    rp.colorAttachments[0].pixelFormat = mtlFmt;
    rp.colorAttachments[0].writeMask = MTLColorWriteMaskAll;
    serena_configure_blend(rp.colorAttachments[0], desc->blend_mode);
    id<MTLRenderPipelineState> state =
        [SERENA_DEV(dev) newRenderPipelineStateWithDescriptor:rp error:&err];
    serena_drop_local(rp); serena_drop_local(fsFn); serena_drop_local(vsFn);
    if (!state) { serena_write_nserror(err, err_out, err_cap); return NULL; }
    return (SerenaMetalPipeline)serena_take_owned(state);
  }
}
void serena_metal_pipeline_release(SerenaMetalPipeline pipe) { serena_release_pooled(pipe); }

SerenaMetalBuffer serena_metal_buffer_create_shared(SerenaMetalDevice dev, size_t byte_length) {
  if (!dev || byte_length == 0) return NULL;
  @autoreleasepool {
    return (SerenaMetalBuffer)serena_take_owned(
        [SERENA_DEV(dev) newBufferWithLength:byte_length options:MTLResourceStorageModeShared]);
  }
}
void *serena_metal_buffer_contents(SerenaMetalBuffer buf) {
  if (!buf) return NULL; @autoreleasepool { return SERENA_BUF(buf).contents; }
}
size_t serena_metal_buffer_length(SerenaMetalBuffer buf) {
  if (!buf) return 0; @autoreleasepool { return (size_t)SERENA_BUF(buf).length; }
}
void serena_metal_buffer_release(SerenaMetalBuffer buf) { serena_release_pooled(buf); }

SerenaMetalTexture serena_metal_texture_create(
    SerenaMetalDevice dev, uint32_t width, uint32_t height, uint32_t pixel_format,
    uint32_t usage_flags, int32_t storage_shared) {
  if (!dev || !width || !height) return NULL;
  @autoreleasepool {
    MTLPixelFormat mtlFmt = serena_to_mtl_format(pixel_format);
    if (mtlFmt == MTLPixelFormatInvalid) return NULL;
    MTLTextureDescriptor *td = [MTLTextureDescriptor
        texture2DDescriptorWithPixelFormat:mtlFmt width:width height:height mipmapped:NO];
    MTLTextureUsage u = 0;
    if (usage_flags & SERENA_MTL_TEX_USAGE_SHADER_READ) u |= MTLTextureUsageShaderRead;
    if (usage_flags & SERENA_MTL_TEX_USAGE_RENDER_TARGET) u |= MTLTextureUsageRenderTarget;
    if (usage_flags & SERENA_MTL_TEX_USAGE_SHADER_WRITE) u |= MTLTextureUsageShaderWrite;
    td.usage = u ? u : MTLTextureUsageShaderRead;
#if defined(TARGET_OS_OSX) && TARGET_OS_OSX
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    td.storageMode = storage_shared
                         ? (dev->has_unified_memory ? MTLStorageModeShared : MTLStorageModeManaged)
                         : MTLStorageModePrivate;
#pragma clang diagnostic pop
#else
    td.storageMode = storage_shared ? MTLStorageModeShared : MTLStorageModePrivate;
#endif
    return (SerenaMetalTexture)serena_take_owned([SERENA_DEV(dev) newTextureWithDescriptor:td]);
  }
}

int32_t serena_metal_texture_upload(
    SerenaMetalTexture tex, uint32_t x, uint32_t y, uint32_t width, uint32_t height,
    const void *src_bytes, size_t bytes_per_row) {
  if (!tex || !src_bytes || !width || !height || !bytes_per_row) return 0;
  @autoreleasepool {
    id<MTLTexture> t = SERENA_TEX(tex);
    if (t.storageMode == MTLStorageModePrivate) return 0;
    size_t bpp = serena_mtl_format_bpp(t.pixelFormat), min_row = 0;
    if (!bpp || __builtin_mul_overflow((size_t)width, bpp, &min_row) || bytes_per_row < min_row) {
      return 0;
    }
    if ((uint64_t)x + width > t.width || (uint64_t)y + height > t.height) return 0;
    [t replaceRegion:MTLRegionMake2D(x, y, width, height) mipmapLevel:0
           withBytes:src_bytes bytesPerRow:bytes_per_row];
    return 1;
  }
}

int32_t serena_metal_texture_readback_rgba8(
    SerenaMetalDevice dev, SerenaMetalTexture tex, void *dst_bytes, size_t dst_bytes_per_row,
    uint32_t width, uint32_t height) {
  if (!dev || !tex || !dst_bytes || !width || !height || (size_t)width > SIZE_MAX / 4u) return 0;
  size_t copy_row = (size_t)width * 4u;
  if (dst_bytes_per_row < copy_row) return 0;
  @autoreleasepool {
    id<MTLTexture> t = SERENA_TEX(tex);
    if (t.pixelFormat != MTLPixelFormatRGBA8Unorm &&
        t.pixelFormat != MTLPixelFormatRGBA8Unorm_sRGB) return 0;
    if (width > t.width || height > t.height) return 0;
    if (t.storageMode == MTLStorageModeShared) {
      [t getBytes:dst_bytes bytesPerRow:dst_bytes_per_row
            fromRegion:MTLRegionMake2D(0, 0, width, height) mipmapLevel:0];
      return 1;
    }
    if (copy_row > SIZE_MAX - 255u) return 0;
    size_t rowBytes = ((copy_row + 255u) / 256u) * 256u, totalBytes = 0;
    if (__builtin_mul_overflow(rowBytes, (size_t)height, &totalBytes) || !totalBytes) return 0;
    id<MTLBuffer> stg =
        [SERENA_DEV(dev) newBufferWithLength:totalBytes options:MTLResourceStorageModeShared];
    if (!stg) return 0;
    id<MTLCommandBuffer> cmd = [SERENA_QUEUE(dev) commandBuffer];
    id<MTLBlitCommandEncoder> blit = [cmd blitCommandEncoder];
    if (!cmd || !blit) { serena_drop_local(stg); return 0; }
    [blit copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
               sourceSize:MTLSizeMake(width, height, 1) toBuffer:stg destinationOffset:0
       destinationBytesPerRow:rowBytes destinationBytesPerImage:totalBytes];
    [blit endEncoding]; [cmd commit]; [cmd waitUntilCompleted];
    const uint8_t *src = (const uint8_t *)stg.contents;
    int32_t ok = (cmd.status == MTLCommandBufferStatusCompleted && src != NULL) ? 1 : 0;
    if (ok) {
      uint8_t *dst = (uint8_t *)dst_bytes;
      for (uint32_t r = 0; r < height; r++) {
        memcpy(dst + (size_t)r * dst_bytes_per_row, src + (size_t)r * rowBytes, copy_row);
      }
    }
    serena_drop_local(stg); return ok;
  }
}
uint32_t serena_metal_texture_width(SerenaMetalTexture tex) {
  if (!tex) return 0; @autoreleasepool { return (uint32_t)SERENA_TEX(tex).width; }
}
uint32_t serena_metal_texture_height(SerenaMetalTexture tex) {
  if (!tex) return 0; @autoreleasepool { return (uint32_t)SERENA_TEX(tex).height; }
}
void serena_metal_texture_release(SerenaMetalTexture tex) { serena_release_pooled(tex); }
SerenaMetalSampler serena_metal_sampler_create_linear(SerenaMetalDevice dev) {
  if (!dev) return NULL;
  @autoreleasepool {
    MTLSamplerDescriptor *sd = [[MTLSamplerDescriptor alloc] init];
    sd.minFilter = sd.magFilter = MTLSamplerMinMagFilterLinear;
    sd.mipFilter = MTLSamplerMipFilterNotMipmapped;
    sd.sAddressMode = sd.tAddressMode = sd.rAddressMode = MTLSamplerAddressModeClampToEdge;
    sd.maxAnisotropy = 1; sd.lodMinClamp = 0.0f; sd.lodMaxClamp = 32.0f;
    id<MTLSamplerState> smp = [SERENA_DEV(dev) newSamplerStateWithDescriptor:sd];
    serena_drop_local(sd); return (SerenaMetalSampler)serena_take_owned(smp);
  }
}
void serena_metal_sampler_release(SerenaMetalSampler smp) { serena_release_pooled(smp); }
SerenaMetalCmdBuf serena_metal_cmdbuf_begin(SerenaMetalDevice dev) {
  if (!dev) return NULL;
  @autoreleasepool {
    return (SerenaMetalCmdBuf)serena_retain_borrowed([SERENA_QUEUE(dev) commandBuffer]);
  }
}
int32_t serena_metal_cmdbuf_blit_copy_texture(
    SerenaMetalCmdBuf cmd, SerenaMetalTexture src, uint32_t src_x, uint32_t src_y,
    SerenaMetalTexture dst, uint32_t dst_x, uint32_t dst_y, uint32_t width, uint32_t height) {
  if (!cmd || !src || !dst || !width || !height) return 0;
  @autoreleasepool {
    id<MTLCommandBuffer> c = SERENA_CMD(cmd);
    id<MTLTexture> s = SERENA_TEX(src), d = SERENA_TEX(dst);
    if (!serena_cmd_is_open(c) || s.pixelFormat != d.pixelFormat) return 0;
    if ((uint64_t)src_x + width > s.width || (uint64_t)src_y + height > s.height ||
        (uint64_t)dst_x + width > d.width || (uint64_t)dst_y + height > d.height) return 0;
    id<MTLBlitCommandEncoder> blit = [c blitCommandEncoder];
    if (!blit) return 0;
    [blit copyFromTexture:s sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(src_x, src_y, 0)
               sourceSize:MTLSizeMake(width, height, 1) toTexture:d destinationSlice:0
         destinationLevel:0 destinationOrigin:MTLOriginMake(dst_x, dst_y, 0)];
    [blit endEncoding];
    return 1;
  }
}
int32_t serena_metal_cmdbuf_commit_and_wait(SerenaMetalCmdBuf cmd, char *err_out, size_t err_cap) {
  if (!cmd) { serena_write_err_cstr(err_out, err_cap, "Null command buffer"); return 0; }
  @autoreleasepool {
    id<MTLCommandBuffer> c = SERENA_CMD(cmd);
    if (!serena_cmd_is_open(c)) {
      serena_write_err_cstr(err_out, err_cap, "Command buffer already committed"); return 0;
    }
    [c commit]; [c waitUntilCompleted];
    if (c.status != MTLCommandBufferStatusCompleted) {
      serena_write_nserror(c.error, err_out, err_cap); return 0;
    }
    return 1;
  }
}
int32_t serena_metal_cmdbuf_present_and_commit(
    SerenaMetalCmdBuf cmd, SerenaMetalDrawable drawable, char *err_out, size_t err_cap) {
  if (!cmd) { serena_write_err_cstr(err_out, err_cap, "Null command buffer"); return 0; }
  @autoreleasepool {
    id<MTLCommandBuffer> c = SERENA_CMD(cmd);
    if (!serena_cmd_is_open(c)) {
      serena_write_err_cstr(err_out, err_cap, "Command buffer already committed"); return 0;
    }
    if (drawable) [c presentDrawable:SERENA_DRW(drawable)];
    [c commit]; return 1;
  }
}
int32_t serena_metal_cmdbuf_wait(SerenaMetalCmdBuf cmd, char *err_out, size_t err_cap) {
  if (!cmd) { serena_write_err_cstr(err_out, err_cap, "Null command buffer"); return 0; }
  @autoreleasepool {
    id<MTLCommandBuffer> c = SERENA_CMD(cmd);
    if (c.status == MTLCommandBufferStatusCommitted ||
        c.status == MTLCommandBufferStatusScheduled) {
      [c waitUntilCompleted];
    }
    if (c.status == MTLCommandBufferStatusError) {
      serena_write_nserror(c.error, err_out, err_cap);
      return 0;
    }
    return 1;
  }
}
void serena_metal_cmdbuf_release(SerenaMetalCmdBuf cmd) { serena_release_pooled(cmd); }
static SerenaMetalRenderEnc serena_begin_pass_for_texture(
    id<MTLCommandBuffer> cmd, id<MTLTexture> tex, int32_t clear,
    float r, float g, float b, float a) {
  if (!serena_cmd_is_open(cmd) || !tex) return NULL;
  MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
  MTLRenderPassColorAttachmentDescriptor *att = rpd.colorAttachments[0];
  att.texture = tex;
  att.loadAction = clear ? MTLLoadActionClear : MTLLoadActionLoad;
  att.storeAction = MTLStoreActionStore;
  att.clearColor = MTLClearColorMake((double)r, (double)g, (double)b, (double)a);
  return (SerenaMetalRenderEnc)serena_retain_borrowed([cmd renderCommandEncoderWithDescriptor:rpd]);
}
SerenaMetalRenderEnc serena_metal_render_begin(
    SerenaMetalCmdBuf cmd, SerenaMetalTexture target, int32_t clear,
    float r, float g, float b, float a) {
  if (!cmd || !target) return NULL;
  @autoreleasepool {
    return serena_begin_pass_for_texture(SERENA_CMD(cmd), SERENA_TEX(target), clear, r, g, b, a);
  }
}
SerenaMetalRenderEnc serena_metal_render_begin_drawable(
    SerenaMetalCmdBuf cmd, SerenaMetalDrawable drawable, int32_t clear,
    float r, float g, float b, float a) {
  if (!cmd || !drawable) return NULL;
  @autoreleasepool {
    return serena_begin_pass_for_texture(
        SERENA_CMD(cmd), SERENA_DRW(drawable).texture, clear, r, g, b, a);
  }
}
void serena_metal_render_set_pipeline(SerenaMetalRenderEnc enc, SerenaMetalPipeline pipe) {
  if (enc && pipe) SPOOL([SERENA_ENC(enc) setRenderPipelineState:SERENA_PIPE(pipe)]);
}
void serena_metal_render_set_viewport(
    SerenaMetalRenderEnc enc, double x, double y, double width, double height) {
  if (enc) SPOOL([SERENA_ENC(enc) setViewport:(MTLViewport){x, y, width, height, 0.0, 1.0}]);
}
void serena_metal_render_set_scissor(
    SerenaMetalRenderEnc enc, uint32_t x, uint32_t y, uint32_t width, uint32_t height) {
  if (enc) SPOOL([SERENA_ENC(enc) setScissorRect:(MTLScissorRect){x, y, width, height}]);
}
void serena_metal_render_set_vertex_buffer(
    SerenaMetalRenderEnc enc, SerenaMetalBuffer buf, size_t off, uint32_t idx) {
  if (enc && buf) SPOOL([SERENA_ENC(enc) setVertexBuffer:SERENA_BUF(buf) offset:off atIndex:idx]);
}
void serena_metal_render_set_fragment_buffer(
    SerenaMetalRenderEnc enc, SerenaMetalBuffer buf, size_t off, uint32_t idx) {
  if (enc && buf) SPOOL([SERENA_ENC(enc) setFragmentBuffer:SERENA_BUF(buf) offset:off atIndex:idx]);
}
void serena_metal_render_set_vertex_bytes(
    SerenaMetalRenderEnc enc, const void *bytes, size_t len, uint32_t idx) {
  if (enc && bytes && len) SPOOL([SERENA_ENC(enc) setVertexBytes:bytes length:len atIndex:idx]);
}
void serena_metal_render_set_fragment_bytes(
    SerenaMetalRenderEnc enc, const void *bytes, size_t len, uint32_t idx) {
  if (enc && bytes && len) SPOOL([SERENA_ENC(enc) setFragmentBytes:bytes length:len atIndex:idx]);
}
void serena_metal_render_set_fragment_texture(
    SerenaMetalRenderEnc enc, SerenaMetalTexture tex, uint32_t idx) {
  if (enc && tex) SPOOL([SERENA_ENC(enc) setFragmentTexture:SERENA_TEX(tex) atIndex:idx]);
}
void serena_metal_render_set_fragment_sampler(
    SerenaMetalRenderEnc enc, SerenaMetalSampler smp, uint32_t idx) {
  if (enc && smp) SPOOL([SERENA_ENC(enc) setFragmentSamplerState:SERENA_SMP(smp) atIndex:idx]);
}
void serena_metal_render_draw(
    SerenaMetalRenderEnc enc, uint32_t prim_type, uint32_t vertex_start, uint32_t vertex_count,
    uint32_t instance_count, uint32_t base_instance) {
  if (!enc || !vertex_count || !instance_count) return;
  MTLPrimitiveType p = (prim_type == SERENA_MTL_PRIM_TRIANGLE_STRIP)
                           ? MTLPrimitiveTypeTriangleStrip : MTLPrimitiveTypeTriangle;
  SPOOL([SERENA_ENC(enc) drawPrimitives:p vertexStart:vertex_start vertexCount:vertex_count
                          instanceCount:instance_count baseInstance:base_instance]);
}
void serena_metal_render_end(SerenaMetalRenderEnc enc) {
  if (enc) SPOOL([SERENA_ENC(enc) endEncoding]; serena_release_handle(enc));
}

int32_t serena_metal_layer_configure(
    SerenaMetalDevice dev, void *ca_metal_layer, uint32_t width, uint32_t height,
    uint32_t pixel_format, int32_t display_sync_enabled) {
  if (!dev || !ca_metal_layer || !width || !height) return 0;
  @autoreleasepool {
    MTLPixelFormat mtlFmt = serena_to_mtl_format(pixel_format);
    if (mtlFmt != MTLPixelFormatBGRA8Unorm && mtlFmt != MTLPixelFormatBGRA8Unorm_sRGB &&
        mtlFmt != MTLPixelFormatRGBA16Float) return 0;
    CAMetalLayer *layer = (CAMetalLayer *)SERENA_BRIDGE(ca_metal_layer);
    layer.device = SERENA_DEV(dev); layer.pixelFormat = mtlFmt; layer.framebufferOnly = YES;
    layer.drawableSize = (CGSize){(CGFloat)width, (CGFloat)height};
#if defined(TARGET_OS_OSX) && TARGET_OS_OSX
    layer.displaySyncEnabled = (display_sync_enabled != 0);
#else
    (void)display_sync_enabled;
#endif
    return 1;
  }
}
SerenaMetalDrawable serena_metal_layer_next_drawable(
    void *ca_metal_layer, uint32_t *width_out, uint32_t *height_out) {
  if (width_out) *width_out = 0; if (height_out) *height_out = 0;
  if (!ca_metal_layer) return NULL;
  @autoreleasepool {
    id<CAMetalDrawable> d = [(CAMetalLayer *)SERENA_BRIDGE(ca_metal_layer) nextDrawable];
    id<MTLTexture> tex = d ? d.texture : nil;
    if (!tex) return NULL;
    if (width_out) *width_out = (uint32_t)tex.width;
    if (height_out) *height_out = (uint32_t)tex.height;
    return (SerenaMetalDrawable)serena_retain_borrowed(d);
  }
}
void serena_metal_drawable_release(SerenaMetalDrawable d) { serena_release_pooled(d); }
