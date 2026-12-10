#include "include/cserena_mac_desktop.h"
#include "serena_mac_objc_internal.h"

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <QuartzCore/QuartzCore.h>
#include <math.h>
#include <string.h>

#define SERENA_SPELL_MAX_INPUT_BYTES (16u * 1024u * 1024u)

/* MARK: - HDR / EDR CAMetalLayer Color Space & Screen Headroom */

static CFStringRef serena_color_space_name(uint8_t color_space, uint8_t enable_edr) {
  if (color_space > SERENA_MAC_COLOR_SPACE_EXTENDED_LINEAR_SRGB) {
    return NULL;
  }
  if (enable_edr != 0u) {
    return kCGColorSpaceExtendedLinearSRGB;
  }
  switch (color_space) {
    case SERENA_MAC_COLOR_SPACE_SRGB:
      return kCGColorSpaceSRGB;
    case SERENA_MAC_COLOR_SPACE_DISPLAY_P3:
      return kCGColorSpaceDisplayP3;
    case SERENA_MAC_COLOR_SPACE_EXTENDED_LINEAR_SRGB:
      return kCGColorSpaceExtendedLinearSRGB;
    default:
      return NULL;
  }
}

static CAEDRMetadata *serena_make_edr_metadata(uint8_t enable_edr, uint8_t edr_metadata) {
  if (enable_edr == 0u) return nil;
  switch (edr_metadata) {
    case SERENA_MAC_EDR_METADATA_HDR10:
      return [CAEDRMetadata HDR10MetadataWithMinLuminance:0.005f
                                             maxLuminance:1000.0f
                                       opticalOutputScale:100.0f];
    case SERENA_MAC_EDR_METADATA_HLG:
      return [CAEDRMetadata HLGMetadata];
    default:
      return nil;
  }
}

uint8_t serena_mac_metal_configure_color_space(
    void *ca_metal_layer,
    uint8_t color_space,
    uint8_t enable_edr,
    uint8_t edr_metadata
) {
  if (!ca_metal_layer || edr_metadata > SERENA_MAC_EDR_METADATA_HLG) {
    return 0u;
  }
  CFStringRef cs_name = serena_color_space_name(color_space, enable_edr);
  if (!cs_name) {
    return 0u;
  }
  @autoreleasepool {
    id obj = SERENA_BRIDGE(ca_metal_layer);
    if (![obj isKindOfClass:[CAMetalLayer class]]) {
      return 0u;
    }
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(cs_name);
    if (!cs) {
      return 0u;
    }
    CAMetalLayer *layer = (CAMetalLayer *)obj;
    CAEDRMetadata *metadata = serena_make_edr_metadata(enable_edr, edr_metadata);
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    layer.colorspace = cs;
    layer.wantsExtendedDynamicRangeContent = (enable_edr != 0u) ? YES : NO;
    layer.EDRMetadata = metadata;
    [CATransaction commit];
    CGColorSpaceRelease(cs);
    return 1u;
  }
}

uint8_t serena_mac_metal_layer_color_space(void *ca_metal_layer) {
  if (!ca_metal_layer) return 0xFFu;
  @autoreleasepool {
    id obj = SERENA_BRIDGE(ca_metal_layer);
    if (![obj isKindOfClass:[CAMetalLayer class]]) {
      return 0xFFu;
    }
    CAMetalLayer *layer = (CAMetalLayer *)obj;
    CGColorSpaceRef cs = layer.colorspace;
    if (!cs) return 0xFFu;
    CFStringRef name = CGColorSpaceGetName(cs);
    if (!name) return 0xFFu;
    if (CFEqual(name, kCGColorSpaceExtendedLinearSRGB)) {
      return SERENA_MAC_COLOR_SPACE_EXTENDED_LINEAR_SRGB;
    }
    if (CFEqual(name, kCGColorSpaceDisplayP3)) {
      return SERENA_MAC_COLOR_SPACE_DISPLAY_P3;
    }
    if (CFEqual(name, kCGColorSpaceSRGB)) {
      return SERENA_MAC_COLOR_SPACE_SRGB;
    }
    return 0xFFu;
  }
}

uint8_t serena_mac_screen_edr_headroom(float *out_current, float *out_potential) {
  float current = 1.0f;
  float potential = 1.0f;
  @autoreleasepool {
    if ([NSThread isMainThread]) {
      NSScreen *screen = [NSScreen mainScreen];
      if (!screen) {
        screen = [[NSScreen screens] firstObject];
      }
      if (screen) {
        CGFloat raw_cur = [screen maximumExtendedDynamicRangeColorComponentValue];
        CGFloat raw_pot = [screen maximumPotentialExtendedDynamicRangeColorComponentValue];
        if (isfinite(raw_cur) && raw_cur >= 1.0) {
          current = (float)raw_cur;
        }
        if (isfinite(raw_pot) && raw_pot >= (double)current) {
          potential = (float)raw_pot;
        } else {
          potential = current;
        }
      }
    }
  }
  if (out_current) *out_current = current;
  if (out_potential) *out_potential = potential;
  return 1u;
}

/* MARK: - Native Spellcheck (NSSpellChecker) */

static NSString *serena_spell_language(const char *language) {
  if (!language || language[0] == '\0') {
    return @"en";
  }
  NSString *lang = [NSString stringWithUTF8String:language];
  return (lang && lang.length > 0u) ? lang : @"en";
}

size_t serena_mac_spell_check_utf8(
    const char *utf8_text,
    size_t utf8_len,
    const char *language,
    SerenaMacSpellRange *out_ranges,
    size_t max_ranges
) {
  if (!utf8_text || utf8_len == 0u || utf8_len > SERENA_SPELL_MAX_INPUT_BYTES) {
    return 0u;
  }
  @autoreleasepool {
    NSString *text = [[NSString alloc] initWithBytes:utf8_text
                                              length:utf8_len
                                            encoding:NSUTF8StringEncoding];
    if (!text || text.length == 0u) {
      serena_drop_local(text);
      return 0u;
    }
    NSString *lang = serena_spell_language(language);
    size_t written = 0u;
    @synchronized([NSSpellChecker class]) {
      NSSpellChecker *checker = [NSSpellChecker sharedSpellChecker];
      NSUInteger utf16_len = text.length;
      NSUInteger cursor = 0u;
      NSUInteger prev_utf16 = 0u;
      size_t prev_utf8 = 0u;
      while (cursor < utf16_len) {
        NSRange range = [checker checkSpellingOfString:text
                                            startingAt:(NSInteger)cursor
                                              language:lang
                                                  wrap:NO
                                inSpellDocumentWithTag:0
                                             wordCount:NULL];
        if (range.location == NSNotFound || range.length == 0u
            || range.location < prev_utf16 || range.location > utf16_len
            || range.length > utf16_len - range.location) {
          break;
        }
        NSRange prefix_range = NSMakeRange(prev_utf16, range.location - prev_utf16);
        size_t prefix_bytes = [[text substringWithRange:prefix_range]
            lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        size_t word_bytes = [[text substringWithRange:range]
            lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        size_t byte_offset = prev_utf8 + prefix_bytes;
        if (out_ranges && written < max_ranges) {
          out_ranges[written].byte_offset = byte_offset;
          out_ranges[written].byte_length = word_bytes;
          written += 1u;
        } else if (!out_ranges) {
          written += 1u;
        }
        NSUInteger next_cursor = range.location + range.length;
        prev_utf16 = next_cursor;
        prev_utf8 = byte_offset + word_bytes;
        if (next_cursor <= cursor || (out_ranges && written >= max_ranges)) {
          break;
        }
        cursor = next_cursor;
      }
    }
    serena_drop_local(text);
    return written;
  }
}

size_t serena_mac_spell_guesses_utf8(
    const char *utf8_word,
    size_t utf8_len,
    const char *language,
    char *out_buf,
    size_t out_buf_cap
) {
  if (!utf8_word || utf8_len == 0u || utf8_len > 1024u || !out_buf || out_buf_cap == 0u) {
    return 0u;
  }
  @autoreleasepool {
    NSString *word = [[NSString alloc] initWithBytes:utf8_word
                                              length:utf8_len
                                            encoding:NSUTF8StringEncoding];
    if (!word || word.length == 0u) {
      serena_drop_local(word);
      return 0u;
    }
    NSString *lang = serena_spell_language(language);
    size_t written = 0u;
    @synchronized([NSSpellChecker class]) {
      NSSpellChecker *checker = [NSSpellChecker sharedSpellChecker];
      NSArray<NSString *> *guesses = [checker guessesForWordRange:NSMakeRange(0u, word.length)
                                                         inString:word
                                                         language:lang
                                           inSpellDocumentWithTag:0];
      for (NSString *guess in guesses) {
        const char *c_str = [guess UTF8String];
        if (!c_str || c_str[0] == '\0') continue;
        size_t g_len = strlen(c_str);
        if (g_len + 1u > out_buf_cap - written) break;
        memcpy(out_buf + written, c_str, g_len);
        out_buf[written + g_len] = '\0';
        written += g_len + 1u;
      }
    }
    serena_drop_local(word);
    return written;
  }
}
