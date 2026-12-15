/// Embedded unified Metal Shading Language (MSL 2.4+) shader suite providing bit-exact parity
/// with Serena's WGSL shaders (`ShadersWGSL*.swift`) and 128-byte `GPUInstance` / 32-byte
/// `GlobalsUniform` ABI.
package enum MetalShaders {
  /// The fixed-width FNV-1a key expected by the runtime's precompiled library loader.
  package static func sourceHashHex(_ source: String) -> String {
    MetalBinaryArchiveCache.formatHex64(MetalLibraryCacheKey.fnv1a64(source))
  }

  /// Single unified MSL source compiled once per process and specialized via Metal function
  /// constants (`PINNED_KIND`, `USE_OUTLINE_TEX`, `OUTLINE_SUBPIXEL`, `BLUR_MODE`).
  package static let unifiedMSLSource: String = [
    headerAndTypesMSL,
    clipMSL,
    outlineMSL,
    uberVertexAndMathMSL,
    uberFragmentMSL,
    passesMSL,
    effectsMSL,
  ].joined(separator: "\n")

  static let headerAndTypesMSL = #"""
    #include <metal_stdlib>
    using namespace metal;

    constant float PINNED_KIND [[function_constant(0)]];
    constant bool USE_OUTLINE_TEX [[function_constant(1)]];
    constant bool OUTLINE_SUBPIXEL [[function_constant(2)]];
    constant uint BLUR_MODE [[function_constant(3)]];

    constant float KIND_RECT = 0.0f;
    constant float KIND_SHADOW = 1.0f;
    constant float KIND_GLYPH = 2.0f;
    constant float KIND_INSET_SHADOW = 3.0f;
    constant float KIND_VERTICAL_GRADIENT = 4.0f;
    constant float KIND_SEGMENT = 5.0f;
    constant float KIND_TRIANGLE = 6.0f;
    constant float KIND_IMAGE = 7.0f;
    constant float KIND_LAYER = 8.0f;
    constant float KIND_LAYER_END = 9.0f;
    constant float KIND_DASHED_BORDER = 10.0f;
    constant float KIND_RADIAL_GRADIENT = 11.0f;
    constant float KIND_EFFECT = 12.0f;
    constant float KIND_BACKDROP_BLUR = 13.0f;

    struct GlobalsUniform {
      float2 viewport;
      float2 split_time;
      float4 flags;
    };
    static_assert(sizeof(GlobalsUniform) == 32, "GlobalsUniform must be 32 bytes");

    struct GPUInstance {
      float4 rect;
      float4 radii;
      float4 fill;
      float4 border;
      float4 params;
      float4 uv;
      float4 clip;
      uint4 fade;
    };
    static_assert(sizeof(GPUInstance) == 128, "GPUInstance must be 128 bytes");

    struct BackdropLevelUniform {
      float4 w;
      float4 region;
      float4 map;
      float4 place;
    };
    static_assert(sizeof(BackdropLevelUniform) == 64, "BackdropLevelUniform must be 64 bytes");

    struct LayerBlurUniforms {
      float4 config;
      float4 mapping;
      float4 taps[128];
    };
    static_assert(sizeof(LayerBlurUniforms) == 2080, "LayerBlurUniforms must be 2080 bytes");

    struct UberOut {
      float4 pos [[position]];
      float2 p;
      float4 rect [[flat]];
      float4 radii [[flat]];
      float4 fill [[flat]];
      float4 border [[flat]];
      float4 params [[flat]];
      float4 uv [[flat]];
      float4 clip [[flat]];
      uint4 fade [[flat]];
    };

    inline float4 safe_read_f(texture2d<float> tex, int2 coord) {
      int w = int(tex.get_width());
      int h = int(tex.get_height());
      if (coord.x < 0 || coord.y < 0 || coord.x >= w || coord.y >= h) {
        return float4(0.0f);
      }
      return tex.read(uint2(uint(coord.x), uint(coord.y)), 0);
    }

    inline uint4 safe_read_u(texture2d<uint> tex, int2 coord) {
      int w = int(tex.get_width());
      int h = int(tex.get_height());
      if (coord.x < 0 || coord.y < 0 || coord.x >= w || coord.y >= h) {
        return uint4(0u);
      }
      return tex.read(uint2(uint(coord.x), uint(coord.y)), 0);
    }

    inline float safe_pow(float x, float y) {
      return x > 0.0f ? pow(x, y) : (y == 0.0f ? 1.0f : 0.0f);
    }

    inline float3 safe_pow3(float3 x, float3 y) {
      return float3(safe_pow(x.x, y.x), safe_pow(x.y, y.y), safe_pow(x.z, y.z));
    }
    """#

  static let clipMSL = #"""
    constant float CONTINUOUS_K = 1.52866483f;

    inline float sd_continuous(float2 p, float2 half_ext, float r) {
      float e = CONTINUOUS_K * r;
      float2 q = half_ext - abs(p);
      float2 v = float2(e) - q;
      if (v.x <= 0.0f || v.y <= 0.0f) {
        return max(-q.x, -q.y);
      }
      float u = atan2(v.y, v.x) * (4.0f / 3.14159265f) - 1.0f;
      float u2 = u * u;
      float poly = 1.14602295f + u2 * (-0.37573161f + u2 * (0.30796609f - 0.07724354f * u2));
      return length(v) - e * poly;
    }

    inline float sd_rounded(float2 p, float2 half_ext, float4 radii) {
      float r = radii.x;
      if (p.x > 0.0f) {
        r = (p.y > 0.0f) ? radii.z : radii.y;
      } else {
        r = (p.y > 0.0f) ? radii.w : radii.x;
      }
      float max_r = max(min(half_ext.x, half_ext.y), 0.0f);
      if (r < 0.0f) {
        return sd_continuous(p, half_ext, min(-r, max_r));
      }
      r = min(r, max_r);
      float2 q = abs(p) - half_ext + float2(r);
      return min(max(q.x, q.y), 0.0f) + length(max(q, float2(0.0f))) - r;
    }

    inline float ramp(float d, float fade) {
      if (fade == 0.0f) {
        return clamp(d + 0.5f, 0.0f, 1.0f);
      }
      float x = clamp(d / abs(fade), 0.0f, 1.0f);
      if (fade < 0.0f) {
        return x;
      }
      return x * x * (3.0f - 2.0f * x);
    }

    inline float ramp_stops(float d, float fade, float4 ts, float4 ys) {
      if (fade == 0.0f) {
        return clamp(d + 0.5f, 0.0f, 1.0f);
      }
      float w = abs(fade);
      if (d >= w) { return 1.0f; }
      if (d <= 0.0f) { return 0.0f; }
      float x = d / w;
      float px = 0.0f;
      float py = 0.0f;
      for (uint k = 0u; k < 4u; k++) {
        float nx = ts[k];
        float ny = ys[k];
        if (x <= nx) {
          float span = nx - px;
          if (span > 1e-6f) {
            return mix(py, ny, (x - px) / span);
          }
          return ny;
        }
        px = nx;
        py = ny;
      }
      return 1.0f;
    }

    inline float4 unpack_clip_radii(uint w) {
      if (w == 0u) { return float4(0.0f); }
      if ((w & 0x60000000u) != 0x60000000u) {
        return float4(as_type<float>(w));
      }
      float rad_step = ((w & 0x10000000u) != 0u) ? 2.0f : 0.5f;
      float sgn = ((w & 0x80000000u) != 0u) ? -1.0f : 1.0f;
      return float4(
        float(w & 0x7fu),
        float((w >> 7u) & 0x7fu),
        float((w >> 14u) & 0x7fu),
        float((w >> 21u) & 0x7fu)
      ) * (rad_step * sgn);
    }

    inline float unpack_f16(uint h) {
      uint sign_bits = (h & 0x8000u) << 16u;
      uint exp_bits = (h >> 10u) & 0x1Fu;
      uint mant = h & 0x03FFu;
      uint sub = sign_bits | as_type<uint>(float(mant) * (1.0f / 16777216.0f));
      uint norm = sign_bits | ((exp_bits + 112u) << 23u) | (mant << 13u);
      uint qnan = (mant != 0u) ? 0x00400000u : 0u;
      uint inf_nan = sign_bits | 0x7F800000u | (mant << 13u) | qnan;
      uint bits = (exp_bits == 0u) ? sub : ((exp_bits == 31u) ? inf_nan : norm);
      return as_type<float>(bits);
    }

    inline float2 unpack_f16x2(uint packed) {
      return float2(unpack_f16(packed & 0xFFFFu), unpack_f16(packed >> 16u));
    }

    inline float clip_alpha_stops(float2 p, float4 c, uint4 packed, float2 stops) {
      float4 f = float4(0.0f);
      if ((packed.x | packed.y) != 0u) {
        f = float4(unpack_f16x2(packed.x), unpack_f16x2(packed.y));
      }
      float4 hard = float4(p - c.xy, c.zw - p);
      float alpha = 1.0f;
      if (packed.z == 0u) {
        alpha = ramp(hard.x, f.x) * ramp(hard.y, f.y)
          * ramp(hard.z, f.z) * ramp(hard.w, f.w);
      } else if ((packed.z & 0x80808080u) == 0u) {
        for (uint edge_idx = 0u; edge_idx < 4u; edge_idx++) {
          uint off_u = (packed.z >> (edge_idx * 8u)) & 0x7Fu;
          float a;
          if (off_u >= 127u) {
            a = ramp(hard[edge_idx], 0.0f);
          } else if (off_u > 0u) {
            float offset = float(off_u) * (1.0f / 127.0f);
            float shifted = hard[edge_idx] + offset * abs(f[edge_idx]);
            a = min(ramp(hard[edge_idx], 0.0f), ramp(shifted, f[edge_idx]));
          } else {
            a = ramp(hard[edge_idx], f[edge_idx]);
          }
          alpha *= a;
        }
      } else {
        uint lo = uint(stops.x + 0.5f);
        uint hi = uint(stops.y + 0.5f);
        float inv200 = 1.0f / 200.0f;
        float4 ts = float4(
          float(lo & 0xFFu),
          float((lo >> 16u) & 0xFFu),
          float((hi >> 8u) & 0xFFu),
          200.0f
        ) * inv200;
        float4 ys = float4(
          float((lo >> 8u) & 0xFFu),
          float(hi & 0xFFu),
          float((hi >> 16u) & 0xFFu),
          200.0f
        ) * inv200;
        for (uint edge_idx = 0u; edge_idx < 4u; edge_idx++) {
          uint raw_off = (packed.z >> (edge_idx * 8u)) & 0xFFu;
          bool is_stops = (raw_off & 0x80u) != 0u;
          uint off_u = raw_off & 0x7Fu;
          float a;
          if (off_u >= 127u) {
            a = ramp(hard[edge_idx], 0.0f);
          } else if (off_u > 0u) {
            float shifted = hard[edge_idx] + (float(off_u) * (1.0f / 127.0f)) * abs(f[edge_idx]);
            float r = is_stops
              ? ramp_stops(shifted, f[edge_idx], ts, ys)
              : ramp(shifted, f[edge_idx]);
            a = min(ramp(hard[edge_idx], 0.0f), r);
          } else if (is_stops) {
            a = ramp_stops(hard[edge_idx], f[edge_idx], ts, ys);
          } else {
            a = ramp(hard[edge_idx], f[edge_idx]);
          }
          alpha *= a;
        }
      }
      if (packed.w != 0u) {
        float2 half_ext = (c.zw - c.xy) * 0.5f;
        float d = sd_rounded(p - c.xy - half_ext, half_ext, unpack_clip_radii(packed.w));
        alpha *= clamp(0.5f - d, 0.0f, 1.0f);
      }
      return alpha;
    }

    inline float clip_alpha(float2 p, float4 c, uint4 packed) {
      return clip_alpha_stops(p, c, packed, float2(0.0f));
    }
    """#
}

extension MetalShaders {
  private static let effectInputsMSL = #"""
    struct EffectInputs {
      device const float4 *values;
      uint count;
      texture2d<float> auxiliary0;
      texture2d<float> auxiliary1;
      sampler linear_smp;
    };

    inline float4 effect_uniform(thread const EffectInputs &inputs, uint i) {
      return i < inputs.count ? inputs.values[i] : float4(0.0f);
    }

    inline float4 effect_sample(thread const EffectInputs &inputs, uint slot, float2 uv) {
      if (slot == 0u) { return inputs.auxiliary0.sample(inputs.linear_smp, uv, level(0)); }
      if (slot == 1u) { return inputs.auxiliary1.sample(inputs.linear_smp, uv, level(0)); }
      return float4(0.0f);
    }
    """#

  /// Composes a standalone MSL library splicing a custom `eval_custom_effect` fragment function.
  static func customEffectMSL(body: String) -> String {
    let customEntry = #"""
      fragment float4 effect_custom_fs(
        EffectOut v_in [[stage_in]],
        constant EffectPassUniform &pass_u [[buffer(0)]],
        constant GPUEffectPayload &payload [[buffer(1)]],
        device const float4 *arena [[buffer(2)]],
        texture2d<float> auxiliary0 [[texture(2)]],
        texture2d<float> auxiliary1 [[texture(3)]],
        texture2d<float> backdrop_tex [[texture(0)]],
        texture2d<float> blurred_tex [[texture(1)]],
        sampler linear_smp [[sampler(0)]]
      ) {
        if (!eff_valid_rect(payload.rect)) { return float4(0.0f); }
        float opacity = isfinite(payload.timing.w) ? clamp(payload.timing.w, 0.0f, 1.0f) : 0.0f;
        if (opacity <= 0.0f) { return float4(0.0f); }
        float2 p = v_in.pos.xy + pass_u.projection.xy;
        float clip_cov = clip_alpha_stops(p, payload.clip, pass_u.fade, pass_u.flags.zw);
        if (clip_cov <= 0.0f) { return float4(0.0f); }
        float2 half_ext = payload.rect.zw * 0.5f;
        float2 local = p - (payload.rect.xy + half_ext);
        float2 uv = clamp((p - payload.rect.xy) / max(payload.rect.zw, float2(1e-4f)), 0.0f, 1.0f);
        float d = sd_rounded(local, half_ext, payload.radii);
        float shape_cov = clamp(0.5f - d, 0.0f, 1.0f);
        if (shape_cov <= 0.0f) { return float4(0.0f); }
        float4 bg = eff_sample_place(backdrop_tex, linear_smp, pass_u.backdrop_place, p);
        float4 blur_bg = eff_sample_place(blurred_tex, linear_smp, pass_u.backdrop_place, p);
        EffectInputs inputs = {
          arena + as_type<uint>(payload.bars3.x), as_type<uint>(payload.bars3.y),
          auxiliary0, auxiliary1, linear_smp
        };
        return eval_custom_effect(p, uv, payload, bg, blur_bg, inputs)
          * (shape_cov * opacity * clip_cov);
      }
      """#
    return [headerAndTypesMSL, clipMSL, effectsMSL, effectInputsMSL, body, customEntry]
      .joined(separator: "\n")
  }
}
