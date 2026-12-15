extension MetalShaders {
  /// Instanced uber-quad fragment shader (`uber_fs`) and dual-source LCD variant (`uber_fs_lcd`).
  static let uberFragmentMSL = "\(uberFragmentBodyMSL)\n\(uberFragmentEntriesMSL)"

  static let uberFragmentBodyMSL = #"""
    inline float fragment_kind(UberOut i) {
      if (PINNED_KIND >= 0.0f) { return PINNED_KIND; }
      return i.params.y;
    }

    inline float4 uber_fs_premul(
      UberOut i,
      constant GlobalsUniform &g,
      constant float4 &projection,
      texture2d<float> glyph_tex,
      texture2d<float> image_tex,
      texture2d<uint> outline_tex,
      thread float4 &lcd_cov
    ) {
      float kind = fragment_kind(i);
      if (kind == KIND_LAYER_END || kind > 11.5f) {
        discard_fragment();
        return float4(0.0f);
      }
      if (kind == KIND_LAYER) {
        float2 screen = i.pos.xy + projection.xy;
        bool is_dst_in = i.params.x == 2.0f;
        bool clamp_unit = i.params.x >= 0.5f;
        float2 p1 = screen;
        if (i.border.y != 0.0f) {
          float2 q = screen - i.border.zw;
          float c = cos(i.border.y);
          float s = sin(i.border.y);
          p1 = i.border.zw + float2(c * q.x + s * q.y, c * q.y - s * q.x);
        }
        float2 rel = p1 - i.rect.xy;
        bool has_scale = i.uv.z > 0.0f && i.uv.w > 0.0f;
        float4 color = float4(0.0f);
        if (i.border.y != 0.0f || has_scale) {
          float2 src_size = has_scale ? i.uv.zw : i.rect.zw;
          float2 src_p = rel;
          if (has_scale) {
            if (i.rect.z > 0.0f && i.rect.w > 0.0f) {
              float2 u_norm = rel / i.rect.zw;
              float2 mapped = float2(
                (i.uv.x < 0.0f) ? (1.0f - u_norm.x) : u_norm.x,
                (i.uv.y < 0.0f) ? (1.0f - u_norm.y) : u_norm.y
              );
              src_p = mapped * src_size;
            } else {
              src_p = float2(-2.0f);
            }
          }
          float2 local = src_p - float2(0.5f);
          float2 base = floor(local);
          float2 f = local - base;
          int2 t0 = int2(base);
          float4 a0 = layer_texel(image_tex, t0, src_size, clamp_unit);
          float4 a1 = layer_texel(image_tex, t0 + int2(1, 0), src_size, clamp_unit);
          float4 b0 = layer_texel(image_tex, t0 + int2(0, 1), src_size, clamp_unit);
          float4 b1 = layer_texel(image_tex, t0 + int2(1, 1), src_size, clamp_unit);
          color = mix(mix(a0, a1, f.x), mix(b0, b1, f.x), f.y);
        } else if (any(rel < float2(0.0f)) || any(rel >= i.rect.zw)) {
          if (!is_dst_in) {
            discard_fragment();
            return float4(0.0f);
          }
          color = float4(0.0f);
        } else {
          color = layer_load(image_tex, int2(floor(rel)), clamp_unit);
        }
        float mask = i.fill.a * clip_alpha_stops(screen, i.clip, i.fade, g.flags.zw);
        if (i.fill.x != 0.0) {
          color.rgb = clamp(color.rgb + i.fill.x * color.a, float3(0.0f), float3(color.a));
        }
        return color * mask * hole_alpha(screen, i.radii);
      }
      float2 screen = i.pos.xy + projection.xy;
      float2 half_ext = i.rect.zw * 0.5f;
      float2 center = i.rect.xy + half_ext;
      float4 col = float4(0.0f);
      if (kind < 0.5f) {
        float d = sd_rounded(screen - center, half_ext, i.radii);
        float soft_px = max(i.params.z, 0.5f);
        float bw = i.params.x;
        if (bw > 0.0f) {
          float4 w = i.uv;
          bool sides = w.z >= 0.0f && any(w != float4(0.0f));
          float inner_cov = 0.0f;
          if (sides) {
            if ((w.y + w.w) < i.rect.z && (w.x + w.z) < i.rect.w) {
              float2 ih = max(half_ext - float2(w.y + w.w, w.x + w.z) * 0.5f, float2(0.0f));
              float2 ic = center + float2(w.w - w.y, w.x - w.z) * 0.5f;
              float4 cut = float4(max(w.x, w.w), max(w.x, w.y), max(w.z, w.y), max(w.z, w.w));
              float4 ir = sign(i.radii) * max(abs(i.radii) - cut, float4(0.0f));
              float inner_d = sd_rounded(screen - ic, ih, ir);
              inner_cov = clamp(0.5f - inner_d / (soft_px * 2.0f), 0.0f, 1.0f);
            }
          } else if (bw < min(half_ext.x, half_ext.y)) {
            inner_cov = clamp(0.5f - (d + bw) / (soft_px * 2.0f), 0.0f, 1.0f);
          }
          col = border_over(i.fill, i.border, d, inner_cov, soft_px, i.params.w);
        } else {
          col = i.fill * clamp(0.5f - d / (soft_px * 2.0f), 0.0f, 1.0f);
        }
      } else if (kind < 1.5f) {
        float4 rad_src = (i.uv.z > 0.0f) ? i.radii.xxxx : i.radii;
        float4 radii = min(abs(rad_src), float4(max(min(half_ext.x, half_ext.y), 0.0f)));
        if (i.params.z <= 0.0f) {
          col = i.fill * clamp(0.5f - sd_rounded(screen - center, half_ext, radii), 0.0f, 1.0f);
        } else {
          float sigma = max(i.params.z, 0.01f);
          col = i.fill * shadow(screen - center, half_ext, sigma, radii);
        }
        if (i.uv.z > 0.0f && i.uv.w > 0.0f) {
          float2 hole = i.uv.zw * 0.5f;
          float hd = sd_rounded(
            screen - (i.rect.xy + i.uv.xy + hole),
            hole,
            float4(i.radii.w)
          );
          col = col * clamp(0.5f + hd, 0.0f, 1.0f);
        }
      } else if (kind > 6.5f) {
        float d = sd_rounded(screen - center, half_ext, i.radii);
        if (kind > 10.5f) {
          float soft_px = max(i.params.z, 0.5f);
          float cov = i.params.z < 0.0f ? 1.0f : clamp(0.5f - d / (soft_px * 2.0f), 0.0f, 1.0f);
          float t0_raw = i.params.x;
          float t1_raw = i.params.w;
          bool lower_open = t0_raw >= 1.5f;
          bool upper_open = t1_raw >= 1.5f;
          float t0 = lower_open ? (t0_raw - 2.0f) : t0_raw;
          float t1 = upper_open ? (t1_raw - 2.0f) : t1_raw;
          float t;
          if (i.params.z < 0.0f) {
            float2 p = screen - i.rect.xy;
            float2 q = float2(dot(p, i.radii.xy), dot(p, i.radii.zw)) + i.uv.xy;
            if (i.params.z < -2.5f) {
              float angle = all(q == float2(0.0f)) ? 0.0f : atan2(q.y, q.x);
              t = fract((angle - i.uv.z) * 0.159154943f) * i.uv.w;
            } else if (i.params.z < -1.5f) {
              t = (length(q) - i.uv.z) * i.uv.w;
            } else {
              t = dot(q, i.uv.zw);
            }
          } else if (i.uv.z > 0.0f) {
            t = length((screen - i.rect.xy - i.uv.xy) / i.uv.zw);
          } else if (i.uv.z < 0.0f) {
            float2 q = screen - i.rect.xy - i.uv.xy;
            float horiz = (q.x < 0.0f) ? -1.57079633f : 1.57079633f;
            float raw_a = (q.y == 0.0f) ? ((q.x == 0.0f) ? 0.0f : horiz) : atan2(q.x, -q.y);
            float turn = (raw_a - i.uv.w) * 0.159154943f;
            t = turn - floor(turn);
          } else {
            t = 0.5f + i.uv.w + dot(screen - center, i.uv.xy);
          }
          if ((lower_open && t < t0) || (upper_open && t >= t1)) {
            col = float4(0.0f);
          } else {
            float span = t1 - t0;
            float safe_span = (span <= 1e-6f) ? 1.0f : span;
            float u = (span <= 1e-6f)
              ? ((t >= t0) ? 1.0f : 0.0f)
              : clamp((t - t0) / safe_span, 0.0f, 1.0f);
            col = mix(i.fill, i.border, u) * cov;
          }
        } else if (kind > 9.5f) {
          float soft_px = max(i.params.z, 0.5f);
          float bw = i.params.x;
          float outer = clamp(0.5f - d / (soft_px * 2.0f), 0.0f, 1.0f);
          float inner = clamp(0.5f - (d + bw) / (soft_px * 2.0f), 0.0f, 1.0f);
          float t = clamp((screen.y - i.rect.y) / max(i.rect.w, 1.0f), 0.0f, 1.0f);
          float2 arc = ring_arc(screen - i.rect.xy, i.rect.zw, i.radii, bw);
          col = mix(i.fill, i.border, t) * ((outer - inner) * dash_cov(arc.x, arc.y, i.uv.xyz));
        } else {
          uint flags = uint(max(i.params.z, 0.0f) + 0.5f);
          bool tinted = (flags & 2u) != 0u;
          bool nearest = (flags & 4u) != 0u;
          bool display_p3 = (flags & 8u) != 0u;
          uint wrap = uint(max(i.params.w, 0.0f) + 0.5f);
          int2 lo = int2(i.uv.xy);
          int2 hi = max(lo + int2(i.uv.zw) - int2(1), lo);
          float4 c = float4(0.0f);
          if (wrap <= 1u) {
            float2 uv_pos = (screen - i.rect.xy) * i.uv.zw / i.rect.zw;
            if (nearest) {
              int2 tc = clamp(lo + int2(floor(uv_pos)), lo, hi);
              c = image_texel(image_tex, g, tc, flags);
            } else {
              float2 local = uv_pos - float2(0.5f);
              float2 base = floor(local);
              float2 f = local - base;
              int2 t0 = clamp(lo + int2(base), lo, hi);
              int2 t1 = clamp(lo + int2(base) + int2(1, 1), lo, hi);
              float4 a0 = image_texel(image_tex, g, t0, flags);
              float4 a1 = image_texel(image_tex, g, int2(t1.x, t0.y), flags);
              float4 b0 = image_texel(image_tex, g, int2(t0.x, t1.y), flags);
              float4 b1 = image_texel(image_tex, g, t1, flags);
              c = mix(mix(a0, a1, f.x), mix(b0, b1, f.x), f.y);
            }
          } else if (i.border.z > 0.0f && i.border.w > 0.0f) {
            int2 dim = hi - lo + int2(1);
            float2 uv_pos = (screen - i.border.xy) * i.uv.zw / i.border.zw;
            if (wrap == 2u) {
              uv_pos = clamp(uv_pos, float2(-1.0f), float2(dim) + float2(1.0f));
            } else {
              float2 period = float2(dim) * ((wrap == 4u) ? 2.0f : 1.0f);
              if (abs(uv_pos.x) > 1048576.0f) {
                uv_pos.x = uv_pos.x - period.x * floor(uv_pos.x / period.x);
              }
              if (abs(uv_pos.y) > 1048576.0f) {
                uv_pos.y = uv_pos.y - period.y * floor(uv_pos.y / period.y);
              }
            }
            if (nearest) {
              int2 b = int2(floor(uv_pos));
              int2 t = lo + int2(wrap_texel(b.x, dim.x, wrap), wrap_texel(b.y, dim.y, wrap));
              c = image_texel(image_tex, g, t, flags);
            } else {
              float2 local = uv_pos - float2(0.5f);
              float2 base = floor(local);
              float2 f = local - base;
              int2 b = int2(base);
              int tx0 = lo.x + wrap_texel(b.x, dim.x, wrap);
              int ty0 = lo.y + wrap_texel(b.y, dim.y, wrap);
              int tx1 = lo.x + wrap_texel(b.x + 1, dim.x, wrap);
              int ty1 = lo.y + wrap_texel(b.y + 1, dim.y, wrap);
              float4 a0 = image_texel(image_tex, g, int2(tx0, ty0), flags);
              float4 a1 = image_texel(image_tex, g, int2(tx1, ty0), flags);
              float4 b0 = image_texel(image_tex, g, int2(tx0, ty1), flags);
              float4 b1 = image_texel(image_tex, g, int2(tx1, ty1), flags);
              c = mix(mix(a0, a1, f.x), mix(b0, b1, f.x), f.y);
            }
          }
          if (display_p3 && !tinted && g.flags.x <= 0.5f) {
            c = float4(p3_to_srgb_linear(c.rgb), c.a);
          }
          float cov = clamp(0.5f - d, 0.0f, 1.0f);
          col = tinted ? (i.fill * (c.a * cov)) : (c * (i.fill.a * cov));
        }
      } else if (kind > 4.5f && kind < 5.5f) {
        col = i.fill * segment(screen, i.radii.xy, i.radii.zw, i.params.x, i.params.z > 0.5f);
      } else if (kind > 5.5f && kind < 6.5f) {
        col = i.fill
          * triangle_cov(screen, i.radii.xy, i.radii.zw, i.uv.xy, i.uv.zw, uint(i.params.x + 0.5f));
      } else if (kind > 2.5f) {
        if (kind < 3.5f) {
          float spread = i.params.x;
          float2 ih = max(half_ext - float2(spread), float2(0.0f));
          float2 q = screen - center - i.uv.xy;
          float lit = 0.0f;
          if (ih.x <= 0.0f || ih.y <= 0.0f) {
            lit = 0.0f;
          } else if (i.params.z < 0.3f) {
            float4 ir = sign(i.radii) * max(abs(i.radii) - float4(spread), float4(0.0f));
            lit = box_cov(q, ih, ir);
          } else {
            float4 max_r = float4(min(ih.x, ih.y));
            float4 ir = max(min(abs(i.radii) - float4(spread), max_r), float4(0.0f));
            lit = shadow(q, ih, i.params.z, ir);
          }
          col = i.fill * box_cov(screen - center, half_ext, i.radii)
            * (1.0f - clamp(lit, 0.0f, 1.0f));
        } else {
          float d = sd_rounded(screen - center, half_ext, i.radii);
          float t = clamp((screen.y - i.rect.y) / max(i.rect.w, 1.0f), 0.0f, 1.0f);
          float soft_px = max(i.params.z, 0.5f);
          float bw = i.params.x;
          if (bw > 0.0f) {
            float4 edge_col = mix(i.border, i.uv, t);
            float inner_cov = 0.0f;
            if (bw < min(half_ext.x, half_ext.y)) {
              inner_cov = clamp(0.5f - (d + bw) / (soft_px * 2.0f), 0.0f, 1.0f);
            }
            col = border_over(i.fill, edge_col, d, inner_cov, soft_px, i.params.w);
          } else {
            col = mix(i.fill, i.uv, t) * clamp(0.5f - d / (soft_px * 2.0f), 0.0f, 1.0f);
          }
        }
      } else {
        bool rotated = i.params.x != 0.0f;
        float cov = 0.0f;
        if (USE_OUTLINE_TEX && i.radii.w > 0.0f) {
          cov = outline_glyph(i, screen, outline_tex, lcd_cov);
        } else if (USE_OUTLINE_TEX && i.radii.x > 0.5f && !(i.uv.z > 0.0f || rotated)) {
          cov = lcd_mask(i, screen, glyph_tex, lcd_cov);
        } else if (i.uv.z > 0.0f || rotated) {
          float2 p = rotated ? i.p : screen;
          if (all(p >= i.rect.xy) && all(p < i.rect.xy + i.rect.zw)) {
            float2 span = (i.uv.z > 0.0f) ? i.uv.zw : i.rect.zw;
            int2 lo = int2(floor(i.uv.xy));
            int2 hi = max(int2(ceil(i.uv.xy + span)) - int2(1), lo);
            float2 local = (p - i.rect.xy) * span / i.rect.zw - float2(0.5f);
            float2 base = floor(local);
            float2 f = local - base;
            int2 t0 = clamp(int2(i.uv.xy + base), lo, hi);
            int2 t1 = clamp(int2(i.uv.xy + base) + int2(1, 1), lo, hi);
            float c00 = safe_read_f(glyph_tex, t0).r;
            float c10 = safe_read_f(glyph_tex, int2(t1.x, t0.y)).r;
            float c01 = safe_read_f(glyph_tex, int2(t0.x, t1.y)).r;
            float c11 = safe_read_f(glyph_tex, t1).r;
            cov = mix(mix(c00, c10, f.x), mix(c01, c11, f.x), f.y);
          }
        } else {
          int2 texel = int2(i.uv.xy + floor(screen - i.rect.xy));
          cov = safe_read_f(glyph_tex, texel).r;
        }
        if (i.params.w < 0.0f) {
          col = float4(rint(cov * 255.0f) / 255.0f);
        } else if (cov > 0.0f) {
          float c_gamma = (i.params.w == 1.0f)
            ? cov
            : safe_pow(clamp(cov, 0.0f, 1.0f), i.params.w);
          col = i.fill * c_gamma;
        }
      }
      float4 source = col * clip_alpha_stops(screen, i.clip, i.fade, g.flags.zw);
      bool flat_fill = kind == 0.0f && i.params.x == 0.0f && i.fill.a > 0.0f && i.fill.a < 1.0f;
      bool gray_mask = kind == 2.0f && i.radii.w == 0.0f && i.radii.x == 0.0f
        && i.params.x == 0.0f && i.uv.z == 0.0f && i.params.w >= 0.0f;
      if (g.flags.y > 0.5f && projection.z == 0.0f && (flat_fill || gray_mask)) {
        return rint(clamp(source, float4(0.0f), float4(1.0f)) * 255.0f) / 255.0f;
      }
      return source;
    }
    """#
}

extension MetalShaders {
  static let uberFragmentEntriesMSL = #"""
    fragment float4 uber_fs_unit_clamp() { return float4(1.0f); }

    fragment float4 uber_fs(
      UberOut i [[stage_in]],
      constant GlobalsUniform &g [[buffer(0)]],
      constant float4 &projection [[buffer(2)]],
      texture2d<float> glyph_tex [[texture(0)]],
      texture2d<float> image_tex [[texture(1)]],
      texture2d<uint> outline_tex [[texture(2)]],
      sampler linear_smp [[sampler(0)]]
    ) {
      (void)linear_smp;
      float4 lcd_cov = float4(0.0f);
      return uber_fs_premul(i, g, projection, glyph_tex, image_tex, outline_tex, lcd_cov);
    }

    struct DualOut {
      float4 color [[color(0), index(0)]];
      float4 blend [[color(0), index(1)]];
    };

    fragment DualOut uber_fs_lcd(
      UberOut i [[stage_in]],
      constant GlobalsUniform &g [[buffer(0)]],
      constant float4 &projection [[buffer(2)]],
      texture2d<float> glyph_tex [[texture(0)]],
      texture2d<float> image_tex [[texture(1)]],
      texture2d<uint> outline_tex [[texture(2)]],
      sampler linear_smp [[sampler(0)]]
    ) {
      (void)linear_smp;
      float4 lcd_cov = float4(0.0f);
      float4 c = uber_fs_premul(i, g, projection, glyph_tex, image_tex, outline_tex, lcd_cov);
      if (lcd_cov.w == 0.0f) {
        return DualOut { c, float4(c.a) };
      }
      float e = i.params.w;
      float raw_mean = (lcd_cov.x + lcd_cov.y + lcd_cov.z) / 3.0f;
      if (raw_mean < 1.0e-5f) {
        return DualOut { float4(0.0f), float4(0.0f) };
      }
      float mean = safe_pow(raw_mean, e);
      if (mean < 1.0e-5f) {
        return DualOut { float4(0.0f), float4(0.0f) };
      }
      float3 k = safe_pow3(max(lcd_cov.xyz, float3(0.0f)), float3(e)) / mean;
      return DualOut { float4(c.rgb * k, c.a), float4(c.a * k, c.a) };
    }
    """#
}
