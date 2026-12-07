#include "cserena_metal.h"

#include <string.h>

static void serena_stub_err(char *err_out, size_t err_cap, const char *msg) {
  if (err_out == NULL || err_cap == 0) {
    return;
  }
  size_t len = strlen(msg);
  if (len >= err_cap) {
    len = err_cap - 1;
  }
  memcpy(err_out, msg, len);
  err_out[len] = '\0';
}

int32_t serena_metal_is_supported(void) {
  return 0;
}

SerenaMetalDevice serena_metal_device_create(
    SerenaMetalDeviceInfo *info_out,
    char *err_out,
    size_t err_cap) {
  if (info_out != NULL) {
    memset(info_out, 0, sizeof(*info_out));
  }
  serena_stub_err(err_out, err_cap, "Metal is not supported on this platform");
  return NULL;
}

void serena_metal_device_release(SerenaMetalDevice dev) {
  (void)dev;
}

SerenaMetalLibrary serena_metal_library_create(
    SerenaMetalDevice dev,
    const char *msl_source,
    char *err_out,
    size_t err_cap) {
  (void)dev;
  (void)msl_source;
  serena_stub_err(err_out, err_cap, "Metal is not supported on this platform");
  return NULL;
}

void serena_metal_library_release(SerenaMetalLibrary lib) {
  (void)lib;
}

SerenaMetalPipeline serena_metal_pipeline_create(
    SerenaMetalDevice dev,
    SerenaMetalLibrary lib,
    const SerenaMetalPipelineDesc *desc,
    char *err_out,
    size_t err_cap) {
  (void)dev;
  (void)lib;
  (void)desc;
  serena_stub_err(err_out, err_cap, "Metal is not supported on this platform");
  return NULL;
}

void serena_metal_pipeline_release(SerenaMetalPipeline pipe) {
  (void)pipe;
}

SerenaMetalBuffer serena_metal_buffer_create_shared(
    SerenaMetalDevice dev,
    size_t byte_length) {
  (void)dev;
  (void)byte_length;
  return NULL;
}

void *serena_metal_buffer_contents(SerenaMetalBuffer buf) {
  (void)buf;
  return NULL;
}

size_t serena_metal_buffer_length(SerenaMetalBuffer buf) {
  (void)buf;
  return 0;
}

void serena_metal_buffer_release(SerenaMetalBuffer buf) {
  (void)buf;
}

SerenaMetalTexture serena_metal_texture_create(
    SerenaMetalDevice dev,
    uint32_t width,
    uint32_t height,
    uint32_t pixel_format,
    uint32_t usage_flags,
    int32_t storage_shared) {
  (void)dev;
  (void)width;
  (void)height;
  (void)pixel_format;
  (void)usage_flags;
  (void)storage_shared;
  return NULL;
}

int32_t serena_metal_texture_upload(
    SerenaMetalTexture tex,
    uint32_t x,
    uint32_t y,
    uint32_t width,
    uint32_t height,
    const void *src_bytes,
    size_t bytes_per_row) {
  (void)tex;
  (void)x;
  (void)y;
  (void)width;
  (void)height;
  (void)src_bytes;
  (void)bytes_per_row;
  return 0;
}

int32_t serena_metal_texture_readback_rgba8(
    SerenaMetalDevice dev,
    SerenaMetalTexture tex,
    void *dst_bytes,
    size_t dst_bytes_per_row,
    uint32_t width,
    uint32_t height) {
  (void)dev;
  (void)tex;
  (void)dst_bytes;
  (void)dst_bytes_per_row;
  (void)width;
  (void)height;
  return 0;
}

uint32_t serena_metal_texture_width(SerenaMetalTexture tex) {
  (void)tex;
  return 0;
}

uint32_t serena_metal_texture_height(SerenaMetalTexture tex) {
  (void)tex;
  return 0;
}

void serena_metal_texture_release(SerenaMetalTexture tex) {
  (void)tex;
}

SerenaMetalSampler serena_metal_sampler_create_linear(SerenaMetalDevice dev) {
  (void)dev;
  return NULL;
}

void serena_metal_sampler_release(SerenaMetalSampler smp) {
  (void)smp;
}

SerenaMetalCmdBuf serena_metal_cmdbuf_begin(SerenaMetalDevice dev) {
  (void)dev;
  return NULL;
}

int32_t serena_metal_cmdbuf_blit_copy_texture(
    SerenaMetalCmdBuf cmd,
    SerenaMetalTexture src,
    uint32_t src_x,
    uint32_t src_y,
    SerenaMetalTexture dst,
    uint32_t dst_x,
    uint32_t dst_y,
    uint32_t width,
    uint32_t height) {
  (void)cmd;
  (void)src;
  (void)src_x;
  (void)src_y;
  (void)dst;
  (void)dst_x;
  (void)dst_y;
  (void)width;
  (void)height;
  return 0;
}

int32_t serena_metal_cmdbuf_commit_and_wait(
    SerenaMetalCmdBuf cmd,
    char *err_out,
    size_t err_cap) {
  (void)cmd;
  serena_stub_err(err_out, err_cap, "Metal is not supported on this platform");
  return 0;
}

int32_t serena_metal_cmdbuf_present_and_commit(
    SerenaMetalCmdBuf cmd,
    SerenaMetalDrawable drawable,
    char *err_out,
    size_t err_cap) {
  (void)cmd;
  (void)drawable;
  serena_stub_err(err_out, err_cap, "Metal is not supported on this platform");
  return 0;
}

int32_t serena_metal_cmdbuf_wait(
    SerenaMetalCmdBuf cmd,
    char *err_out,
    size_t err_cap) {
  (void)cmd;
  serena_stub_err(err_out, err_cap, "Metal is not supported on this platform");
  return 0;
}

void serena_metal_cmdbuf_release(SerenaMetalCmdBuf cmd) {
  (void)cmd;
}

SerenaMetalRenderEnc serena_metal_render_begin(
    SerenaMetalCmdBuf cmd,
    SerenaMetalTexture color_target,
    int32_t load_clear,
    float r,
    float g,
    float b,
    float a) {
  (void)cmd;
  (void)color_target;
  (void)load_clear;
  (void)r;
  (void)g;
  (void)b;
  (void)a;
  return NULL;
}

SerenaMetalRenderEnc serena_metal_render_begin_drawable(
    SerenaMetalCmdBuf cmd,
    SerenaMetalDrawable drawable,
    int32_t load_clear,
    float r,
    float g,
    float b,
    float a) {
  (void)cmd;
  (void)drawable;
  (void)load_clear;
  (void)r;
  (void)g;
  (void)b;
  (void)a;
  return NULL;
}

void serena_metal_render_set_pipeline(
    SerenaMetalRenderEnc enc,
    SerenaMetalPipeline pipe) {
  (void)enc;
  (void)pipe;
}

void serena_metal_render_set_viewport(
    SerenaMetalRenderEnc enc,
    double x,
    double y,
    double width,
    double height) {
  (void)enc;
  (void)x;
  (void)y;
  (void)width;
  (void)height;
}

void serena_metal_render_set_scissor(
    SerenaMetalRenderEnc enc,
    uint32_t x,
    uint32_t y,
    uint32_t width,
    uint32_t height) {
  (void)enc;
  (void)x;
  (void)y;
  (void)width;
  (void)height;
}

void serena_metal_render_set_vertex_buffer(
    SerenaMetalRenderEnc enc,
    SerenaMetalBuffer buf,
    size_t offset,
    uint32_t index) {
  (void)enc;
  (void)buf;
  (void)offset;
  (void)index;
}

void serena_metal_render_set_fragment_buffer(
    SerenaMetalRenderEnc enc,
    SerenaMetalBuffer buf,
    size_t offset,
    uint32_t index) {
  (void)enc;
  (void)buf;
  (void)offset;
  (void)index;
}

void serena_metal_render_set_vertex_bytes(
    SerenaMetalRenderEnc enc,
    const void *bytes,
    size_t length,
    uint32_t index) {
  (void)enc;
  (void)bytes;
  (void)length;
  (void)index;
}

void serena_metal_render_set_fragment_bytes(
    SerenaMetalRenderEnc enc,
    const void *bytes,
    size_t length,
    uint32_t index) {
  (void)enc;
  (void)bytes;
  (void)length;
  (void)index;
}

void serena_metal_render_set_fragment_texture(
    SerenaMetalRenderEnc enc,
    SerenaMetalTexture tex,
    uint32_t index) {
  (void)enc;
  (void)tex;
  (void)index;
}

void serena_metal_render_set_fragment_sampler(
    SerenaMetalRenderEnc enc,
    SerenaMetalSampler smp,
    uint32_t index) {
  (void)enc;
  (void)smp;
  (void)index;
}

void serena_metal_render_draw(
    SerenaMetalRenderEnc enc,
    uint32_t prim_type,
    uint32_t vertex_start,
    uint32_t vertex_count,
    uint32_t instance_count,
    uint32_t base_instance) {
  (void)enc;
  (void)prim_type;
  (void)vertex_start;
  (void)vertex_count;
  (void)instance_count;
  (void)base_instance;
}

void serena_metal_render_end(SerenaMetalRenderEnc enc) {
  (void)enc;
}

int32_t serena_metal_layer_configure(
    SerenaMetalDevice dev,
    void *ca_metal_layer,
    uint32_t width,
    uint32_t height,
    uint32_t pixel_format,
    int32_t display_sync_enabled) {
  (void)dev;
  (void)ca_metal_layer;
  (void)width;
  (void)height;
  (void)pixel_format;
  (void)display_sync_enabled;
  return 0;
}

SerenaMetalDrawable serena_metal_layer_next_drawable(
    void *ca_metal_layer,
    uint32_t *width_out,
    uint32_t *height_out) {
  (void)ca_metal_layer;
  if (width_out != NULL) {
    *width_out = 0;
  }
  if (height_out != NULL) {
    *height_out = 0;
  }
  return NULL;
}

void serena_metal_drawable_release(SerenaMetalDrawable drawable) {
  (void)drawable;
}
