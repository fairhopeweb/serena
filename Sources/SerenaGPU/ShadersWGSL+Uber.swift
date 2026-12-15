extension ShadersWGSL {
  /// Core instanced uber-quad WGSL shader implementing all renderable `PrimitiveKind` shapes:
  /// rect (0), shadow (1), glyph (2), insetShadow (3), verticalGradient (4), segment (5),
  /// triangle (6), image (7), layer (8), dashedBorder (10), and radialGradient (11).
  package static let uberBaseWGSL = "\(uberVertexWGSL)\n\(uberMathWGSL)\n\(uberFragmentWGSL)"

  static let uberVertexWGSL = #"""
    const KIND_RECT: f32 = 0.0;
    const KIND_SHADOW: f32 = 1.0;
    const KIND_GLYPH: f32 = 2.0;
    const KIND_INSET_SHADOW: f32 = 3.0;
    const KIND_VERTICAL_GRADIENT: f32 = 4.0;
    const KIND_SEGMENT: f32 = 5.0;
    const KIND_TRIANGLE: f32 = 6.0;
    const KIND_IMAGE: f32 = 7.0;
    const KIND_LAYER: f32 = 8.0;
    const KIND_LAYER_END: f32 = 9.0;
    const KIND_DASHED_BORDER: f32 = 10.0;
    const KIND_RADIAL_GRADIENT: f32 = 11.0;
    const KIND_EFFECT: f32 = 12.0;
    const KIND_BACKDROP_BLUR: f32 = 13.0;

    struct Globals {
      viewport: vec2<f32>,
      split_time: vec2<f32>,
      flags: vec4<f32>,
    };

    @group(0) @binding(0) var<uniform> g: Globals;
    @group(0) @binding(1) var atlas: texture_2d<f32>;
    @group(0) @binding(2) var images: texture_2d<f32>;
    @group(0) @binding(3) var<uniform> projection: vec4<f32>;

    struct In {
      @builtin(vertex_index) vi: u32,
      @location(0) rect: vec4<f32>,
      @location(1) radii: vec4<f32>,
      @location(2) fill: vec4<f32>,
      @location(3) border: vec4<f32>,
      @location(4) params: vec4<f32>,
      @location(5) uv: vec4<f32>,
      @location(6) clip: vec4<f32>,
      @location(7) fade: vec4<u32>,
    };

    struct Out {
      @builtin(position) pos: vec4<f32>,
      @location(0) p: vec2<f32>,
      @location(1) @interpolate(flat) rect: vec4<f32>,
      @location(2) @interpolate(flat) radii: vec4<f32>,
      @location(3) @interpolate(flat) fill: vec4<f32>,
      @location(4) @interpolate(flat) border: vec4<f32>,
      @location(5) @interpolate(flat) params: vec4<f32>,
      @location(6) @interpolate(flat) uv: vec4<f32>,
      @location(7) @interpolate(flat) clip: vec4<f32>,
      @location(8) @interpolate(flat) fade: vec4<u32>,
    };

    @vertex
    fn vs(i: In) -> Out {
      return base_vs(i);
    }

    fn base_vs(i: In) -> Out {
      let corner = vec2<f32>(f32(i.vi & 1u), f32(i.vi >> 1u));
      let kind = i.params.y;
      let is_sentinel = kind == KIND_LAYER_END || kind > 11.5;
      var grow = 1.0 + max(0.0, i.params.z) * 2.0;
      if (is_sentinel) {
        grow = 0.0;
      } else if (kind > 0.5 && kind < 1.5) {
        grow = i.params.z * 3.0 + 1.0;
      } else if (kind > 1.5 && kind < 2.5) {
        grow = select(0.0, 1.0, i.radii.w > 0.0 || i.params.x != 0.0);
      } else if (kind > 2.5 && kind < 3.5) {
        grow = 1.0;
      } else if (kind > 4.5 && kind < 8.5) {
        grow = 1.0;
      }
      var lo = i.rect.xy - vec2<f32>(grow);
      let size = select(i.rect.zw + vec2<f32>(2.0 * grow), vec2<f32>(0.0), is_sentinel);
      var hi = lo + size;
      if (kind > 4.5 && kind < 5.5) {
        let seg_pad = max(i.params.x, 0.5) + 1.5;
        lo = min(i.radii.xy, i.radii.zw) - vec2<f32>(seg_pad);
        hi = max(i.radii.xy, i.radii.zw) + vec2<f32>(seg_pad);
      } else if (kind > 5.5 && kind < 6.5) {
        lo = min(min(i.radii.xy, i.radii.zw), i.uv.xy) - vec2<f32>(1.5);
        hi = max(max(i.radii.xy, i.radii.zw), i.uv.xy) + vec2<f32>(1.5);
      }
      if (kind < 1.5 && i.uv.z < 0.0) {
        lo = max(lo, i.rect.xy + i.uv.xy);
        hi = max(min(hi, i.rect.xy + vec2<f32>(-i.uv.z, i.uv.w)), lo);
      }
      let is_dst_in_layer = kind > 7.5 && kind < 8.5 && i.params.x == 2.0;
      if (is_dst_in_layer) {
        let target_size = select(g.viewport, projection.zw, projection.z > 0.0);
        lo = projection.xy;
        hi = projection.xy + target_size;
      }
      let p = select(lo, hi, corner > vec2<f32>(0.5));
      var screen = p;
      if (kind > 1.5 && kind < 2.5 && i.params.x != 0.0) {
        let center = i.rect.xy + i.rect.zw * 0.5;
        let q = p - center;
        let c = cos(i.params.x);
        let s = sin(i.params.x);
        screen = center + vec2<f32>(c * q.x - s * q.y, s * q.x + c * q.y);
      }
      if (kind > 7.5 && kind < 8.5 && !is_dst_in_layer && i.border.y != 0.0) {
        let q = p - i.border.zw;
        let c = cos(i.border.y);
        let s = sin(i.border.y);
        screen = i.border.zw + vec2<f32>(c * q.x - s * q.y, s * q.x + c * q.y);
      }
      var o: Out;
      let size_px = select(g.viewport, projection.zw, projection.z > 0.0);
      let local = screen - projection.xy;
      let ndc_x = local.x / size_px.x * 2.0 - 1.0;
      let ndc_y = 1.0 - local.y / size_px.y * 2.0;
      o.pos = vec4<f32>(ndc_x, ndc_y, 0.0, 1.0);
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
    """#
}

extension ShadersWGSL {
  static let uberMathWGSL = #"""
    fn gaussian(x: f32, sigma: f32) -> f32 {
      return exp(-(x * x) / (2.0 * sigma * sigma)) / (sqrt(2.0 * 3.14159265) * sigma);
    }

    fn erf2(x: vec2<f32>) -> vec2<f32> {
      let s = sign(x);
      let a = abs(x);
      var r = 1.0 + (0.278393 + (0.230389 + 0.078108 * (a * a)) * a) * a;
      r = r * r;
      return select(s - s / (r * r), s, a >= vec2<f32>(5.5));
    }

    fn shadow_x(x: f32, y: f32, sigma: f32, radii: vec4<f32>, half: vec2<f32>) -> f32 {
      let corner = select(radii.xy, radii.wz, y > 0.0);
      let delta = min(vec2<f32>(half.y) - corner - vec2<f32>(abs(y)), vec2<f32>(0.0));
      let span = sqrt(max(vec2<f32>(0.0), corner * corner - delta * delta));
      let curved = vec2<f32>(half.x) - corner + span;
      let k = sqrt(0.5) / sigma;
      let integral = 0.5 + 0.5 * erf2((x + vec2<f32>(-curved.y, curved.x)) * k);
      return integral.y - integral.x;
    }

    const SHADOW_INSIDE: f32 = 0.99863125;

    fn shadow(p: vec2<f32>, half: vec2<f32>, sigma: f32, radii: vec4<f32>) -> f32 {
      let corner = max(max(radii.x, radii.y), max(radii.z, radii.w));
      if (abs(p.x) <= half.x - 6.0 * sigma && abs(p.y) <= half.y - corner - 6.0 * sigma) {
        return SHADOW_INSIDE;
      }
      let lo = p.y - half.y;
      let hi = p.y + half.y;
      let start = clamp(-3.0 * sigma, lo, hi);
      let end = clamp(3.0 * sigma, lo, hi);
      let step = (end - start) / 4.0;
      var y = start + step * 0.5;
      var v = 0.0;
      for (var idx = 0; idx < 4; idx = idx + 1) {
        v = v + shadow_x(p.x, p.y - y, sigma, radii, half) * gaussian(y, sigma) * step;
        y = y + step;
      }
      return v;
    }

    fn segment(p: vec2<f32>, a: vec2<f32>, b: vec2<f32>, hw: f32, round: bool) -> f32 {
      if (hw <= 0.0) { return 0.0; }
      let w = max(hw, 0.5);
      let weight = min(hw * 2.0, 1.0);
      let ab = b - a;
      let len = length(ab);
      let ap = p - a;
      var d: f32;
      if (len < 1e-4) {
        if (!round) { return 0.0; }
        d = length(ap) - w;
      } else {
        let dir = ab / len;
        let along = dot(ap, dir);
        if (round) {
          d = length(ap - dir * clamp(along, 0.0, len)) - w;
        } else {
          let across = abs(dir.x * ap.y - dir.y * ap.x);
          let q = vec2<f32>(abs(along - len * 0.5) - len * 0.5, across - w);
          d = min(max(q.x, q.y), 0.0) + length(max(q, vec2<f32>(0.0)));
        }
      }
      return clamp(0.5 - d, 0.0, 1.0) * weight;
    }

    fn edge(p: vec2<f32>, a: vec2<f32>, b: vec2<f32>, positive: bool) -> f32 {
      let e = b - a;
      let l = max(length(e), 1e-6);
      let n = vec2<f32>(-e.y, e.x) / l;
      let s = select(-1.0, 1.0, positive);
      return dot(p - a, n) * s;
    }

    fn owns(p: vec2<f32>, a: vec2<f32>, b: vec2<f32>, positive: bool) -> bool {
      let swap = a.x > b.x || (a.x == b.x && a.y > b.y);
      let lo = select(a, b, swap);
      let hi = select(b, a, swap);
      let e = hi - lo;
      let v = e.x * (p.y - lo.y) - e.y * (p.x - lo.x);
      if (positive != swap) { return v >= 0.0; }
      return v < 0.0;
    }

    fn soft(p: vec2<f32>, a: vec2<f32>, b: vec2<f32>, positive: bool) -> f32 {
      let d = edge(p, a, b, positive);
      let e = b - a;
      let t = dot(p - a, e) / max(dot(e, e), 1e-6);
      if (t < 0.0 || t > 1.0) {
        return select(0.0, 1.0, d >= 0.0);
      }
      return clamp(d + 0.5, 0.0, 1.0);
    }

    fn triangle_edge(p: vec2<f32>, a: vec2<f32>, b: vec2<f32>, pos: bool, aa: u32) -> f32 {
      if (aa != 0u) { return soft(p, a, b, pos); }
      return select(0.0, 1.0, owns(p, a, b, pos));
    }

    fn triangle(
      p: vec2<f32>, a: vec2<f32>, b: vec2<f32>, c: vec2<f32>, d: vec2<f32>, aa: u32
    ) -> f32 {
      let area2 = (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
      if (abs(area2) <= 1e-6) { return 0.0; }
      let pos = area2 > 0.0;
      let ab = triangle_edge(p, a, b, pos, aa & 1u);
      let bc = triangle_edge(p, b, c, pos, aa & 2u);
      if ((aa & 16u) == 0u) { return ab * bc * triangle_edge(p, c, a, pos, aa & 4u); }
      var cd = 1.0;
      if (d.x != c.x || d.y != c.y) {
        if (!owns(p, c, a, pos)) { return 0.0; }
        cd = triangle_edge(p, c, d, pos, aa & 4u);
      }
      let da = triangle_edge(p, d, a, pos, aa & 8u);
      return max(0.0, ab + cd - 1.0) * max(0.0, bc + da - 1.0);
    }

    fn srgb_encode(x: vec3<f32>) -> vec3<f32> {
      let v = clamp(x, vec3<f32>(0.0), vec3<f32>(1.0));
      let hi = 1.055 * pow(v, vec3<f32>(1.0 / 2.4)) - 0.055;
      return select(hi, v * 12.92, v <= vec3<f32>(0.0031308));
    }

    fn p3_to_srgb_linear(c: vec3<f32>) -> vec3<f32> {
      return vec3<f32>(
        1.2249402 * c.r - 0.22494018 * c.g,
        -0.042056955 * c.r + 1.042057 * c.g,
        -0.019637555 * c.r - 0.07863605 * c.g + 1.0982736 * c.b,
      );
    }

    fn image_texel(t: vec2<i32>, flags: u32) -> vec4<f32> {
      let premultiplied = (flags & 1u) != 0u;
      let display_p3 = (flags & 8u) != 0u;
      let c = textureLoad(images, t, 0);
      if ((flags & 64u) != 0u) {
        if (c.a <= 0.0) { return vec4<f32>(0.0); }
        let encoded = (flags & 16u) != 0u;
        var v = c.rgb;
        if ((flags & 32u) != 0u) { v = srgb_encode(v); }
        if (premultiplied) { v = v / c.a; }
        if (encoded && g.flags.x <= 0.5) {
          v = clamp(v, vec3<f32>(0.0), vec3<f32>(1.0));
          let hi = pow((v + vec3<f32>(0.055)) / 1.055, vec3<f32>(2.4));
          v = select(hi, v / 12.92, v <= vec3<f32>(0.04045));
        } else if (!encoded && g.flags.x > 0.5) {
          v = srgb_encode(v);
        }
        return vec4<f32>(v * c.a, c.a);
      }
      if (g.flags.x > 0.5) {
        if (c.a <= 0.0) { return vec4<f32>(0.0); }
        let lin = select(c.rgb, c.rgb / c.a, premultiplied);
        let srgb_lin = select(lin, p3_to_srgb_linear(lin), display_p3);
        return vec4<f32>(srgb_encode(srgb_lin) * c.a, c.a);
      }
      if (premultiplied) { return c; }
      return vec4<f32>(c.rgb * c.a, c.a);
    }

    fn wrap_texel(k: i32, n: i32, mode: u32) -> i32 {
      if (mode == 3u) {
        var m = k % n;
        if (m < 0) { m = m + n; }
        return m;
      }
      if (mode == 4u) {
        let p = 2 * n;
        var m = k % p;
        if (m < 0) { m = m + p; }
        if (m >= n) { return p - 1 - m; }
        return m;
      }
      return clamp(k, 0, n - 1);
    }

    fn ring_arc(p: vec2<f32>, size: vec2<f32>, radii: vec4<f32>, bw: f32) -> vec2<f32> {
      let h = bw * 0.5;
      let half = size * 0.5;
      let m = min(half.x, half.y);
      let rc = max(min(abs(radii), vec4<f32>(m)) - vec4<f32>(h), vec4<f32>(0.0));
      let e = rc + vec4<f32>(h);
      let arc = rc * 1.5707964;
      let s_tr = max(size.x - bw - rc.x - rc.y, 0.0);
      let s_right = s_tr + arc.y;
      let s_br = s_right + max(size.y - bw - rc.y - rc.z, 0.0);
      let s_bottom = s_br + arc.z;
      let s_bl = s_bottom + max(size.x - bw - rc.z - rc.w, 0.0);
      let s_left = s_bl + arc.w;
      let s_tl = s_left + max(size.y - bw - rc.w - rc.x, 0.0);
      let top = p.x - e.x;
      let right = s_right + p.y - e.y;
      let bottom = s_bottom + size.x - e.z - p.x;
      let left = s_left + size.y - e.w - p.y;
      var s: f32;
      if (p.x > half.x) {
        if (p.y > half.y) {
          let v = p - (size - vec2<f32>(e.z));
          if (v.x > 0.0 && v.y > 0.0) { s = s_br + atan2(v.y, v.x) * rc.z; }
          else { s = select(bottom, right, size.x - p.x < size.y - p.y); }
        } else {
          let v = p - vec2<f32>(size.x - e.y, e.y);
          if (v.x > 0.0 && v.y < 0.0) { s = s_tr + atan2(v.x, -v.y) * rc.y; }
          else { s = select(top, right, size.x - p.x < p.y); }
        }
      } else if (p.y > half.y) {
        let v = p - vec2<f32>(e.w, size.y - e.w);
        if (v.x < 0.0 && v.y > 0.0) { s = s_bl + atan2(-v.x, v.y) * rc.w; }
        else { s = select(bottom, left, p.x < size.y - p.y); }
      } else {
        let v = p - vec2<f32>(e.x);
        if (v.x < 0.0 && v.y < 0.0) { s = s_tl + atan2(-v.y, -v.x) * rc.x; }
        else { s = select(top, left, p.x < p.y); }
      }
      return vec2<f32>(s, s_tl + arc.x);
    }

    fn dash_cov(s: f32, total: f32, d: vec3<f32>) -> f32 {
      let nominal = max(d.x + d.y, 1e-4);
      let k = max(total, 0.001) / (max(floor(total / nominal + 0.5), 1.0) * nominal);
      let period = nominal * k;
      let dash = d.x * k;
      let a = s + d.z * k - dash * 0.5;
      let m = a - period * floor(a / period + 0.5);
      return clamp(dash * 0.5 - abs(m) + 0.5, 0.0, 1.0);
    }

    fn border_over(
      fill: vec4<f32>,
      edge: vec4<f32>,
      d: f32,
      inner_cov: f32,
      soft: f32,
      opacity: f32,
    ) -> vec4<f32> {
      let cov = clamp(0.5 - d / (soft * 2.0), 0.0, 1.0);
      let ring = max(cov - inner_cov, 0.0);
      let hide = clamp(edge.a / clamp(opacity, 1e-6, 1.0), 0.0, 1.0);
      return edge * ring + fill * max(cov - hide * ring, 0.0);
    }

    fn box_cov(p: vec2<f32>, half: vec2<f32>, radii: vec4<f32>) -> f32 {
      var r = radii.x;
      if (p.x > 0.0) { r = select(radii.y, radii.z, p.y > 0.0); }
      else { r = select(radii.x, radii.w, p.y > 0.0); }
      if (r == 0.0) {
        let lo = max(-half, p - vec2<f32>(0.5));
        let hi = min(half, p + vec2<f32>(0.5));
        let e = clamp(hi - lo, vec2<f32>(0.0), vec2<f32>(1.0));
        return e.x * e.y;
      }
      return clamp(0.5 - sd_rounded(p, half, radii), 0.0, 1.0);
    }

    fn hole_alpha(p: vec2<f32>, h: vec4<f32>) -> f32 {
      if (h.w <= 0.0) { return 1.0; }
      return clamp((length(p - h.xy) - (h.z + h.w) * 0.5) / max(h.w - h.z, 1.0) + 0.5, 0.0, 1.0);
    }

    fn layer_load(t: vec2<i32>, clamp_unit: bool) -> vec4<f32> {
      let c = textureLoad(images, t, 0);
      return select(c, clamp(c, vec4<f32>(0.0), vec4<f32>(1.0)), clamp_unit);
    }

    fn layer_texel(t: vec2<i32>, size: vec2<f32>, clamp_unit: bool) -> vec4<f32> {
      if (any(t < vec2<i32>(0)) || any(t >= vec2<i32>(size))) { return vec4<f32>(0.0); }
      return layer_load(t, clamp_unit);
    }
    """#
}
