extension ShadersWGSL {
  /// Uber-quad fragment entry implementing all renderable `PrimitiveKind` branches.
  static let uberFragmentWGSL =
    "\(uberFragmentHeadWGSL)\n\(rectShadowFragmentWGSL) \(uberFragmentTailWGSL)"

  /// Compact classic fragment entry reusing the shared `.rect`/`.shadow` branches with simple
  /// axis-aligned clip and no fade or texture reads.
  static let classicRectShadowFragmentWGSL = """
    @fragment
    fn fs(i: Out) -> @location(0) vec4<f32> {
      let kind = i.params.y;
      let screen = i.pos.xy + projection.xy;
      let half = i.rect.zw * 0.5;
      let center = i.rect.xy + half;
      var col = vec4<f32>(0.0);
    \(rectShadowFragmentWGSL)
      let hard = clamp(
        vec4<f32>(screen - i.clip.xy, i.clip.zw - screen) + vec4<f32>(0.5),
        vec4<f32>(0.0),
        vec4<f32>(1.0),
      );
      let source = col * (hard.x * hard.y * hard.z * hard.w);
      let flat_fill = kind == 0.0 && i.params.x == 0.0 && i.fill.a > 0.0 && i.fill.a < 1.0;
      if (g.flags.y > 0.5 && projection.z == 0.0 && flat_fill) {
        return round(clamp(source, vec4<f32>(0.0), vec4<f32>(1.0)) * 255.0) / 255.0;
      }
      return source;
    }
    """

  private static let uberFragmentHeadWGSL = #"""
    const PINNED_KIND: f32 = -1.0;

    @fragment
    fn fs_unit_clamp(i: Out) -> @location(0) vec4<f32> {
      return vec4<f32>(1.0);
    }

    fn fragment_kind(i: Out) -> f32 {
      if (PINNED_KIND >= 0.0) { return PINNED_KIND; }
      return i.params.y;
    }

    @fragment
    fn fs(i: Out) -> @location(0) vec4<f32> {
      let kind = fragment_kind(i);
      if (kind == KIND_LAYER_END || kind > 11.5) { discard; }
      if (kind == KIND_LAYER) {
        let screen = i.pos.xy + projection.xy;
        let is_dst_in = i.params.x == 2.0;
        let clamp_unit = i.params.x >= 0.5;
        var p1 = screen;
        if (i.border.y != 0.0) {
          let q = screen - i.border.zw;
          let c = cos(i.border.y);
          let s = sin(i.border.y);
          p1 = i.border.zw + vec2<f32>(c * q.x + s * q.y, c * q.y - s * q.x);
        }
        let rel = p1 - i.rect.xy;
        let has_scale = i.uv.z > 0.0 && i.uv.w > 0.0;
        var color = vec4<f32>(0.0);
        if (i.border.y != 0.0 || has_scale) {
          let src_size = select(i.rect.zw, i.uv.zw, has_scale);
          var src_p = rel;
          if (has_scale) {
            if (i.rect.z > 0.0 && i.rect.w > 0.0) {
              let u_norm = rel / i.rect.zw;
              let mapped = vec2<f32>(
                select(u_norm.x, 1.0 - u_norm.x, i.uv.x < 0.0),
                select(u_norm.y, 1.0 - u_norm.y, i.uv.y < 0.0),
              );
              src_p = mapped * src_size;
            } else {
              src_p = vec2<f32>(-2.0);
            }
          }
          let local = src_p - vec2<f32>(0.5);
          let base = floor(local);
          let f = local - base;
          let t0 = vec2<i32>(base);
          let a0 = layer_texel(t0, src_size, clamp_unit);
          let a1 = layer_texel(t0 + vec2<i32>(1, 0), src_size, clamp_unit);
          let b0 = layer_texel(t0 + vec2<i32>(0, 1), src_size, clamp_unit);
          let b1 = layer_texel(t0 + vec2<i32>(1, 1), src_size, clamp_unit);
          color = mix(mix(a0, a1, f.x), mix(b0, b1, f.x), f.y);
        } else if (any(rel < vec2<f32>(0.0)) || any(rel >= i.rect.zw)) {
          if (!is_dst_in) { discard; }
          color = vec4<f32>(0.0);
        } else {
          color = layer_load(vec2<i32>(floor(rel)), clamp_unit);
        }
        let mask = i.fill.a * clip_alpha_stops(screen, i.clip, i.fade, g.flags.zw);
        if (i.fill.x != 0.0) {
          let rgb = clamp(color.rgb + vec3<f32>(i.fill.x * color.a),
            vec3<f32>(0.0), vec3<f32>(color.a));
          color = vec4<f32>(rgb, color.a);
        }
        return color * mask * hole_alpha(screen, i.radii);
      }
      let screen = i.pos.xy + projection.xy;
      let half = i.rect.zw * 0.5;
      let center = i.rect.xy + half;
      var col = vec4<f32>(0.0);
    """#

  static let rectShadowFragmentWGSL = #"""
      if (kind < 0.5) {
        let d = sd_rounded(screen - center, half, i.radii);
        let soft = max(i.params.z, 0.5);
        let bw = i.params.x;
        if (bw > 0.0) {
          let w = i.uv;
          let sides = w.z >= 0.0 && any(w != vec4<f32>(0.0));
          var inner_cov = 0.0;
          if (sides) {
            if ((w.y + w.w) < i.rect.z && (w.x + w.z) < i.rect.w) {
              let ih = max(half - vec2<f32>(w.y + w.w, w.x + w.z) * 0.5, vec2<f32>(0.0));
              let ic = center + vec2<f32>(w.w - w.y, w.x - w.z) * 0.5;
              let cut = vec4<f32>(max(w.x, w.w), max(w.x, w.y), max(w.z, w.y), max(w.z, w.w));
              let ir = sign(i.radii) * max(abs(i.radii) - cut, vec4<f32>(0.0));
              let inner_d = sd_rounded(screen - ic, ih, ir);
              inner_cov = clamp(0.5 - inner_d / (soft * 2.0), 0.0, 1.0);
            }
          } else if (bw < min(half.x, half.y)) {
            inner_cov = clamp(0.5 - (d + bw) / (soft * 2.0), 0.0, 1.0);
          }
          col = border_over(i.fill, i.border, d, inner_cov, soft, i.params.w);
        } else {
          col = i.fill * clamp(0.5 - d / (soft * 2.0), 0.0, 1.0);
        }
      } else if (kind < 1.5) {
        let rad_src = select(i.radii, i.radii.xxxx, i.uv.z > 0.0);
        let radii = min(abs(rad_src), vec4<f32>(max(min(half.x, half.y), 0.0)));
        if (i.params.z <= 0.0) {
          col = i.fill * clamp(0.5 - sd_rounded(screen - center, half, radii), 0.0, 1.0);
        } else {
          let sigma = max(i.params.z, 0.01);
          col = i.fill * shadow(screen - center, half, sigma, radii);
        }
        if (i.uv.z > 0.0 && i.uv.w > 0.0) {
          let hole = i.uv.zw * 0.5;
          let hd = sd_rounded(screen - (i.rect.xy + i.uv.xy + hole), hole, vec4<f32>(i.radii.w));
          col = col * clamp(0.5 + hd, 0.0, 1.0);
        }
      }
    """#

  private static let uberFragmentTailWGSL = #"""
    else if (kind > 6.5) {
        let d = sd_rounded(screen - center, half, i.radii);
        if (kind > 10.5) {
          let soft = max(i.params.z, 0.5);
          let cov = select(clamp(0.5 - d / (soft * 2.0), 0.0, 1.0), 1.0, i.params.z < 0.0);
          let t0_raw = i.params.x;
          let t1_raw = i.params.w;
          let lower_open = t0_raw >= 1.5;
          let upper_open = t1_raw >= 1.5;
          let t0 = select(t0_raw, t0_raw - 2.0, lower_open);
          let t1 = select(t1_raw, t1_raw - 2.0, upper_open);
          var t: f32;
          if (i.params.z < 0.0) {
            let p = screen - i.rect.xy;
            let q = vec2<f32>(dot(p, i.radii.xy), dot(p, i.radii.zw)) + i.uv.xy;
            if (i.params.z < -2.5) {
              let angle = select(atan2(q.y, q.x), 0.0, all(q == vec2<f32>(0.0)));
              t = fract((angle - i.uv.z) * 0.159154943) * i.uv.w;
            } else if (i.params.z < -1.5) {
              t = (length(q) - i.uv.z) * i.uv.w;
            } else {
              t = dot(q, i.uv.zw);
            }
          } else if (i.uv.z > 0.0) {
            t = length((screen - i.rect.xy - i.uv.xy) / i.uv.zw);
          } else if (i.uv.z < 0.0) {
            let q = screen - i.rect.xy - i.uv.xy;
            let horiz = select(1.57079633, -1.57079633, q.x < 0.0);
            let raw_a = select(atan2(q.x, -q.y), select(horiz, 0.0, q.x == 0.0), q.y == 0.0);
            let turn = (raw_a - i.uv.w) * 0.159154943;
            t = turn - floor(turn);
          } else {
            t = 0.5 + i.uv.w + dot(screen - center, i.uv.xy);
          }
          if ((lower_open && t < t0) || (upper_open && t >= t1)) {
            col = vec4<f32>(0.0);
          } else {
            let span = t1 - t0;
            let safe_span = select(span, 1.0, span <= 1e-6);
            let u = select(
              clamp((t - t0) / safe_span, 0.0, 1.0),
              select(0.0, 1.0, t >= t0),
              span <= 1e-6,
            );
            col = mix(i.fill, i.border, u) * cov;
          }
        } else if (kind > 9.5) {
          let soft = max(i.params.z, 0.5);
          let bw = i.params.x;
          let outer = clamp(0.5 - d / (soft * 2.0), 0.0, 1.0);
          let inner = clamp(0.5 - (d + bw) / (soft * 2.0), 0.0, 1.0);
          let t = clamp((screen.y - i.rect.y) / max(i.rect.w, 1.0), 0.0, 1.0);
          let arc = ring_arc(screen - i.rect.xy, i.rect.zw, i.radii, bw);
          col = mix(i.fill, i.border, t) * ((outer - inner) * dash_cov(arc.x, arc.y, i.uv.xyz));
        } else {
          let flags = u32(max(i.params.z, 0.0) + 0.5);
          let tinted = (flags & 2u) != 0u;
          let nearest = (flags & 4u) != 0u;
          let display_p3 = (flags & 8u) != 0u;
          let wrap = u32(max(i.params.w, 0.0) + 0.5);
          let lo = vec2<i32>(i.uv.xy);
          let hi = max(lo + vec2<i32>(i.uv.zw) - vec2<i32>(1), lo);
          var c = vec4<f32>(0.0);
          if (wrap <= 1u) {
            let uv_pos = (screen - i.rect.xy) * i.uv.zw / i.rect.zw;
            if (nearest) {
              c = image_texel(clamp(lo + vec2<i32>(floor(uv_pos)), lo, hi), flags);
            } else {
              let local = uv_pos - vec2<f32>(0.5);
              let base = floor(local);
              let f = local - base;
              let t0 = clamp(lo + vec2<i32>(base), lo, hi);
              let t1 = clamp(lo + vec2<i32>(base) + vec2<i32>(1, 1), lo, hi);
              let a0 = image_texel(t0, flags);
              let a1 = image_texel(vec2<i32>(t1.x, t0.y), flags);
              let b0 = image_texel(vec2<i32>(t0.x, t1.y), flags);
              let b1 = image_texel(t1, flags);
              c = mix(mix(a0, a1, f.x), mix(b0, b1, f.x), f.y);
            }
          } else if (i.border.z > 0.0 && i.border.w > 0.0) {
            let dim = hi - lo + vec2<i32>(1);
            var uv_pos = (screen - i.border.xy) * i.uv.zw / i.border.zw;
            if (wrap == 2u) {
              uv_pos = clamp(uv_pos, vec2<f32>(-1.0), vec2<f32>(dim) + vec2<f32>(1.0));
            } else {
              let period = vec2<f32>(dim) * select(1.0, 2.0, wrap == 4u);
              if (abs(uv_pos.x) > 1048576.0) {
                uv_pos.x = uv_pos.x - period.x * floor(uv_pos.x / period.x);
              }
              if (abs(uv_pos.y) > 1048576.0) {
                uv_pos.y = uv_pos.y - period.y * floor(uv_pos.y / period.y);
              }
            }
            if (nearest) {
              let b = vec2<i32>(floor(uv_pos));
              let t = lo + vec2<i32>(wrap_texel(b.x, dim.x, wrap), wrap_texel(b.y, dim.y, wrap));
              c = image_texel(t, flags);
            } else {
              let local = uv_pos - vec2<f32>(0.5);
              let base = floor(local);
              let f = local - base;
              let b = vec2<i32>(base);
              let tx0 = lo.x + wrap_texel(b.x, dim.x, wrap);
              let ty0 = lo.y + wrap_texel(b.y, dim.y, wrap);
              let tx1 = lo.x + wrap_texel(b.x + 1, dim.x, wrap);
              let ty1 = lo.y + wrap_texel(b.y + 1, dim.y, wrap);
              let a0 = image_texel(vec2<i32>(tx0, ty0), flags);
              let a1 = image_texel(vec2<i32>(tx1, ty0), flags);
              let b0 = image_texel(vec2<i32>(tx0, ty1), flags);
              let b1 = image_texel(vec2<i32>(tx1, ty1), flags);
              c = mix(mix(a0, a1, f.x), mix(b0, b1, f.x), f.y);
            }
          }
          if (display_p3 && !tinted && g.flags.x <= 0.5) {
            c = vec4<f32>(p3_to_srgb_linear(c.rgb), c.a);
          }
          let cov = clamp(0.5 - d, 0.0, 1.0);
          col = select(c * (i.fill.a * cov), i.fill * (c.a * cov), tinted);
        }
      } else if (kind > 4.5 && kind < 5.5) {
        col = i.fill * segment(screen, i.radii.xy, i.radii.zw, i.params.x, i.params.z > 0.5);
      } else if (kind > 5.5 && kind < 6.5) {
        col = i.fill
          * triangle(screen, i.radii.xy, i.radii.zw, i.uv.xy, i.uv.zw, u32(i.params.x + 0.5));
      } else if (kind > 2.5) {
        if (kind < 3.5) {
          let spread = i.params.x;
          let ih = max(half - vec2<f32>(spread), vec2<f32>(0.0));
          let q = screen - center - i.uv.xy;
          var lit = 0.0;
          if (ih.x <= 0.0 || ih.y <= 0.0) {
            lit = 0.0;
          } else if (i.params.z < 0.3) {
            let ir = sign(i.radii) * max(abs(i.radii) - vec4<f32>(spread), vec4<f32>(0.0));
            lit = box_cov(q, ih, ir);
          } else {
            let max_r = vec4<f32>(min(ih.x, ih.y));
            let ir = max(min(abs(i.radii) - vec4<f32>(spread), max_r), vec4<f32>(0.0));
            lit = shadow(q, ih, i.params.z, ir);
          }
          col = i.fill * box_cov(screen - center, half, i.radii) * (1.0 - clamp(lit, 0.0, 1.0));
        } else {
          let d = sd_rounded(screen - center, half, i.radii);
          let t = clamp((screen.y - i.rect.y) / max(i.rect.w, 1.0), 0.0, 1.0);
          let soft = max(i.params.z, 0.5);
          let bw = i.params.x;
          if (bw > 0.0) {
            let edge_col = mix(i.border, i.uv, t);
            var inner_cov = 0.0;
            if (bw < min(half.x, half.y)) {
              inner_cov = clamp(0.5 - (d + bw) / (soft * 2.0), 0.0, 1.0);
            }
            col = border_over(i.fill, edge_col, d, inner_cov, soft, i.params.w);
          } else {
            col = mix(i.fill, i.uv, t) * clamp(0.5 - d / (soft * 2.0), 0.0, 1.0);
          }
        }
      } else {
        let rotated = i.params.x != 0.0;
        var cov = 0.0;
      if i.uv.z > 0.0 || rotated {
          let p = select(screen, i.p, rotated);
          if (all(p >= i.rect.xy) && all(p < i.rect.xy + i.rect.zw)) {
            let span = select(i.rect.zw, i.uv.zw, i.uv.z > 0.0);
            let lo = vec2<i32>(floor(i.uv.xy));
            let hi = max(vec2<i32>(ceil(i.uv.xy + span)) - vec2<i32>(1), lo);
            let local = (p - i.rect.xy) * span / i.rect.zw - vec2<f32>(0.5);
            let base = floor(local);
            let f = local - base;
            let t0 = clamp(vec2<i32>(i.uv.xy + base), lo, hi);
            let t1 = clamp(vec2<i32>(i.uv.xy + base) + vec2<i32>(1, 1), lo, hi);
            let c00 = textureLoad(atlas, t0, 0).r;
            let c10 = textureLoad(atlas, vec2<i32>(t1.x, t0.y), 0).r;
            let c01 = textureLoad(atlas, vec2<i32>(t0.x, t1.y), 0).r;
            let c11 = textureLoad(atlas, t1, 0).r;
            cov = mix(mix(c00, c10, f.x), mix(c01, c11, f.x), f.y);
          }
        } else {
          let texel = vec2<i32>(i.uv.xy + floor(screen - i.rect.xy));
          cov = textureLoad(atlas, texel, 0).r;
        }
        if (i.params.w < 0.0) {
          col = vec4<f32>(round(cov * 255.0) / 255.0);
        } else if (cov > 0.0) {
          let c_gamma = select(pow(clamp(cov, 0.0, 1.0), i.params.w), cov, i.params.w == 1.0);
          col = i.fill * c_gamma;
        }
      }
      let source = col * clip_alpha_stops(screen, i.clip, i.fade, g.flags.zw);
      let flat_fill = kind == 0.0 && i.params.x == 0.0 && i.fill.a > 0.0 && i.fill.a < 1.0;
      let gray_mask = kind == 2.0 && i.radii.w == 0.0 && i.radii.x == 0.0 && i.params.x == 0.0
        && i.uv.z == 0.0 && i.params.w >= 0.0;
      if (g.flags.y > 0.5 && projection.z == 0.0 && (flat_fill || gray_mask)) {
        return round(clamp(source, vec4<f32>(0.0), vec4<f32>(1.0)) * 255.0) / 255.0;
      }
      return source;
    }
    """#
}
