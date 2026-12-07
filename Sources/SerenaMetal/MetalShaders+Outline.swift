extension MetalShaders {
  /// Windfoil banded monotone quadratic outline coverage evaluator and RGB LCD subpixel mask,
  /// bit-exact with `ShadersWGSL+Outline.swift` and `SerenaRef.WindfoilOutlineStore`.
  static let outlineMSL = #"""
    constant float OUTLINE_HINT_REACH = 1.5f;

    inline uint4 outline_texel(texture2d<uint> outline_tex, uint idx) {
      return safe_read_u(outline_tex, int2(int(idx & 1023u), int(idx >> 10u)));
    }

    inline float2 outline_move(uint code) {
      return float2(float(code & 3u) - 1.0f, float((code >> 2u) & 3u));
    }

    inline float outline_hint(float y, float4 a, float4 b, float4 c) {
      if (y < a.y) { return y; }
      if (y <= a.z) { return (y - a.y) * c.x + a.y; }
      if (y <= b.x) { return (y - a.z) * c.y + a.w; }
      if (y <= b.z) { return y + (b.y - b.x); }
      return (y - b.z) * c.z + b.w;
    }

    inline float outline_inside(
      float2 a2,
      float2 a1,
      float x0,
      float ta,
      float tb,
      float hx
    ) {
      if (tb <= ta) { return 0.0f; }
      float tm = 0.5f * (ta + tb);
      float d = 0.5f * (tb - ta);
      float x_mid = (a2.x * tm + a1.x) * tm + x0 + hx;
      float2 dmid = 2.0f * a2 * tm + a1;
      float cubic = (2.0f * d * d * d / 3.0f) * (a2.x * dmid.y + 2.0f * a2.y * dmid.x);
      return 2.0f * d * x_mid * dmid.y + cubic;
    }

    inline float outline_integrate(
      float2 q1,
      float2 q2,
      float2 q3,
      float lo,
      float hi,
      float hx
    ) {
      float2 a2 = q1 - 2.0f * q2 + q3;
      float2 a1 = 2.0f * (q2 - q1);
      bool y_rising = q3.y >= q1.y;
      bool x_rising = q3.x >= q1.x;
      float4 A2 = a2.yyxx;
      float4 A1 = a1.yyxx;
      float2 y_bounds = y_rising ? float2(lo, hi) : float2(hi, lo);
      float4 V = float4(y_bounds, -hx, hx);
      bool4 R = bool4(y_rising, y_rising, x_rising, x_rising);
      float4 SG = select(float4(-1.0f), float4(1.0f), R);
      float4 C = q1.yyxx - V;
      bool4 sat0 = (C * SG) >= float4(0.0f);
      bool4 sat1 = ((q3.yyxx - V) * SG) <= float4(0.0f);
      float4 sq = sqrt(max(A1 * A1 - 4.0f * A2 * C, float4(0.0f)));
      float4 qq = -0.5f * (A1 + select(-sq, sq, A1 >= float4(0.0f)));
      bool4 use_r1 = (A1 < float4(0.0f)) == R;
      float4 num = select(C, qq, use_r1);
      float4 den = select(qq, A2, use_r1);
      bool4 valid = den != float4(0.0f);
      float4 safe_den = select(float4(1.0f), den, valid);
      float4 t_raw = clamp(
        select(float4(0.0f), num / safe_den, valid),
        float4(0.0f),
        float4(1.0f)
      );
      float4 T = select(select(t_raw, float4(1.0f), sat1), float4(0.0f), sat0);
      if (T.y <= T.x) { return 0.0f; }
      float2 tc = clamp(T.zw, T.xx, T.yy);
      float t1 = x_rising ? tc.x : tc.y;
      float t2 = max(x_rising ? tc.y : tc.x, t1);
      float acc = outline_inside(a2, a1, q1.x, t1, t2, hx);
      float2 rab = x_rising ? float2(t2, T.y) : float2(T.x, t1);
      float d = max(rab.y - rab.x, 0.0f);
      float tm = 0.5f * (rab.x + rab.y);
      acc = acc + d * (2.0f * a2.y * tm + a1.y) * (2.0f * hx);
      return acc;
    }

    inline float outline_coverage(
      texture2d<uint> outline_tex,
      uint rec,
      uint hint,
      float2 local,
      float scale,
      float r,
      float hw,
      float hx
    ) {
      uint4 head = outline_texel(outline_tex, rec);
      uint count = head.y;
      float y0 = as_type<float>(head.z);
      float inv_h = as_type<float>(head.w);
      bool hinted = hint != 0u;
      float4 ha = float4(0.0f);
      float4 hb = float4(0.0f);
      float4 hc = float4(0.0f);
      if (hinted) {
        ha = as_type<float4>(outline_texel(outline_tex, hint));
        hb = as_type<float4>(outline_texel(outline_tex, hint + 1u));
        hc = as_type<float4>(outline_texel(outline_tex, hint + 2u));
      }
      float reach = hinted ? OUTLINE_HINT_REACH : 0.0f;
      uint b0 = 0u;
      uint b1 = 0u;
      if (count > 1u) {
        float last = float(count - 1u);
        float lo_b = floor(((local.y - hw - 2.0f * r - reach) / scale - y0) * inv_h);
        float hi_b = floor(((local.y + hw + reach) / scale - y0) * inv_h);
        b0 = uint(clamp(lo_b, 0.0f, last));
        b1 = uint(clamp(hi_b, 0.0f, last));
      }
      float acc = 0.0f;
      for (uint band = b0; band <= b1; band = band + 1u) {
        float e0 = -3.0e38f;
        float e1 = 3.0e38f;
        if (count > 1u) {
          e0 = (y0 + float(band) / inv_h) * scale;
          e1 = (y0 + float(band + 1u) / inv_h) * scale;
        }
        uint4 entry = outline_texel(outline_tex, head.x + band);
        bool sorted = entry.y > 4u;
        for (uint k = 0u; k < entry.y; k = k + 1u) {
          uint4 t0 = outline_texel(outline_tex, entry.x + 2u * k);
          uint4 t1 = outline_texel(outline_tex, entry.x + 2u * k + 1u);
          if (as_type<float>(t1.w) * scale + r - local.x <= -hx) {
            if (sorted) { break; }
            continue;
          }
          uint code = t1.z;
          float2 oa = outline_move(code & 15u) * r;
          float2 ob = outline_move((code >> 4u) & 15u) * r;
          float2 p0 = as_type<float2>(t0.xy) * scale + oa;
          float2 p1 = as_type<float2>(t0.zw) * scale + oa;
          float2 p2 = as_type<float2>(t1.xy) * scale + ob;
          float wlo = -hw;
          float whi = hw;
          float be0 = e0 + oa.y;
          float be1 = e1 + oa.y;
          if (hinted) {
            p0.y = outline_hint(p0.y, ha, hb, hc);
            p1.y = outline_hint(p1.y, ha, hb, hc);
            p2.y = outline_hint(p2.y, ha, hb, hc);
            be0 = outline_hint(be0, ha, hb, hc);
            be1 = outline_hint(be1, ha, hb, hc);
          }
          if ((code & 256u) != 0u) {
            p1 = (p0 + p2) * 0.5f;
          } else {
            wlo = max(wlo, be0 - local.y);
            whi = min(whi, be1 - local.y);
          }
          float2 q1 = p0 - local;
          float2 q3 = p2 - local;
          float lo = max(wlo, min(q1.y, q3.y));
          float hi = min(whi, max(q1.y, q3.y));
          if (hi <= lo || max(q1.x, q3.x) <= -hx) { continue; }
          if (min(q1.x, q3.x) >= hx) {
            acc = acc + 2.0f * hx * (clamp(q3.y, wlo, whi) - clamp(q1.y, wlo, whi));
            continue;
          }
          acc = acc + outline_integrate(q1, p1 - local, q3, lo, hi, hx);
        }
      }
      return min(abs(acc) / max(4.0f * hx * hw, 1e-6f), 1.0f);
    }

    inline float outline_rgb(
      texture2d<uint> outline_tex,
      uint rec,
      uint hint,
      float2 local,
      float scale,
      float r,
      float hw,
      thread float4 &lcd_cov
    ) {
      float2 third = float2(2.0f * hw / 3.0f, 0.0f);
      float3 c = float3(
        outline_coverage(outline_tex, rec, hint, local - third, scale, r, hw, hw),
        outline_coverage(outline_tex, rec, hint, local, scale, r, hw, hw),
        outline_coverage(outline_tex, rec, hint, local + third, scale, r, hw, hw)
      );
      lcd_cov = float4(c, 1.0f);
      return (c.x + c.y + c.z) / 3.0f;
    }

    inline float outline_glyph(
      UberOut i,
      float2 screen,
      texture2d<uint> outline_tex,
      thread float4 &lcd_cov
    ) {
      float z = i.radii.w;
      uint rec = uint(max(i.border.x, 0.0f) + 0.5f);
      uint hint = uint(max(i.border.y, 0.0f) + 0.5f);
      float hw = 0.5f / z;
      uint mode = uint(i.border.w + 0.5f);
      float across = (mode == 3u) ? 3.0f : 1.0f;
      float2 local = float2((screen.x - i.radii.x) / across, i.radii.y - screen.y) / z;
      if (mode == 2u && OUTLINE_SUBPIXEL) {
        return outline_rgb(outline_tex, rec, hint, local, i.radii.z, i.border.z, hw, lcd_cov);
      }
      return outline_coverage(outline_tex, rec, hint, local, i.radii.z, i.border.z, hw, hw);
    }

    inline float lcd_mask(
      UberOut i,
      float2 screen,
      texture2d<float> glyph_tex,
      thread float4 &lcd_cov
    ) {
      float2 p = floor(screen - i.rect.xy);
      int2 t = int2(i.uv.xy) + int2(int(p.x) * 3, int(p.y));
      float cr = safe_read_f(glyph_tex, t).r;
      float cg = safe_read_f(glyph_tex, t + int2(1, 0)).r;
      float cb = safe_read_f(glyph_tex, t + int2(2, 0)).r;
      lcd_cov = float4(cr, cg, cb, 1.0f);
      return (cr + cg + cb) / 3.0f;
    }
    """#
}
