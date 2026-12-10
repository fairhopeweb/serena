#include "include/cserena_mac_desktop.h"
#include "serena_mac_objc_internal.h"

#import <AVFoundation/AVFoundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

#define SERENA_MEDIA_MAX_VIDEO_DIM 4096u
#define SERENA_MEDIA_MAX_AUDIO_BYTES (64u * 1024u * 1024u)
#define SERENA_MEDIA_LOAD_TIMEOUT_SEC 10.0
#define SERENA_MEDIA_MAX_TIME_SEC 1e9

static inline id serena_media_autorelease_handle(void *p) {
#if __has_feature(objc_arc)
  return p ? (__bridge_transfer id)p : nil;
#else
  return p ? [(id)p autorelease] : nil;
#endif
}

static AVURLAsset *serena_media_open_asset(const char *path) {
  if (!path || path[0] == '\0') {
    return nil;
  }
  NSString *ns_path = [NSString stringWithUTF8String:path];
  if (!ns_path || ns_path.length == 0u) {
    return nil;
  }
  BOOL is_dir = NO;
  if (![[NSFileManager defaultManager] fileExistsAtPath:ns_path isDirectory:&is_dir] || is_dir) {
    return nil;
  }
  NSURL *url = [NSURL fileURLWithPath:ns_path];
  if (!url) {
    return nil;
  }
  NSDictionary *opts = @{AVURLAssetPreferPreciseDurationAndTimingKey : @YES};
  return [AVURLAsset URLAssetWithURL:url options:opts];
}

static NSArray<AVAssetTrack *> *serena_media_load_tracks(AVURLAsset *asset, AVMediaType type) {
  NSCondition *cond = [[NSCondition alloc] init];
  __block void *retained_tracks = NULL;
  __block BOOL finished = NO;
  [asset loadTracksWithMediaType:type
               completionHandler:^(NSArray<AVAssetTrack *> *tracks, NSError *error) {
                 (void)error;
                 [cond lock];
                 if (!finished) {
                   retained_tracks = serena_retain_borrowed(tracks);
                   finished = YES;
                 }
                 [cond signal];
                 [cond unlock];
               }];
  NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:SERENA_MEDIA_LOAD_TIMEOUT_SEC];
  [cond lock];
  while (!finished) {
    if (![cond waitUntilDate:deadline]) {
      finished = YES;
      break;
    }
  }
  void *taken = retained_tracks;
  retained_tracks = NULL;
  [cond unlock];
  serena_drop_local(cond);
  return (NSArray<AVAssetTrack *> *)serena_media_autorelease_handle(taken);
}

static BOOL serena_media_load_keys(id<AVAsynchronousKeyValueLoading> target, NSArray *keys) {
  NSCondition *cond = [[NSCondition alloc] init];
  __block BOOL finished = NO;
  [target loadValuesAsynchronouslyForKeys:keys
                        completionHandler:^{
                          [cond lock];
                          finished = YES;
                          [cond signal];
                          [cond unlock];
                        }];
  NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:SERENA_MEDIA_LOAD_TIMEOUT_SEC];
  [cond lock];
  while (!finished) {
    if (![cond waitUntilDate:deadline]) {
      break;
    }
  }
  BOOL ok = finished;
  [cond unlock];
  serena_drop_local(cond);
  return ok;
}

static CMTime serena_media_load_duration(AVURLAsset *asset) {
  if (!serena_media_load_keys(asset, @[@"duration"])) {
    return kCMTimeInvalid;
  }
  NSError *err = nil;
  if ([asset statusOfValueForKey:@"duration" error:&err] != AVKeyValueStatusLoaded) {
    return kCMTimeInvalid;
  }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  return asset.duration;
#pragma clang diagnostic pop
}

static void serena_media_track_dimensions(
    AVAssetTrack *track, BOOL apply_transform, uint32_t *out_w, uint32_t *out_h, float *out_fps) {
  *out_w = 0u;
  *out_h = 0u;
  *out_fps = 0.0f;
  NSArray *keys = @[@"naturalSize", @"preferredTransform", @"nominalFrameRate"];
  if (!track || !serena_media_load_keys(track, keys)) {
    return;
  }
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
  CGSize raw = track.naturalSize;
  CGAffineTransform xf = track.preferredTransform;
  float fps = track.nominalFrameRate;
#pragma clang diagnostic pop
  CGSize sz = apply_transform ? CGSizeApplyAffineTransform(raw, xf) : raw;
  double w = fabs((double)sz.width);
  double h = fabs((double)sz.height);
  if (isfinite(w) && w > 0.0 && w <= (double)UINT32_MAX) {
    *out_w = (uint32_t)llround(w);
  }
  if (isfinite(h) && h > 0.0 && h <= (double)UINT32_MAX) {
    *out_h = (uint32_t)llround(h);
  }
  if (isfinite(fps) && fps > 0.0f) {
    *out_fps = fps;
  }
}

static uint32_t serena_media_clamp_dim(uint32_t raw) {
  return (raw == 0u || raw > SERENA_MEDIA_MAX_VIDEO_DIM) ? SERENA_MEDIA_MAX_VIDEO_DIM : raw;
}

static void serena_media_fit_bounds(
    uint32_t src_w, uint32_t src_h, uint32_t max_w, uint32_t max_h,
    uint32_t *out_w, uint32_t *out_h) {
  uint32_t cap_w = serena_media_clamp_dim(max_w);
  uint32_t cap_h = serena_media_clamp_dim(max_h);
  if (src_w == 0u || src_h == 0u) {
    *out_w = 0u;
    *out_h = 0u;
    return;
  }
  double scale_w = (double)cap_w / (double)src_w;
  double scale_h = (double)cap_h / (double)src_h;
  double scale = scale_w < scale_h ? scale_w : scale_h;
  if (scale >= 1.0) {
    *out_w = src_w <= cap_w ? src_w : cap_w;
    *out_h = src_h <= cap_h ? src_h : cap_h;
    return;
  }
  uint32_t dst_w = (uint32_t)llround((double)src_w * scale);
  uint32_t dst_h = (uint32_t)llround((double)src_h * scale);
  if (dst_w == 0u) dst_w = 1u;
  if (dst_h == 0u) dst_h = 1u;
  *out_w = dst_w > cap_w ? cap_w : dst_w;
  *out_h = dst_h > cap_h ? cap_h : dst_h;
}

static uint8_t serena_media_copy_bgra_to_rgba(
    CVPixelBufferRef pixel_buf, uint32_t cap_w, uint32_t cap_h, SerenaMacVideoFrame *out_frame) {
  if (CVPixelBufferIsPlanar(pixel_buf)
      || CVPixelBufferGetPixelFormatType(pixel_buf) != kCVPixelFormatType_32BGRA) {
    return 0u;
  }
  if (CVPixelBufferLockBaseAddress(pixel_buf, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) {
    return 0u;
  }
  uint8_t ok = 0u;
  size_t src_w = CVPixelBufferGetWidth(pixel_buf);
  size_t src_h = CVPixelBufferGetHeight(pixel_buf);
  size_t stride = CVPixelBufferGetBytesPerRow(pixel_buf);
  const uint8_t *base = (const uint8_t *)CVPixelBufferGetBaseAddress(pixel_buf);
  if (base && src_w > 0u && src_h > 0u && src_w <= (size_t)UINT32_MAX
      && src_h <= (size_t)UINT32_MAX && stride >= src_w * 4u) {
    uint32_t dst_w = 0u;
    uint32_t dst_h = 0u;
    serena_media_fit_bounds((uint32_t)src_w, (uint32_t)src_h, cap_w, cap_h, &dst_w, &dst_h);
    size_t pixel_count = (size_t)dst_w * (size_t)dst_h;
    if (dst_w > 0u && dst_h > 0u && dst_w <= SERENA_MEDIA_MAX_VIDEO_DIM
        && dst_h <= SERENA_MEDIA_MAX_VIDEO_DIM && pixel_count <= (SIZE_MAX / 4u)) {
      size_t byte_len = pixel_count * 4u;
      uint8_t *rgba = (uint8_t *)malloc(byte_len);
      if (rgba) {
        for (uint32_t y = 0u; y < dst_h; ++y) {
          size_t sy = ((size_t)y * src_h) / (size_t)dst_h;
          const uint8_t *src_row = base + sy * stride;
          uint8_t *dst_row = rgba + (size_t)y * (size_t)dst_w * 4u;
          for (uint32_t x = 0u; x < dst_w; ++x) {
            size_t sx = ((size_t)x * src_w) / (size_t)dst_w;
            const uint8_t *sp = src_row + sx * 4u;
            uint8_t *dp = dst_row + (size_t)x * 4u;
            dp[0] = sp[2];
            dp[1] = sp[1];
            dp[2] = sp[0];
            dp[3] = sp[3];
          }
        }
        out_frame->width = dst_w;
        out_frame->height = dst_h;
        out_frame->rgba_bytes = rgba;
        out_frame->byte_len = byte_len;
        ok = 1u;
      }
    }
  }
  CVPixelBufferUnlockBaseAddress(pixel_buf, kCVPixelBufferLock_ReadOnly);
  return ok;
}

static uint8_t serena_media_append_pcm_sample(
    CMSampleBufferRef sample, uint8_t **buf_ptr, size_t *len_ptr, size_t *cap_ptr) {
  CMBlockBufferRef block = CMSampleBufferGetDataBuffer(sample);
  if (!block) {
    return 1u;
  }
  size_t chunk_len = CMBlockBufferGetDataLength(block);
  if (chunk_len == 0u) {
    return 1u;
  }
  if (chunk_len > SERENA_MEDIA_MAX_AUDIO_BYTES
      || *len_ptr > SERENA_MEDIA_MAX_AUDIO_BYTES - chunk_len) {
    return 0u;
  }
  size_t needed = *len_ptr + chunk_len;
  if (needed > *cap_ptr) {
    size_t next_cap = *cap_ptr == 0u ? 65536u : *cap_ptr;
    while (next_cap < needed) {
      next_cap = (next_cap > SERENA_MEDIA_MAX_AUDIO_BYTES / 2u)
                     ? SERENA_MEDIA_MAX_AUDIO_BYTES : (next_cap * 2u);
    }
    uint8_t *grown = (uint8_t *)realloc(*buf_ptr, next_cap);
    if (!grown) {
      return 0u;
    }
    *buf_ptr = grown;
    *cap_ptr = next_cap;
  }
  if (CMBlockBufferCopyDataBytes(block, 0u, chunk_len, (*buf_ptr) + *len_ptr)
      != kCMBlockBufferNoErr) {
    return 0u;
  }
  *len_ptr = needed;
  return 1u;
}

static NSDictionary *serena_media_video_output_settings(
    AVAssetTrack *track, uint32_t cap_w, uint32_t cap_h) {
  uint32_t nat_w = 0u;
  uint32_t nat_h = 0u;
  float nat_fps = 0.0f;
  serena_media_track_dimensions(track, NO, &nat_w, &nat_h, &nat_fps);
  uint32_t req_w = 0u;
  uint32_t req_h = 0u;
  serena_media_fit_bounds(nat_w, nat_h, cap_w, cap_h, &req_w, &req_h);
  NSMutableDictionary *settings = [NSMutableDictionary
      dictionaryWithObject:@(kCVPixelFormatType_32BGRA)
                    forKey:(id)kCVPixelBufferPixelFormatTypeKey];
  if (req_w > 0u && req_h > 0u) {
    settings[(id)kCVPixelBufferWidthKey] = @(req_w);
    settings[(id)kCVPixelBufferHeightKey] = @(req_h);
  }
  return settings;
}

static uint8_t serena_media_drain_audio_reader(
    AVAssetReader *reader, AVAssetReaderTrackOutput *output, uint32_t rate,
    uint32_t channels, SerenaMacAudioBuffer *out_buf) {
  uint8_t *pcm = NULL;
  size_t pcm_len = 0u;
  size_t pcm_cap = 0u;
  uint8_t ok = 1u;
  @try {
    while (reader.status == AVAssetReaderStatusReading) {
      CMSampleBufferRef sample = [output copyNextSampleBuffer];
      if (!sample) {
        break;
      }
      if (!serena_media_append_pcm_sample(sample, &pcm, &pcm_len, &pcm_cap)) {
        ok = 0u;
      }
      CFRelease(sample);
      if (!ok) {
        [reader cancelReading];
        break;
      }
    }
  } @catch (NSException *ex) {
    (void)ex;
    [reader cancelReading];
    free(pcm);
    memset(out_buf, 0, sizeof(*out_buf));
    return 0u;
  }
  if (!ok || reader.status == AVAssetReaderStatusFailed || (pcm_len % sizeof(float)) != 0u) {
    free(pcm);
    return 0u;
  }
  out_buf->sample_rate = rate;
  out_buf->channels = channels;
  out_buf->samples = (float *)pcm;
  out_buf->sample_count = pcm_len / sizeof(float);
  return 1u;
}

static uint8_t serena_media_read_video_sample(
    AVURLAsset *asset, AVAssetTrack *track, double clamped_time,
    uint32_t cap_w, uint32_t cap_h, SerenaMacVideoFrame *out_frame) {
  AVAssetReader *reader = nil;
  CMSampleBufferRef sample = NULL;
  @try {
    NSError *err = nil;
    reader = [AVAssetReader assetReaderWithAsset:asset error:&err];
    if (!reader || err) {
      return 0u;
    }
    CMTime start = CMTimeMakeWithSeconds(clamped_time, 600);
    if (!CMTIME_IS_NUMERIC(start)) {
      return 0u;
    }
    reader.timeRange = CMTimeRangeMake(start, CMTimeMakeWithSeconds(2.0, 600));
    NSDictionary *settings = serena_media_video_output_settings(track, cap_w, cap_h);
    AVAssetReaderTrackOutput *output =
        [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:track outputSettings:settings];
    output.alwaysCopiesSampleData = NO;
    if (!output || ![reader canAddOutput:output]) {
      return 0u;
    }
    [reader addOutput:output];
    if (![reader startReading]) {
      return 0u;
    }
    sample = [output copyNextSampleBuffer];
    if (!sample) {
      [reader cancelReading];
      return 0u;
    }
    uint8_t ok = 0u;
    CVPixelBufferRef pixel_buf = CMSampleBufferGetImageBuffer(sample);
    if (pixel_buf) {
      CMTime pts = CMSampleBufferGetPresentationTimeStamp(sample);
      double pts_sec = CMTIME_IS_NUMERIC(pts) ? CMTimeGetSeconds(pts) : clamped_time;
      out_frame->timestamp_seconds = isfinite(pts_sec) ? pts_sec : clamped_time;
      ok = serena_media_copy_bgra_to_rgba(pixel_buf, cap_w, cap_h, out_frame);
    }
    CFRelease(sample);
    sample = NULL;
    [reader cancelReading];
    if (!ok) {
      serena_mac_media_free_video_frame(out_frame);
    }
    return ok;
  } @catch (NSException *ex) {
    (void)ex;
    if (sample) CFRelease(sample);
    if (reader) [reader cancelReading];
    serena_mac_media_free_video_frame(out_frame);
    return 0u;
  }
}

uint8_t serena_mac_media_is_available(void) { return 1u; }

uint8_t serena_mac_media_probe_file(const char *path, SerenaMacMediaInfo *out_info) {
  if (!out_info) {
    return 0u;
  }
  memset(out_info, 0, sizeof(*out_info));
  @autoreleasepool {
    AVURLAsset *asset = serena_media_open_asset(path);
    if (!asset) {
      return 0u;
    }
    NSArray<AVAssetTrack *> *video_tracks = serena_media_load_tracks(asset, AVMediaTypeVideo);
    NSArray<AVAssetTrack *> *audio_tracks = serena_media_load_tracks(asset, AVMediaTypeAudio);
    BOOL has_video = (video_tracks != nil && video_tracks.count > 0u);
    BOOL has_audio = (audio_tracks != nil && audio_tracks.count > 0u);
    if (!has_video && !has_audio) {
      return 0u;
    }
    CMTime dur = serena_media_load_duration(asset);
    double sec = CMTIME_IS_NUMERIC(dur) ? CMTimeGetSeconds(dur) : 0.0;
    if (isfinite(sec) && sec > 0.0) {
      out_info->duration_seconds = sec;
    }
    out_info->has_video = has_video ? 1u : 0u;
    out_info->has_audio = has_audio ? 1u : 0u;
    if (has_video) {
      serena_media_track_dimensions(
          video_tracks.firstObject, YES, &out_info->video_width, &out_info->video_height,
          &out_info->video_fps);
    }
    return 1u;
  }
}

uint8_t serena_mac_media_extract_video_frame_rgba(
    const char *path, double time_seconds, uint32_t max_width, uint32_t max_height,
    SerenaMacVideoFrame *out_frame) {
  if (!out_frame) {
    return 0u;
  }
  memset(out_frame, 0, sizeof(*out_frame));
  if (!isfinite(time_seconds) || time_seconds < 0.0 || time_seconds > SERENA_MEDIA_MAX_TIME_SEC) {
    return 0u;
  }
  uint32_t cap_w = serena_media_clamp_dim(max_width);
  uint32_t cap_h = serena_media_clamp_dim(max_height);
  @autoreleasepool {
    AVURLAsset *asset = serena_media_open_asset(path);
    NSArray<AVAssetTrack *> *tracks =
        asset ? serena_media_load_tracks(asset, AVMediaTypeVideo) : nil;
    AVAssetTrack *track = tracks.firstObject;
    if (!track) {
      return 0u;
    }
    double clamped_time = time_seconds;
    CMTime dur = serena_media_load_duration(asset);
    if (CMTIME_IS_NUMERIC(dur)) {
      double dur_sec = CMTimeGetSeconds(dur);
      if (isfinite(dur_sec) && dur_sec >= 0.0 && clamped_time > dur_sec) {
        clamped_time = dur_sec;
      }
    }
    return serena_media_read_video_sample(asset, track, clamped_time, cap_w, cap_h, out_frame);
  }
}

void serena_mac_media_free_video_frame(SerenaMacVideoFrame *frame) {
  if (!frame) {
    return;
  }
  free(frame->rgba_bytes);
  memset(frame, 0, sizeof(*frame));
}

uint8_t serena_mac_media_decode_audio_pcm(
    const char *path, uint32_t target_sample_rate, uint32_t target_channels,
    SerenaMacAudioBuffer *out_buf) {
  if (!out_buf) {
    return 0u;
  }
  memset(out_buf, 0, sizeof(*out_buf));
  uint32_t rate = target_sample_rate == 0u ? 44100u : target_sample_rate;
  if (rate < 8000u) rate = 8000u;
  if (rate > 192000u) rate = 192000u;
  uint32_t channels = target_channels == 0u ? 2u : target_channels;
  if (channels > 8u) channels = 8u;
  @autoreleasepool {
    AVURLAsset *asset = serena_media_open_asset(path);
    NSArray<AVAssetTrack *> *tracks =
        asset ? serena_media_load_tracks(asset, AVMediaTypeAudio) : nil;
    AVAssetTrack *track = tracks.firstObject;
    if (!track) {
      return 0u;
    }
    AVAssetReader *reader = nil;
    @try {
      NSError *err = nil;
      reader = [AVAssetReader assetReaderWithAsset:asset error:&err];
      if (!reader || err) {
        return 0u;
      }
      NSDictionary *settings = @{
        AVFormatIDKey : @(kAudioFormatLinearPCM),
        AVSampleRateKey : @(rate),
        AVNumberOfChannelsKey : @(channels),
        AVLinearPCMBitDepthKey : @32,
        AVLinearPCMIsFloatKey : @YES,
        AVLinearPCMIsBigEndianKey : @NO,
        AVLinearPCMIsNonInterleaved : @NO,
      };
      AVAssetReaderTrackOutput *output =
          [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:track outputSettings:settings];
      output.alwaysCopiesSampleData = NO;
      if (!output || ![reader canAddOutput:output]) {
        return 0u;
      }
      [reader addOutput:output];
      if (![reader startReading]) {
        return 0u;
      }
      return serena_media_drain_audio_reader(reader, output, rate, channels, out_buf);
    } @catch (NSException *ex) {
      (void)ex;
      if (reader) [reader cancelReading];
      serena_mac_media_free_audio_buffer(out_buf);
      return 0u;
    }
  }
}

void serena_mac_media_free_audio_buffer(SerenaMacAudioBuffer *buf) {
  if (!buf) {
    return;
  }
  free(buf->samples);
  memset(buf, 0, sizeof(*buf));
}
