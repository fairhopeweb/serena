extension MetalShaders {
  /// Instanced uber-quad vertex shader and SDF/shadow/gradient/image/layer math helpers.
  static let uberVertexAndMathMSL = #"""
    vertex UberOut uber_vs(
      uint vi [[vertex_id]],
      uint iid [[instance_id]],
      constant GlobalsUniform &g [[buffer(0)]],
      const device GPUInstance *instances [[buffer(1)]],
      constant float4 &projection [[buffer(2)]]
    ) {
      GPUInstance i = instances[iid];
      float2 corner = float2(float(vi & 1u), float(vi >> 1u));
      float kind = i.params.y;
      bool is_sentinel = kind == KIND_LAYER_END || kind > 11.5f;
      float grow = 1.0f + max(0.0f, i.params.z) * 2.0f;
      if (is_sentinel) {
        grow = 0.0f;
      } else if (kind > 0.5f && kind < 1.5f) {
        grow = i.params.z * 3.0f + 1.0f;
      } else if (kind > 1.5f && kind < 2.5f) {
        grow = (i.radii.w > 0.0f || i.params.x != 0.0f) ? 1.0f : 0.0f;
      } else if (kind > 2.5f && kind < 3.5f) {
        grow = 1.0f;
      } else if (kind > 4.5f && kind < 8.5f) {
        grow = 1.0f;
      }
      float2 lo = i.rect.xy - float2(grow);
      float2 size = is_sentinel ? float2(0.0f) : (i.rect.zw + float2(2.0f * grow));
      float2 hi = lo + size;
      if (kind > 4.5f && kind < 5.5f) {
        float seg_pad = max(i.params.x, 0.5f) + 1.5f;
        lo = min(i.radii.xy, i.radii.zw) - float2(seg_pad);
        hi = max(i.radii.xy, i.radii.zw) + float2(seg_pad);
      } else if (kind > 5.5f && kind < 6.5f) {
        lo = min(min(i.radii.xy, i.radii.zw), i.uv.xy) - float2(1.5f);
        hi = max(max(i.radii.xy, i.radii.zw), i.uv.xy) + float2(1.5f);
      }
      if (kind < 1.5f && i.uv.z < 0.0f) {
        lo = max(lo, i.rect.xy + i.uv.xy);
        hi = max(min(hi, i.rect.xy + float2(-i.uv.z, i.uv.w)), lo);
      }
      bool is_dst_in_layer = kind > 7.5f && kind < 8.5f && i.params.x == 2.0f;
      if (is_dst_in_layer) {
        float2 target_size = (projection.z > 0.0f) ? projection.zw : g.viewport;
        lo = projection.xy;
        hi = projection.xy + target_size;
      }
      float2 p = select(lo, hi, corner > float2(0.5f));
      float2 screen = p;
      if (kind > 1.5f && kind < 2.5f && i.params.x != 0.0f) {
        float2 center = i.rect.xy + i.rect.zw * 0.5f;
        float2 q = p - center;
        float c = cos(i.params.x);
        float s = sin(i.params.x);
        screen = center + float2(c * q.x - s * q.y, s * q.x + c * q.y);
      }
      if (kind > 7.5f && kind < 8.5f && !is_dst_in_layer && i.border.y != 0.0f) {
        float2 q = p - i.border.zw;
        float c = cos(i.border.y);
        float s = sin(i.border.y);
        screen = i.border.zw + float2(c * q.x - s * q.y, s * q.x + c * q.y);
      }
      UberOut o;
      float2 size_px = (projection.z > 0.0f) ? projection.zw : g.viewport;
      float2 local = screen - projection.xy;
      float ndc_x = local.x / size_px.x * 2.0f - 1.0f;
      float ndc_y = 1.0f - local.y / size_px.y * 2.0f;
      o.pos = float4(ndc_x, ndc_y, 0.0f, 1.0f);
      o.p = p;
      o.rect = i.rect;
      o.radii = i.radii;
      o.fill = i.fill;
      o.border = i.border;
      o.params = i.params;
      o.uv = i.uv;
      o.clip = i.clip;
      o.fade = i.fade;
      return o;
    }

    inline float gaussian(float x, float sigma) {
      return exp(-(x * x) / (2.0f * sigma * sigma)) / (sqrt(2.0f * 3.14159265f) * sigma);
    }

    inline float2 erf2(float2 x) {
      float2 s = sign(x);
      float2 a = abs(x);
      float2 r = 1.0f + (0.278393f + (0.230389f + 0.078108f * (a * a)) * a) * a;
      r = r * r;
      return select(s - s / (r * r), s, a >= float2(5.5f));
    }

    inline float shadow_x(float x, float y, float sigma, float4 radii, float2 half_ext) {
      float2 corner = (y > 0.0f) ? radii.wz : radii.xy;
      float2 delta = min(float2(half_ext.y) - corner - float2(abs(y)), float2(0.0f));
      float2 span = sqrt(max(float2(0.0f), corner * corner - delta * delta));
      float2 curved = float2(half_ext.x) - corner + span;
      float k = sqrt(0.5f) / sigma;
      float2 integral = 0.5f + 0.5f * erf2((x + float2(-curved.y, curved.x)) * k);
      return integral.y - integral.x;
    }

    constant float SHADOW_INSIDE = 0.99863125f;

    inline float shadow(float2 p, float2 half_ext, float sigma, float4 radii) {
      float corner = max(max(radii.x, radii.y), max(radii.z, radii.w));
      if (abs(p.x) <= half_ext.x - 6.0f * sigma
        && abs(p.y) <= half_ext.y - corner - 6.0f * sigma) {
        return SHADOW_INSIDE;
      }
      float lo = p.y - half_ext.y;
      float hi = p.y + half_ext.y;
      float start = clamp(-3.0f * sigma, lo, hi);
      float end = clamp(3.0f * sigma, lo, hi);
      float y_step = (end - start) / 4.0f;
      float y = start + y_step * 0.5f;
      float v = 0.0f;
      for (int idx = 0; idx < 4; idx = idx + 1) {
        v = v + shadow_x(p.x, p.y - y, sigma, radii, half_ext) * gaussian(y, sigma) * y_step;
        y = y + y_step;
      }
      return v;
    }

    inline float segment(float2 p, float2 a, float2 b, float hw, bool round_cap) {
      if (hw <= 0.0f) { return 0.0f; }
      float w = max(hw, 0.5f);
      float weight = min(hw * 2.0f, 1.0f);
      float2 ab = b - a;
      float len = length(ab);
      float2 ap = p - a;
      float d;
      if (len < 1e-4f) {
        if (!round_cap) { return 0.0f; }
        d = length(ap) - w;
      } else {
        float2 dir = ab / len;
        float along = dot(ap, dir);
        if (round_cap) {
          d = length(ap - dir * clamp(along, 0.0f, len)) - w;
        } else {
          float across = abs(dir.x * ap.y - dir.y * ap.x);
          float2 q = float2(abs(along - len * 0.5f) - len * 0.5f, across - w);
          d = min(max(q.x, q.y), 0.0f) + length(max(q, float2(0.0f)));
        }
      }
      return clamp(0.5f - d, 0.0f, 1.0f) * weight;
    }

    inline float edge(float2 p, float2 a, float2 b, bool positive) {
      float2 e = b - a;
      float l = max(length(e), 1e-6f);
      float2 n = float2(-e.y, e.x) / l;
      float s = positive ? 1.0f : -1.0f;
      return dot(p - a, n) * s;
    }

    inline bool owns(float2 p, float2 a, float2 b, bool positive) {
      bool swap_ab = a.x > b.x || (a.x == b.x && a.y > b.y);
      float2 lo = swap_ab ? b : a;
      float2 hi = swap_ab ? a : b;
      float2 e = hi - lo;
      float v = e.x * (p.y - lo.y) - e.y * (p.x - lo.x);
      if (positive != swap_ab) { return v >= 0.0f; }
      return v < 0.0f;
    }

    inline float soft(float2 p, float2 a, float2 b, bool positive) {
      float d = edge(p, a, b, positive);
      float2 e = b - a;
      float t = dot(p - a, e) / max(dot(e, e), 1e-6f);
      if (t < 0.0f || t > 1.0f) {
        return (d >= 0.0f) ? 1.0f : 0.0f;
      }
      return clamp(d + 0.5f, 0.0f, 1.0f);
    }

    inline float triangle_edge(float2 p, float2 a, float2 b, bool pos, uint aa) {
      if (aa != 0u) { return soft(p, a, b, pos); }
      return owns(p, a, b, pos) ? 1.0f : 0.0f;
    }

    inline float triangle_cov(
      float2 p, float2 a, float2 b, float2 c, float2 d, uint aa
    ) {
      float area2 = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
      if (abs(area2) <= 1e-6f) { return 0.0f; }
      bool pos = area2 > 0.0f;
      float ab = triangle_edge(p, a, b, pos, aa & 1u);
      float bc = triangle_edge(p, b, c, pos, aa & 2u);
      if ((aa & 16u) == 0u) { return ab * bc * triangle_edge(p, c, a, pos, aa & 4u); }
      float cd = 1.0f;
      if (d.x != c.x || d.y != c.y) {
        if (!owns(p, c, a, pos)) { return 0.0f; }
        cd = triangle_edge(p, c, d, pos, aa & 4u);
      }
      float da = triangle_edge(p, d, a, pos, aa & 8u);
      return max(0.0f, ab + cd - 1.0f) * max(0.0f, bc + da - 1.0f);
    }

    inline float3 srgb_encode(float3 x) {
      float3 v = clamp(x, float3(0.0f), float3(1.0f));
      float3 hi = 1.055f * safe_pow3(v, float3(1.0f / 2.4f)) - 0.055f;
      return select(hi, v * 12.92f, v <= float3(0.0031308f));
    }

    inline float3 p3_to_srgb_linear(float3 c) {
      return float3(
        1.2249402f * c.r - 0.22494018f * c.g,
        -0.042056955f * c.r + 1.042057f * c.g,
        -0.019637555f * c.r - 0.07863605f * c.g + 1.0982736f * c.b
      );
    }

    \#(imageTexelMSL)

    inline int wrap_texel(int k, int n, uint mode) {
      if (n <= 0) { return 0; }
      if (mode == 3u) {
        int m = k % n;
        if (m < 0) { m = m + n; }
        return m;
      }
      if (mode == 4u) {
        int p = 2 * n;
        int m = k % p;
        if (m < 0) { m = m + p; }
        if (m >= n) { return p - 1 - m; }
        return m;
      }
      return clamp(k, 0, n - 1);
    }

    inline float2 ring_arc(float2 p, float2 size, float4 radii, float bw) {
      float h = bw * 0.5f;
      float2 half_ext = size * 0.5f;
      float m = min(half_ext.x, half_ext.y);
      float4 rc = max(min(abs(radii), float4(m)) - float4(h), float4(0.0f));
      float4 e = rc + float4(h);
      float4 arc = rc * 1.5707964f;
      float s_tr = max(size.x - bw - rc.x - rc.y, 0.0f);
      float s_right = s_tr + arc.y;
      float s_br = s_right + max(size.y - bw - rc.y - rc.z, 0.0f);
      float s_bottom = s_br + arc.z;
      float s_bl = s_bottom + max(size.x - bw - rc.z - rc.w, 0.0f);
      float s_left = s_bl + arc.w;
      float s_tl = s_left + max(size.y - bw - rc.w - rc.x, 0.0f);
      float top = p.x - e.x;
      float right = s_right + p.y - e.y;
      float bottom = s_bottom + size.x - e.z - p.x;
      float left = s_left + size.y - e.w - p.y;
      float s;
      if (p.x > half_ext.x) {
        if (p.y > half_ext.y) {
          float2 v = p - (size - float2(e.z));
          if (v.x > 0.0f && v.y > 0.0f) { s = s_br + atan2(v.y, v.x) * rc.z; }
          else { s = (size.x - p.x < size.y - p.y) ? right : bottom; }
        } else {
          float2 v = p - float2(size.x - e.y, e.y);
          if (v.x > 0.0f && v.y < 0.0f) { s = s_tr + atan2(v.x, -v.y) * rc.y; }
          else { s = (size.x - p.x < p.y) ? right : top; }
        }
      } else if (p.y > half_ext.y) {
        float2 v = p - float2(e.w, size.y - e.w);
        if (v.x < 0.0f && v.y > 0.0f) { s = s_bl + atan2(-v.x, v.y) * rc.w; }
        else { s = (p.x < size.y - p.y) ? left : bottom; }
      } else {
        float2 v = p - float2(e.x);
        if (v.x < 0.0f && v.y < 0.0f) { s = s_tl + atan2(-v.y, -v.x) * rc.x; }
        else { s = (p.x < p.y) ? left : top; }
      }
      return float2(s, s_tl + arc.x);
    }

    inline float dash_cov(float s, float total, float3 d) {
      float nominal = max(d.x + d.y, 1e-4f);
      float k = max(total, 0.001f) / (max(floor(total / nominal + 0.5f), 1.0f) * nominal);
      float period = nominal * k;
      float dash = d.x * k;
      float a = s + d.z * k - dash * 0.5f;
      float m = a - period * floor(a / period + 0.5f);
      return clamp(dash * 0.5f - abs(m) + 0.5f, 0.0f, 1.0f);
    }

    inline float4 border_over(
      float4 fill,
      float4 edge_col,
      float d,
      float inner_cov,
      float soft_px,
      float opacity
    ) {
      float cov = clamp(0.5f - d / (soft_px * 2.0f), 0.0f, 1.0f);
      float ring = max(cov - inner_cov, 0.0f);
      float hide = clamp(edge_col.a / clamp(opacity, 1e-6f, 1.0f), 0.0f, 1.0f);
      return edge_col * ring + fill * max(cov - hide * ring, 0.0f);
    }

    inline float box_cov(float2 p, float2 half_ext, float4 radii) {
      float r = radii.x;
      if (p.x > 0.0f) { r = (p.y > 0.0f) ? radii.z : radii.y; }
      else { r = (p.y > 0.0f) ? radii.w : radii.x; }
      if (r == 0.0f) {
        float2 lo = max(-half_ext, p - float2(0.5f));
        float2 hi = min(half_ext, p + float2(0.5f));
        float2 e = clamp(hi - lo, float2(0.0f), float2(1.0f));
        return e.x * e.y;
      }
      return clamp(0.5f - sd_rounded(p, half_ext, radii), 0.0f, 1.0f);
    }

    inline float hole_alpha(float2 p, float4 h) {
      if (h.w <= 0.0f) { return 1.0f; }
      return clamp(
        (length(p - h.xy) - (h.z + h.w) * 0.5f) / max(h.w - h.z, 1.0f) + 0.5f,
        0.0f,
        1.0f
      );
    }

    inline float4 layer_load(texture2d<float> image_tex, int2 t, bool clamp_unit) {
      float4 c = safe_read_f(image_tex, t);
      return clamp_unit ? clamp(c, float4(0.0f), float4(1.0f)) : c;
    }

    inline float4 layer_texel(texture2d<float> image_tex, int2 t, float2 size, bool clamp_unit) {
      if (any(t < int2(0)) || any(t >= int2(size))) { return float4(0.0f); }
      return layer_load(image_tex, t, clamp_unit);
    }
    """#
}

extension MetalShaders {
  private static let imageTexelMSL = #"""
    inline float4 image_texel(
      texture2d<float> image_tex,
      constant GlobalsUniform &g,
      int2 t,
      uint flags
    ) {
      bool premultiplied = (flags & 1u) != 0u;
      bool display_p3 = (flags & 8u) != 0u;
      float4 c = safe_read_f(image_tex, t);
      // Convert each tap before interpolation to avoid transparent color fringes.
      if ((flags & 64u) != 0u) {
        if (c.a <= 0.0f) { return float4(0.0f); }
        bool encoded = (flags & 16u) != 0u;
        float3 v = (flags & 32u) != 0u ? srgb_encode(c.rgb) : c.rgb;
        if (premultiplied) { v /= c.a; }
        if (encoded && g.flags.x <= 0.5f) {
          v = clamp(v, float3(0.0f), float3(1.0f));
          float3 hi = safe_pow3((v + 0.055f) / 1.055f, float3(2.4f));
          v = select(hi, v / 12.92f, v <= float3(0.04045f));
        } else if (!encoded && g.flags.x > 0.5f) {
          v = srgb_encode(v);
        }
        return float4(v * c.a, c.a);
      }
      if (g.flags.x > 0.5f) {
        if (c.a <= 0.0f) { return float4(0.0f); }
        float3 lin = premultiplied ? (c.rgb / c.a) : c.rgb;
        float3 srgb_lin = display_p3 ? p3_to_srgb_linear(lin) : lin;
        return float4(srgb_encode(srgb_lin) * c.a, c.a);
      }
      if (premultiplied) { return c; }
      return float4(c.rgb * c.a, c.a);
    }
    """#
}
