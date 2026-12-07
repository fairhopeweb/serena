#ifndef CSERENA_METAL_H_
#define CSERENA_METAL_H_

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct SerenaMetalDeviceOpaque *SerenaMetalDevice;
typedef struct SerenaMetalLibraryOpaque *SerenaMetalLibrary;
typedef struct SerenaMetalPipelineOpaque *SerenaMetalPipeline;
typedef struct SerenaMetalBufferOpaque *SerenaMetalBuffer;
typedef struct SerenaMetalTextureOpaque *SerenaMetalTexture;
typedef struct SerenaMetalSamplerOpaque *SerenaMetalSampler;
typedef struct SerenaMetalCmdBufOpaque *SerenaMetalCmdBuf;
typedef struct SerenaMetalRenderEncOpaque *SerenaMetalRenderEnc;
typedef struct SerenaMetalDrawableOpaque *SerenaMetalDrawable;

enum {
  SERENA_MTL_FMT_RGBA16_FLOAT = 0,
  SERENA_MTL_FMT_RGBA8_UNORM = 1,
  SERENA_MTL_FMT_BGRA8_UNORM = 2,
  SERENA_MTL_FMT_BGRA8_UNORM_SRGB = 3,
  SERENA_MTL_FMT_R8_UNORM = 4,
  SERENA_MTL_FMT_RGBA8_UNORM_SRGB = 5,
  SERENA_MTL_FMT_RGBA32_UINT = 6,
};

enum {
  SERENA_MTL_BLEND_SOURCE_OVER = 0,
  SERENA_MTL_BLEND_ADDITIVE = 1,
  SERENA_MTL_BLEND_DUAL_SOURCE_LCD = 2,
  SERENA_MTL_BLEND_NONE = 3,
};

enum {
  SERENA_MTL_TEX_USAGE_SHADER_READ = 1u << 0,
  SERENA_MTL_TEX_USAGE_RENDER_TARGET = 1u << 1,
  SERENA_MTL_TEX_USAGE_SHADER_WRITE = 1u << 2,
};

enum {
  SERENA_MTL_PRIM_TRIANGLE = 0,
  SERENA_MTL_PRIM_TRIANGLE_STRIP = 1,
};

typedef struct SerenaMetalDeviceInfo {
  char name[128];
  uint64_t registry_id;
  uint32_t max_tex_2d;
  int32_t has_unified_memory;
  int32_t supports_dual_src;
  int32_t supports_timestamps;
} SerenaMetalDeviceInfo;

typedef struct SerenaMetalPipelineDesc {
  const char *vertex_fn;
  const char *fragment_fn;
  uint32_t pixel_format;
  uint32_t blend_mode;
  float pinned_kind;
  int32_t has_pinned_kind;
  int32_t use_outline_tex;
  int32_t outline_subpixel;
  uint32_t blur_mode;
  int32_t blur_additive;
} SerenaMetalPipelineDesc;

int32_t serena_metal_is_supported(void);

SerenaMetalDevice serena_metal_device_create(
    SerenaMetalDeviceInfo *info_out,
    char *err_out,
    size_t err_cap);
void serena_metal_device_release(SerenaMetalDevice dev);

SerenaMetalLibrary serena_metal_library_create(
    SerenaMetalDevice dev,
    const char *msl_source,
    char *err_out,
    size_t err_cap);
void serena_metal_library_release(SerenaMetalLibrary lib);

SerenaMetalPipeline serena_metal_pipeline_create(
    SerenaMetalDevice dev,
    SerenaMetalLibrary lib,
    const SerenaMetalPipelineDesc *desc,
    char *err_out,
    size_t err_cap);
void serena_metal_pipeline_release(SerenaMetalPipeline pipe);

SerenaMetalBuffer serena_metal_buffer_create_shared(
    SerenaMetalDevice dev,
    size_t byte_length);
void *serena_metal_buffer_contents(SerenaMetalBuffer buf);
size_t serena_metal_buffer_length(SerenaMetalBuffer buf);
void serena_metal_buffer_release(SerenaMetalBuffer buf);

SerenaMetalTexture serena_metal_texture_create(
    SerenaMetalDevice dev,
    uint32_t width,
    uint32_t height,
    uint32_t pixel_format,
    uint32_t usage_flags,
    int32_t storage_shared);
int32_t serena_metal_texture_upload(
    SerenaMetalTexture tex,
    uint32_t x,
    uint32_t y,
    uint32_t width,
    uint32_t height,
    const void *src_bytes,
    size_t bytes_per_row);
int32_t serena_metal_texture_readback_rgba8(
    SerenaMetalDevice dev,
    SerenaMetalTexture tex,
    void *dst_bytes,
    size_t dst_bytes_per_row,
    uint32_t width,
    uint32_t height);
uint32_t serena_metal_texture_width(SerenaMetalTexture tex);
uint32_t serena_metal_texture_height(SerenaMetalTexture tex);
void serena_metal_texture_release(SerenaMetalTexture tex);

SerenaMetalSampler serena_metal_sampler_create_linear(SerenaMetalDevice dev);
void serena_metal_sampler_release(SerenaMetalSampler smp);

SerenaMetalCmdBuf serena_metal_cmdbuf_begin(SerenaMetalDevice dev);
int32_t serena_metal_cmdbuf_blit_copy_texture(
    SerenaMetalCmdBuf cmd,
    SerenaMetalTexture src,
    uint32_t src_x,
    uint32_t src_y,
    SerenaMetalTexture dst,
    uint32_t dst_x,
    uint32_t dst_y,
    uint32_t width,
    uint32_t height);
int32_t serena_metal_cmdbuf_commit_and_wait(
    SerenaMetalCmdBuf cmd,
    char *err_out,
    size_t err_cap);
int32_t serena_metal_cmdbuf_present_and_commit(
    SerenaMetalCmdBuf cmd,
    SerenaMetalDrawable drawable,
    char *err_out,
    size_t err_cap);
int32_t serena_metal_cmdbuf_wait(
    SerenaMetalCmdBuf cmd,
    char *err_out,
    size_t err_cap);
void serena_metal_cmdbuf_release(SerenaMetalCmdBuf cmd);

SerenaMetalRenderEnc serena_metal_render_begin(
    SerenaMetalCmdBuf cmd,
    SerenaMetalTexture color_target,
    int32_t load_clear,
    float r,
    float g,
    float b,
    float a);
SerenaMetalRenderEnc serena_metal_render_begin_drawable(
    SerenaMetalCmdBuf cmd,
    SerenaMetalDrawable drawable,
    int32_t load_clear,
    float r,
    float g,
    float b,
    float a);
void serena_metal_render_set_pipeline(
    SerenaMetalRenderEnc enc,
    SerenaMetalPipeline pipe);
void serena_metal_render_set_viewport(
    SerenaMetalRenderEnc enc,
    double x,
    double y,
    double width,
    double height);
void serena_metal_render_set_scissor(
    SerenaMetalRenderEnc enc,
    uint32_t x,
    uint32_t y,
    uint32_t width,
    uint32_t height);
void serena_metal_render_set_vertex_buffer(
    SerenaMetalRenderEnc enc,
    SerenaMetalBuffer buf,
    size_t offset,
    uint32_t index);
void serena_metal_render_set_fragment_buffer(
    SerenaMetalRenderEnc enc,
    SerenaMetalBuffer buf,
    size_t offset,
    uint32_t index);
void serena_metal_render_set_vertex_bytes(
    SerenaMetalRenderEnc enc,
    const void *bytes,
    size_t length,
    uint32_t index);
void serena_metal_render_set_fragment_bytes(
    SerenaMetalRenderEnc enc,
    const void *bytes,
    size_t length,
    uint32_t index);
void serena_metal_render_set_fragment_texture(
    SerenaMetalRenderEnc enc,
    SerenaMetalTexture tex,
    uint32_t index);
void serena_metal_render_set_fragment_sampler(
    SerenaMetalRenderEnc enc,
    SerenaMetalSampler smp,
    uint32_t index);
void serena_metal_render_draw(
    SerenaMetalRenderEnc enc,
    uint32_t prim_type,
    uint32_t vertex_start,
    uint32_t vertex_count,
    uint32_t instance_count,
    uint32_t base_instance);
void serena_metal_render_end(SerenaMetalRenderEnc enc);

int32_t serena_metal_layer_configure(
    SerenaMetalDevice dev,
    void *ca_metal_layer,
    uint32_t width,
    uint32_t height,
    uint32_t pixel_format,
    int32_t display_sync_enabled);
SerenaMetalDrawable serena_metal_layer_next_drawable(
    void *ca_metal_layer,
    uint32_t *width_out,
    uint32_t *height_out);
void serena_metal_drawable_release(SerenaMetalDrawable drawable);

#ifdef __cplusplus
}
#endif

#endif /* CSERENA_METAL_H_ */
