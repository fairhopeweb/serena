extension ShadersWGSL {
  /// 13-tap Jimenez downsample + 9-tap tent upsample dual-filter backdrop blur pyramid.
  package static let backdropBlurWGSL = #"""
    @group(0) @binding(0) var src: texture_2d<f32>;
    @group(0) @binding(1) var fine: texture_2d<f32>;
    @group(0) @binding(2) var smp: sampler;

    struct Level {
      w: vec4<f32>,
      region: vec4<f32>,
      map: vec4<f32>,
      place: vec4<f32>,
    };
    @group(0) @binding(3) var<uniform> u: Level;

    struct V {
      @builtin(position) pos: vec4<f32>,
      @location(0) uv: vec2<f32>,
    };

    @vertex
    fn vs(@builtin(vertex_index) vi: u32) -> V {
      let p = vec2<f32>(f32((vi << 1u) & 2u), f32(vi & 2u));
      var o: V;
      o.pos = vec4<f32>(p * 2.0 - 1.0, 0.0, 1.0);
      o.uv = vec2<f32>(p.x, 1.0 - p.y);
      return o;
    }

    fn s(uv: vec2<f32>) -> vec4<f32> {
      return textureSampleLevel(src, smp, clamp(uv, u.region.xy, u.region.zw), 0.0);
    }

    @fragment
    fn fs_down(in: V) -> @location(0) vec4<f32> {
      let t = 1.0 / vec2<f32>(textureDimensions(src, 0));
      let uv = in.uv * u.map.xy + u.map.zw;
      let a = s(uv + t * vec2<f32>(-2.0, -2.0));
      let b = s(uv + t * vec2<f32>(0.0, -2.0));
      let c = s(uv + t * vec2<f32>(2.0, -2.0));
      let d = s(uv + t * vec2<f32>(-1.0, -1.0));
      let e = s(uv + t * vec2<f32>(1.0, -1.0));
      let f = s(uv + t * vec2<f32>(-2.0, 0.0));
      let g = s(uv);
      let h = s(uv + t * vec2<f32>(2.0, 0.0));
      let i = s(uv + t * vec2<f32>(-1.0, 1.0));
      let j = s(uv + t * vec2<f32>(1.0, 1.0));
      let k = s(uv + t * vec2<f32>(-2.0, 2.0));
      let l = s(uv + t * vec2<f32>(0.0, 2.0));
      let m = s(uv + t * vec2<f32>(2.0, 2.0));
      let mid = (d + e + i + j) * 0.125;
      let q0 = (a + b + g + f) * 0.03125 + (b + c + h + g) * 0.03125;
      let q1 = (f + g + l + k) * 0.03125 + (g + h + m + l) * 0.03125;
      return mid + q0 + q1;
    }

    @fragment
    fn fs_up(in: V) -> @location(0) vec4<f32> {
      let t = 1.0 / vec2<f32>(textureDimensions(src, 0));
      let uv = in.uv * u.map.xy + u.map.zw;
      var c = s(uv) * 4.0;
      let axis = s(uv + vec2<f32>(t.x, 0.0)) + s(uv - vec2<f32>(t.x, 0.0))
        + s(uv + vec2<f32>(0.0, t.y)) + s(uv - vec2<f32>(0.0, t.y));
      let diag = s(uv + t) + s(uv - t)
        + s(uv + vec2<f32>(t.x, -t.y)) + s(uv + vec2<f32>(-t.x, t.y));
      c = (c + axis * 2.0 + diag) / 16.0;
      let f = textureSampleLevel(fine, smp, clamp(uv, u.region.xy, u.region.zw), 0.0);
      return mix(f, c, u.w.x);
    }
    """#

  /// Composites a dual-filter blurred backdrop inside a rounded, soft-clipped quad.
  package static let backdropCompositeWGSL = #"""
    struct Globals {
      viewport: vec2<f32>,
      split_time: vec2<f32>,
      flags: vec4<f32>,
    };

    @group(0) @binding(0) var<uniform> g: Globals;
    @group(0) @binding(3) var<uniform> projection: vec4<f32>;
    @group(1) @binding(0) var blurred: texture_2d<f32>;
    @group(1) @binding(1) var smp: sampler;

    struct Level {
      w: vec4<f32>,
      region: vec4<f32>,
      map: vec4<f32>,
      place: vec4<f32>,
    };
    @group(1) @binding(2) var<uniform> u: Level;

    struct In {
      @builtin(vertex_index) vi: u32,
      @location(0) rect: vec4<f32>,
      @location(1) radii: vec4<f32>,
      @location(2) fill: vec4<f32>,
      @location(6) clip: vec4<f32>,
      @location(7) fade: vec4<u32>,
    };

    struct Out {
      @builtin(position) pos: vec4<f32>,
      @location(0) @interpolate(flat) rect: vec4<f32>,
      @location(1) @interpolate(flat) radii: vec4<f32>,
      @location(2) @interpolate(flat) alpha: f32,
      @location(3) @interpolate(flat) clip: vec4<f32>,
      @location(4) @interpolate(flat) fade: vec4<u32>,
    };

    @vertex
    fn vs(i: In) -> Out {
      let corner = vec2<f32>(f32(i.vi & 1u), f32(i.vi >> 1u));
      let p = i.rect.xy - vec2<f32>(1.0) + corner * (i.rect.zw + vec2<f32>(2.0));
      let size_px = select(g.viewport, projection.zw, projection.z > 0.0);
      let local = p - projection.xy;
      var o: Out;
      let nx = local.x / size_px.x * 2.0 - 1.0;
      let ny = 1.0 - local.y / size_px.y * 2.0;
      o.pos = vec4<f32>(nx, ny, 0.0, 1.0);
      o.rect = i.rect;
      o.radii = i.radii;
      o.alpha = i.fill.a;
      o.clip = i.clip;
      o.fade = i.fade;
      return o;
    }

    @fragment
    fn fs(i: Out) -> @location(0) vec4<f32> {
      let screen = i.pos.xy + projection.xy;
      let half = i.rect.zw * 0.5;
      let d = sd_rounded(screen - (i.rect.xy + half), half, i.radii);
      let clip = clip_alpha_stops(screen, i.clip, i.fade, g.flags.zw);
      let cov = clamp(0.5 - d, 0.0, 1.0) * clip * i.alpha;
      let col = textureSampleLevel(blurred, smp, (screen - u.place.xy) / u.place.zw, 0.0);
      return col * cov;
    }
    """#

  /// Separable Gaussian blur + exact area prefilter for isolated `Rgba16Float` layer targets.
  package static let layerBlurWGSL = #"""
    struct Uniforms {
      config: vec4<f32>,
      mapping: vec4<f32>,
      taps: array<vec4<f32>, 128>,
    };
    @group(0) @binding(0) var source: texture_2d<f32>;
    @group(0) @binding(1) var linear: sampler;
    @group(0) @binding(2) var<uniform> u: Uniforms;
    override MODE: u32 = 0u;
    override ADDITIVE: bool = false;

    @vertex
    fn vs(@builtin(vertex_index) v: u32) -> @builtin(position) vec4<f32> {
      let x = f32((v << 1u) & 2u) * 2.0 - 1.0;
      let y = f32(v & 2u) * 2.0 - 1.0;
      return vec4<f32>(x, y, 0.0, 1.0);
    }

    fn bounded_load(p: vec2<i32>) -> vec4<f32> {
      if (any(p < vec2<i32>(0)) || any(p >= vec2<i32>(u.config.xy))) {
        return vec4<f32>(0.0);
      }
      let color = textureLoad(source, p, 0);
      return select(color, clamp(color, vec4<f32>(0.0), vec4<f32>(1.0)), ADDITIVE);
    }

    fn sample_zero(p: vec2<f32>) -> vec4<f32> {
      if (ADDITIVE) {
        let q = p - 0.5;
        let base = vec2<i32>(floor(q));
        let frac = fract(q);
        let a = bounded_load(base);
        let b = bounded_load(base + vec2<i32>(1, 0));
        let c = bounded_load(base + vec2<i32>(0, 1));
        let d = bounded_load(base + vec2<i32>(1, 1));
        return mix(mix(a, b, frac.x), mix(c, d, frac.x), frac.y);
      }
      let lo = clamp(p + 0.5, vec2<f32>(0.0), vec2<f32>(1.0));
      let hi = clamp(u.config.xy + 0.5 - p, vec2<f32>(0.0), vec2<f32>(1.0));
      let edge = lo * hi;
      let uv = clamp(p, vec2<f32>(0.5), u.config.xy - 0.5) / vec2<f32>(textureDimensions(source));
      return textureSampleLevel(source, linear, uv, 0.0) * edge.x * edge.y;
    }

    @fragment
    fn fs(@builtin(position) p: vec4<f32>) -> @location(0) vec4<f32> {
      if (MODE == 2u) {
        let lo = (p.xy - 0.5) * u.mapping.xy;
        let hi = (p.xy + 0.5) * u.mapping.xy;
        var sum = vec4<f32>(0.0);
        for (var y = i32(floor(lo.y)); y < i32(ceil(hi.y)); y++) {
          let wy = max(0.0, min(hi.y, f32(y + 1)) - max(lo.y, f32(y)));
          for (var x = i32(floor(lo.x)); x < i32(ceil(hi.x)); x++) {
            let wx = max(0.0, min(hi.x, f32(x + 1)) - max(lo.x, f32(x)));
            sum += bounded_load(vec2<i32>(x, y)) * wx * wy;
          }
        }
        return sum / (u.mapping.x * u.mapping.y);
      }
      if (MODE == 3u) {
        return sample_zero(p.xy * u.mapping.xy);
      }
      let axis = select(vec2<f32>(1.0, 0.0), vec2<f32>(0.0, 1.0), u.config.z > 0.5);
      var color = sample_zero(p.xy) * u.taps[0].y;
      for (var tap = 1u; tap < u32(u.config.w); tap++) {
        let offset = axis * u.taps[tap].x;
        color += (sample_zero(p.xy + offset) + sample_zero(p.xy - offset)) * u.taps[tap].y;
      }
      return color;
    }
    """#
}
