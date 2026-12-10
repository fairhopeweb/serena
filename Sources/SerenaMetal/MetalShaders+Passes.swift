extension MetalShaders {
  /// Post-processing shaders (13-tap Jimenez / 9-tap tent backdrop blur pyramid, backdrop
  /// composite, separable Gaussian layer blur, uniform clear, and IEC 61966-2-1 present blit).
  static let passesMSL = #"""
    struct FullscreenUV {
      float4 pos [[position]];
      float2 uv;
    };

    vertex FullscreenUV backdrop_blur_vs(uint vi [[vertex_id]]) {
      float2 p = float2(float((vi << 1u) & 2u), float(vi & 2u));
      FullscreenUV o;
      o.pos = float4(p * 2.0f - 1.0f, 0.0f, 1.0f);
      o.uv = float2(p.x, 1.0f - p.y);
      return o;
    }

    inline float4 backdrop_sample(
      texture2d<float> src,
      sampler linear_smp,
      constant BackdropLevelUniform &u,
      float2 uv
    ) {
      return src.sample(linear_smp, clamp(uv, u.region.xy, u.region.zw), level(0.0f));
    }

    fragment float4 backdrop_blur_fs_down(
      FullscreenUV v_in [[stage_in]],
      texture2d<float> src [[texture(0)]],
      sampler linear_smp [[sampler(0)]],
      constant BackdropLevelUniform &u [[buffer(0)]]
    ) {
      float2 t = 1.0f / float2(float(src.get_width()), float(src.get_height()));
      float2 uv = v_in.uv * u.map.xy + u.map.zw;
      float4 a = backdrop_sample(src, linear_smp, u, uv + t * float2(-2.0f, -2.0f));
      float4 b = backdrop_sample(src, linear_smp, u, uv + t * float2(0.0f, -2.0f));
      float4 c = backdrop_sample(src, linear_smp, u, uv + t * float2(2.0f, -2.0f));
      float4 d = backdrop_sample(src, linear_smp, u, uv + t * float2(-1.0f, -1.0f));
      float4 e = backdrop_sample(src, linear_smp, u, uv + t * float2(1.0f, -1.0f));
      float4 f = backdrop_sample(src, linear_smp, u, uv + t * float2(-2.0f, 0.0f));
      float4 g = backdrop_sample(src, linear_smp, u, uv);
      float4 h = backdrop_sample(src, linear_smp, u, uv + t * float2(2.0f, 0.0f));
      float4 i = backdrop_sample(src, linear_smp, u, uv + t * float2(-1.0f, 1.0f));
      float4 j = backdrop_sample(src, linear_smp, u, uv + t * float2(1.0f, 1.0f));
      float4 k = backdrop_sample(src, linear_smp, u, uv + t * float2(-2.0f, 2.0f));
      float4 l = backdrop_sample(src, linear_smp, u, uv + t * float2(0.0f, 2.0f));
      float4 m = backdrop_sample(src, linear_smp, u, uv + t * float2(2.0f, 2.0f));
      float4 mid = (d + e + i + j) * 0.125f;
      float4 q0 = (a + b + g + f) * 0.03125f + (b + c + h + g) * 0.03125f;
      float4 q1 = (f + g + l + k) * 0.03125f + (g + h + m + l) * 0.03125f;
      return mid + q0 + q1;
    }

    fragment float4 backdrop_blur_fs_up(
      FullscreenUV v_in [[stage_in]],
      texture2d<float> src [[texture(0)]],
      texture2d<float> fine [[texture(1)]],
      sampler linear_smp [[sampler(0)]],
      constant BackdropLevelUniform &u [[buffer(0)]]
    ) {
      float2 t = 1.0f / float2(float(src.get_width()), float(src.get_height()));
      float2 uv = v_in.uv * u.map.xy + u.map.zw;
      float4 c = backdrop_sample(src, linear_smp, u, uv) * 4.0f;
      float4 axis = backdrop_sample(src, linear_smp, u, uv + float2(t.x, 0.0f))
        + backdrop_sample(src, linear_smp, u, uv - float2(t.x, 0.0f))
        + backdrop_sample(src, linear_smp, u, uv + float2(0.0f, t.y))
        + backdrop_sample(src, linear_smp, u, uv - float2(0.0f, t.y));
      float4 diag = backdrop_sample(src, linear_smp, u, uv + t)
        + backdrop_sample(src, linear_smp, u, uv - t)
        + backdrop_sample(src, linear_smp, u, uv + float2(t.x, -t.y))
        + backdrop_sample(src, linear_smp, u, uv + float2(-t.x, t.y));
      c = (c + axis * 2.0f + diag) / 16.0f;
      float4 fine_col = fine.sample(linear_smp, clamp(uv, u.region.xy, u.region.zw), level(0.0f));
      return mix(fine_col, c, u.w.x);
    }

    struct BackdropCompOut {
      float4 pos [[position]];
      float4 rect [[flat]];
      float4 radii [[flat]];
      float alpha [[flat]];
      float4 clip [[flat]];
      uint4 fade [[flat]];
    };

    vertex BackdropCompOut backdrop_composite_vs(
      uint vi [[vertex_id]],
      uint iid [[instance_id]],
      constant GlobalsUniform &g [[buffer(0)]],
      const device GPUInstance *instances [[buffer(1)]],
      constant float4 &projection [[buffer(2)]]
    ) {
      GPUInstance i = instances[iid];
      float2 corner = float2(float(vi & 1u), float(vi >> 1u));
      float2 p = i.rect.xy - float2(1.0f) + corner * (i.rect.zw + float2(2.0f));
      float2 size_px = (projection.z > 0.0f) ? projection.zw : g.viewport;
      float2 local = p - projection.xy;
      BackdropCompOut o;
      float nx = local.x / size_px.x * 2.0f - 1.0f;
      float ny = 1.0f - local.y / size_px.y * 2.0f;
      o.pos = float4(nx, ny, 0.0f, 1.0f);
      o.rect = i.rect;
      o.radii = i.radii;
      o.alpha = i.fill.a;
      o.clip = i.clip;
      o.fade = i.fade;
      return o;
    }

    fragment float4 backdrop_composite_fs(
      BackdropCompOut i [[stage_in]],
      constant GlobalsUniform &g [[buffer(0)]],
      constant float4 &projection [[buffer(2)]],
      constant BackdropLevelUniform &u [[buffer(3)]],
      texture2d<float> blurred [[texture(0)]],
      sampler linear_smp [[sampler(0)]]
    ) {
      float2 screen = i.pos.xy + projection.xy;
      float2 half_ext = i.rect.zw * 0.5f;
      float d = sd_rounded(screen - (i.rect.xy + half_ext), half_ext, i.radii);
      float clip = clip_alpha_stops(screen, i.clip, i.fade, g.flags.zw);
      float cov = clamp(0.5f - d, 0.0f, 1.0f) * clip * i.alpha;
      float4 col = blurred.sample(linear_smp, (screen - u.place.xy) / u.place.zw, level(0.0f));
      return col * cov;
    }

    struct FullscreenPos {
      float4 pos [[position]];
    };

    vertex FullscreenPos layer_blur_vs(uint v [[vertex_id]]) {
      float x = float((v << 1u) & 2u) * 2.0f - 1.0f;
      float y = float(v & 2u) * 2.0f - 1.0f;
      return FullscreenPos { float4(x, y, 0.0f, 1.0f) };
    }

    inline float4 layer_blur_bounded(
      texture2d<float> source,
      constant LayerBlurUniforms &u,
      int2 p
    ) {
      if (any(p < int2(0)) || any(p >= int2(u.config.xy))) {
        return float4(0.0f);
      }
      float4 color = safe_read_f(source, p);
      return BLUR_ADDITIVE ? clamp(color, float4(0.0f), float4(1.0f)) : color;
    }

    inline float4 layer_blur_sample_zero(
      texture2d<float> source,
      sampler linear_smp,
      constant LayerBlurUniforms &u,
      float2 p
    ) {
      if (BLUR_ADDITIVE) {
        float2 q = p - 0.5f;
        int2 base = int2(floor(q));
        float2 frac = fract(q);
        float4 a = layer_blur_bounded(source, u, base);
        float4 b = layer_blur_bounded(source, u, base + int2(1, 0));
        float4 c = layer_blur_bounded(source, u, base + int2(0, 1));
        float4 d = layer_blur_bounded(source, u, base + int2(1, 1));
        return mix(mix(a, b, frac.x), mix(c, d, frac.x), frac.y);
      }
      float2 lo = clamp(p + 0.5f, float2(0.0f), float2(1.0f));
      float2 hi = clamp(u.config.xy + 0.5f - p, float2(0.0f), float2(1.0f));
      float2 edge_fade = lo * hi;
      float2 tex_dim = float2(float(source.get_width()), float(source.get_height()));
      float2 uv = clamp(p, float2(0.5f), u.config.xy - 0.5f) / tex_dim;
      return source.sample(linear_smp, uv, level(0.0f)) * edge_fade.x * edge_fade.y;
    }

    fragment float4 layer_blur_fs(
      FullscreenPos v_in [[stage_in]],
      texture2d<float> source [[texture(0)]],
      sampler linear_smp [[sampler(0)]],
      constant LayerBlurUniforms &u [[buffer(0)]]
    ) {
      float4 p = v_in.pos;
      if (BLUR_MODE == 2u) {
        float2 lo = (p.xy - 0.5f) * u.mapping.xy;
        float2 hi = (p.xy + 0.5f) * u.mapping.xy;
        float4 sum = float4(0.0f);
        for (int y = int(floor(lo.y)); y < int(ceil(hi.y)); y++) {
          float wy = max(0.0f, min(hi.y, float(y + 1)) - max(lo.y, float(y)));
          for (int x = int(floor(lo.x)); x < int(ceil(hi.x)); x++) {
            float wx = max(0.0f, min(hi.x, float(x + 1)) - max(lo.x, float(x)));
            sum += layer_blur_bounded(source, u, int2(x, y)) * wx * wy;
          }
        }
        return sum / (u.mapping.x * u.mapping.y);
      }
      if (BLUR_MODE == 3u) {
        return layer_blur_sample_zero(source, linear_smp, u, p.xy * u.mapping.xy);
      }
      float2 axis = (u.config.z > 0.5f) ? float2(0.0f, 1.0f) : float2(1.0f, 0.0f);
      float4 color = layer_blur_sample_zero(source, linear_smp, u, p.xy) * u.taps[0].y;
      uint tap_count = min(uint(max(u.config.w, 0.0f)), 128u);
      for (uint tap = 1u; tap < tap_count; tap++) {
        float2 offset = axis * u.taps[tap].x;
        color += (
          layer_blur_sample_zero(source, linear_smp, u, p.xy + offset)
          + layer_blur_sample_zero(source, linear_smp, u, p.xy - offset)
        ) * u.taps[tap].y;
      }
      return color;
    }

    vertex FullscreenPos clear_color_vs(uint v [[vertex_id]]) {
      float x = float((v << 1u) & 2u) * 2.0f - 1.0f;
      float y = float(v & 2u) * 2.0f - 1.0f;
      return FullscreenPos { float4(x, y, 0.0f, 1.0f) };
    }

    fragment float4 clear_color_fs(constant float4 &clear_color [[buffer(0)]]) {
      return clear_color;
    }

    vertex FullscreenPos present_blit_vs(uint v [[vertex_id]]) {
      float x = float((v << 1u) & 2u) * 2.0f - 1.0f;
      float y = float(v & 2u) * 2.0f - 1.0f;
      return FullscreenPos { float4(x, y, 0.0f, 1.0f) };
    }

    inline float iec_srgb(float c) {
      float v = clamp(c, 0.0f, 1.0f);
      if (v <= 0.0031308f) {
        return v * 12.92f;
      }
      return 1.055f * safe_pow(v, 1.0f / 2.4f) - 0.055f;
    }

    fragment float4 present_blit_fs(
      FullscreenPos v_in [[stage_in]],
      texture2d<float> source [[texture(0)]],
      constant float4 &mode [[buffer(0)]]
    ) {
      float4 src = safe_read_f(source, int2(v_in.pos.xy));
      if (mode.x > 0.5f) {
        return float4(srgb_encode(src.rgb), clamp(src.a, 0.0f, 1.0f));
      }
      if (mode.y > 0.5f) {
        float3 rgb = float3(
          isfinite(src.x) ? src.x : 0.0f,
          isfinite(src.y) ? src.y : 0.0f,
          isfinite(src.z) ? src.z : 0.0f
        );
        return float4(rgb, clamp(src.a, 0.0f, 1.0f));
      }
      return clamp(src, float4(0.0f), float4(1.0f));
    }
    """#
}
