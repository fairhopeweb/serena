package import SerenaRender

/// Embedded WGSL shader sources matching Serena's 128-byte `GPUInstance` and 32-byte
/// `GlobalsUniform` ABI.
package enum ShadersWGSL {
  /// Anchor in `uberBaseWGSL` before which Windfoil splices the outline and LCD glyph branches.
  package static let glyphBranchAnchor = "  if i.uv.z > 0.0 || rotated {"

  /// Outline and subpixel-mask branch spliced by `ShaderComposer.windfoilWGSL()`.
  package static let outlineBranchSplice = """
      if i.radii.w > 0.0 {
        cov = outline_glyph(i, screen);
      } else if i.radii.x > 0.5 && !(i.uv.z > 0.0 || rotated) {
        cov = lcd_mask(i, screen);
      } else if i.uv.z > 0.0 || rotated {
    """

  /// Marker in `uberBaseWGSL` selecting the general uber shader (`-1.0`) vs a kind-pinned shader.
  package static let pinnedKindOffDecl = "const PINNED_KIND: f32 = -1.0;"

  /// Marker in `outlineWGSL` disabling subpixel LCD coverage unless enabled by dual-source variant.
  package static let outlineSubpixelOffDecl = "const OUTLINE_SUBPIXEL: bool = false;"

  /// Fragment entry header renamed when composing the dual-source LCD variant.
  package static let fragmentEntryDecl = "@fragment\nfn fs(i: Out) -> @location(0) vec4<f32> {"

  /// Shared rounded and Apple continuous squircle SDF math (`sd_continuous`, `sd_rounded`).
  static let roundedSDFWGSL = #"""
    const CONTINUOUS_K: f32 = 1.52866483;

    fn sd_continuous(p: vec2<f32>, half: vec2<f32>, r: f32) -> f32 {
      let e = CONTINUOUS_K * r;
      let q = half - abs(p);
      let v = vec2<f32>(e) - q;
      if (v.x <= 0.0 || v.y <= 0.0) {
        return max(-q.x, -q.y);
      }
      let u = atan2(v.y, v.x) * (4.0 / 3.14159265) - 1.0;
      let u2 = u * u;
      let poly = 1.14602295 + u2 * (-0.37573161 + u2 * (0.30796609 - 0.07724354 * u2));
      return length(v) - e * poly;
    }

    fn sd_rounded(p: vec2<f32>, half: vec2<f32>, radii: vec4<f32>) -> f32 {
      var r = radii.x;
      if (p.x > 0.0) {
        r = select(radii.y, radii.z, p.y > 0.0);
      } else {
        r = select(radii.x, radii.w, p.y > 0.0);
      }
      let max_r = max(min(half.x, half.y), 0.0);
      if (r < 0.0) {
        return sd_continuous(p, half, min(-r, max_r));
      }
      r = min(r, max_r);
      let q = abs(p) - half + vec2<f32>(r);
      return min(max(q.x, q.y), 0.0) + length(max(q, vec2<f32>(0.0))) - r;
    }
    """#

  /// Shared soft-edge fade, rounded, and Apple continuous squircle clip math (`clip.wgsl`).
  package static let clipWGSL = "\(roundedSDFWGSL)\n\n\(clipFadeWGSL)"

  private static let clipFadeWGSL = #"""
    fn ramp(d: f32, fade: f32) -> f32 {
      if (fade == 0.0) {
        return clamp(d + 0.5, 0.0, 1.0);
      }
      let x = clamp(d / abs(fade), 0.0, 1.0);
      if (fade < 0.0) {
        return x;
      }
      return x * x * (3.0 - 2.0 * x);
    }

    fn ramp_stops(d: f32, fade: f32, ts: vec4<f32>, ys: vec4<f32>) -> f32 {
      if (fade == 0.0) {
        return clamp(d + 0.5, 0.0, 1.0);
      }
      let w = abs(fade);
      if (d >= w) { return 1.0; }
      if (d <= 0.0) { return 0.0; }
      let x = d / w;
      var px = 0.0;
      var py = 0.0;
      for (var k = 0u; k < 4u; k++) {
        let nx = ts[k];
        let ny = ys[k];
        if (x <= nx) {
          let span = nx - px;
          if (span > 1e-6) {
            return mix(py, ny, (x - px) / span);
          }
          return ny;
        }
        px = nx;
        py = ny;
      }
      return 1.0;
    }

    fn unpack_clip_radii(w: u32) -> vec4<f32> {
      if (w == 0u) { return vec4<f32>(0.0); }
      if ((w & 0x60000000u) != 0x60000000u) {
        return vec4<f32>(bitcast<f32>(w));
      }
      let step = select(0.5, 2.0, (w & 0x10000000u) != 0u);
      let sgn = select(1.0, -1.0, (w & 0x80000000u) != 0u);
      return vec4<f32>(
        f32(w & 0x7fu),
        f32((w >> 7u) & 0x7fu),
        f32((w >> 14u) & 0x7fu),
        f32((w >> 21u) & 0x7fu),
      ) * (step * sgn);
    }

    fn unpack_f16(h: u32) -> f32 {
      let sign = (h & 0x8000u) << 16u;
      let exp = (h >> 10u) & 0x1Fu;
      let mant = h & 0x03FFu;
      let sub = sign | bitcast<u32>(f32(mant) * (1.0 / 16777216.0));
      let norm = sign | ((exp + 112u) << 23u) | (mant << 13u);
      let qnan = select(0u, 0x00400000u, mant != 0u);
      let inf_nan = sign | 0x7F800000u | (mant << 13u) | qnan;
      return bitcast<f32>(select(select(norm, inf_nan, exp == 31u), sub, exp == 0u));
    }

    fn unpack_f16x2(packed: u32) -> vec2<f32> {
      return vec2<f32>(unpack_f16(packed & 0xFFFFu), unpack_f16(packed >> 16u));
    }

    fn clip_alpha_stops(p: vec2<f32>, c: vec4<f32>, packed: vec4<u32>, stops: vec2<f32>) -> f32 {
      var f = vec4<f32>(0.0);
      if ((packed.x | packed.y) != 0u) {
        f = vec4<f32>(unpack_f16x2(packed.x), unpack_f16x2(packed.y));
      }
      let hard = vec4<f32>(p - c.xy, c.zw - p);
      var alpha = 1.0;
      if (packed.z == 0u) {
        alpha = ramp(hard.x, f.x) * ramp(hard.y, f.y) * ramp(hard.z, f.z) * ramp(hard.w, f.w);
      } else if ((packed.z & 0x80808080u) == 0u) {
        for (var edge = 0u; edge < 4u; edge++) {
          let off_u = (packed.z >> (edge * 8u)) & 0x7Fu;
          var a: f32;
          if (off_u >= 127u) {
            a = ramp(hard[edge], 0.0);
          } else if (off_u > 0u) {
            let offset = f32(off_u) * (1.0 / 127.0);
            let shifted = hard[edge] + offset * abs(f[edge]);
            a = min(ramp(hard[edge], 0.0), ramp(shifted, f[edge]));
          } else {
            a = ramp(hard[edge], f[edge]);
          }
          alpha *= a;
        }
      } else {
        let lo = u32(stops.x + 0.5);
        let hi = u32(stops.y + 0.5);
        let inv200 = 1.0 / 200.0;
        let ts = vec4<f32>(
          f32(lo & 0xFFu),
          f32((lo >> 16u) & 0xFFu),
          f32((hi >> 8u) & 0xFFu),
          200.0,
        ) * inv200;
        let ys = vec4<f32>(
          f32((lo >> 8u) & 0xFFu),
          f32(hi & 0xFFu),
          f32((hi >> 16u) & 0xFFu),
          200.0,
        ) * inv200;
        for (var edge = 0u; edge < 4u; edge++) {
          let raw_off = (packed.z >> (edge * 8u)) & 0xFFu;
          let is_stops = (raw_off & 0x80u) != 0u;
          let off_u = raw_off & 0x7Fu;
          var a: f32;
          if (off_u >= 127u) {
            a = ramp(hard[edge], 0.0);
          } else if (off_u > 0u) {
            let shifted = hard[edge] + (f32(off_u) * (1.0 / 127.0)) * abs(f[edge]);
            let r = select(ramp(shifted, f[edge]), ramp_stops(shifted, f[edge], ts, ys), is_stops);
            a = min(ramp(hard[edge], 0.0), r);
          } else if (is_stops) {
            a = ramp_stops(hard[edge], f[edge], ts, ys);
          } else {
            a = ramp(hard[edge], f[edge]);
          }
          alpha *= a;
        }
      }
      if (packed.w != 0u) {
        let half = (c.zw - c.xy) * 0.5;
        let d = sd_rounded(p - c.xy - half, half, unpack_clip_radii(packed.w));
        alpha *= clamp(0.5 - d, 0.0, 1.0);
      }
      return alpha;
    }

    fn clip_alpha(p: vec2<f32>, c: vec4<f32>, packed: vec4<u32>) -> f32 {
      return clip_alpha_stops(p, c, packed, vec2<f32>(0.0));
    }
    """#

  /// Dual-source fragment entry appended when composing the LCD subpixel variant.
  package static let dualEntryWGSL = #"""
    struct DualOut {
      @location(0) @blend_src(0) color: vec4<f32>,
      @location(0) @blend_src(1) blend: vec4<f32>,
    };

    @fragment
    fn fs(i: Out) -> DualOut {
      let c = fs_premul(i);
      if (lcd_cov.w == 0.0) {
        return DualOut(c, vec4<f32>(c.a));
      }
      let e = i.params.w;
      let raw_mean = (lcd_cov.x + lcd_cov.y + lcd_cov.z) / 3.0;
      if (raw_mean < 1.0e-5) {
        return DualOut(vec4<f32>(0.0), vec4<f32>(0.0));
      }
      let mean = pow(raw_mean, e);
      if (mean < 1.0e-5) {
        return DualOut(vec4<f32>(0.0), vec4<f32>(0.0));
      }
      let k = pow(max(lcd_cov.xyz, vec3<f32>(0.0)), vec3<f32>(e)) / mean;
      return DualOut(vec4<f32>(c.rgb * k, c.a), vec4<f32>(c.a * k, c.a));
    }
    """#

  /// Fullscreen exact-texel blit shader for targets without `COPY_DST`.
  package static let blitWGSL = #"""
    @group(0) @binding(0) var source: texture_2d<f32>;

    @vertex
    fn vs(@builtin(vertex_index) index: u32) -> @builtin(position) vec4<f32> {
      let x = f32((index << 1u) & 2u) * 2.0 - 1.0;
      let y = f32(index & 2u) * 2.0 - 1.0;
      return vec4<f32>(x, y, 0.0, 1.0);
    }

    @fragment
    fn fs(@builtin(position) point: vec4<f32>) -> @location(0) vec4<f32> {
      return textureLoad(source, vec2<i32>(point.xy), 0);
    }
    """#

  /// Fullscreen linear-to-sRGB (IEC 61966-2-1) or passthrough blit shader for `RGBA8Unorm`
  /// readback and swapchain presentation.
  package static let presentBlitWGSL = #"""
    struct BlitMode {
      flags: vec4<f32>,
    };

    @group(0) @binding(0) var source: texture_2d<f32>;
    @group(0) @binding(1) var<uniform> mode: BlitMode;

    @vertex
    fn vs(@builtin(vertex_index) index: u32) -> @builtin(position) vec4<f32> {
      let x = f32((index << 1u) & 2u) * 2.0 - 1.0;
      let y = f32(index & 2u) * 2.0 - 1.0;
      return vec4<f32>(x, y, 0.0, 1.0);
    }

    fn iec_srgb(c: f32) -> f32 {
      let v = clamp(c, 0.0, 1.0);
      if (v <= 0.0031308) {
        return v * 12.92;
      }
      return 1.055 * pow(v, 1.0 / 2.4) - 0.055;
    }

    @fragment
    fn fs(@builtin(position) point: vec4<f32>) -> @location(0) vec4<f32> {
      let src = textureLoad(source, vec2<i32>(point.xy), 0);
      if (mode.flags.x > 0.5) {
        return vec4<f32>(
          iec_srgb(src.r),
          iec_srgb(src.g),
          iec_srgb(src.b),
          clamp(src.a, 0.0, 1.0),
        );
      }
      return clamp(src, vec4<f32>(0.0), vec4<f32>(1.0));
    }
    """#

  /// Fullscreen transparent-clear shader (`blend: none`) for scissored partial-damage clears.
  package static let clearWGSL = #"""
    @vertex
    fn vs(@builtin(vertex_index) index: u32) -> @builtin(position) vec4<f32> {
      let x = f32((index << 1u) & 2u) * 2.0 - 1.0;
      let y = f32(index & 2u) * 2.0 - 1.0;
      return vec4<f32>(x, y, 0.0, 1.0);
    }

    @fragment
    fn fs() -> @location(0) vec4<f32> {
      return vec4<f32>(0.0, 0.0, 0.0, 0.0);
    }
    """#

  /// Fullscreen uniform-color clear shader (`blend: none`) for scissored partial-damage clears.
  package static let clearColorWGSL = #"""
    struct ClearUniform {
      color: vec4<f32>,
    };

    @group(0) @binding(0) var<uniform> clear_u: ClearUniform;

    @vertex
    fn vs(@builtin(vertex_index) index: u32) -> @builtin(position) vec4<f32> {
      let x = f32((index << 1u) & 2u) * 2.0 - 1.0;
      let y = f32(index & 2u) * 2.0 - 1.0;
      return vec4<f32>(x, y, 0.0, 1.0);
    }

    @fragment
    fn fs() -> @location(0) vec4<f32> {
      return clear_u.color;
    }
    """#
}

/// Composes Classic, Windfoil, LCD dual-source, and kind-pinned WGSL uber variants.
package enum ShaderComposer {
  /// Primitive kinds that receive dedicated fragment-pinned pipelines in the frame pass.
  package static let pinnedKinds: [PrimitiveKind] = [.rect, .shadow, .glyph]

  /// Classic uber-quad WGSL (`clipWGSL` + `uberBaseWGSL`, bindings 0..3, no outline store).
  package static func classicWGSL() -> String {
    "\(ShadersWGSL.clipWGSL)\n\(ShadersWGSL.uberBaseWGSL)"
  }

  /// Compact classic WGSL for eligible mixed `.rect`/`.shadow` runs (no textures, no fade,
  /// simple axis-aligned clip).
  internal static func classicRectShadowWGSL() -> String {
    "\(ShadersWGSL.roundedSDFWGSL)\n\(ShadersWGSL.uberVertexWGSL)\n"
      + "\(ShadersWGSL.uberMathWGSL)\n\(ShadersWGSL.classicRectShadowFragmentWGSL)"
  }

  /// Windfoil uber-quad WGSL (`clipWGSL` + `uberBaseWGSL` with outline branch + `outlineWGSL`).
  package static func windfoilWGSL() -> String {
    let spliced = replaceFirstOccurrence(
      in: ShadersWGSL.uberBaseWGSL,
      target: ShadersWGSL.glyphBranchAnchor,
      replacement: ShadersWGSL.outlineBranchSplice
    )
    return "\(ShadersWGSL.clipWGSL)\n\(spliced)\n\(ShadersWGSL.outlineWGSL)"
  }

  /// Dual-source subpixel LCD variant built from Windfoil WGSL.
  package static func lcdDualSourceWGSL() -> String {
    let windfoil = windfoilWGSL()
    let renamed = replaceFirstOccurrence(
      in: windfoil,
      target: ShadersWGSL.fragmentEntryDecl,
      replacement: "fn fs_premul(i: Out) -> vec4<f32> {"
    )
    let enabled = replaceFirstOccurrence(
      in: renamed,
      target: ShadersWGSL.outlineSubpixelOffDecl,
      replacement: "const OUTLINE_SUBPIXEL: bool = true;"
    )
    return "enable dual_source_blending;\n\(enabled)\n\(ShadersWGSL.dualEntryWGSL)"
  }

  /// Kind-pinned Windfoil WGSL for `.rect`, `.shadow`, or `.glyph`; returns `nil` for other kinds.
  package static func pinnedKindWGSL(for kind: PrimitiveKind) -> String? {
    guard pinnedKinds.contains(kind) else { return nil }
    let windfoil = windfoilWGSL()
    guard countOccurrences(of: ShadersWGSL.pinnedKindOffDecl, in: windfoil) == 1 else {
      return nil
    }
    let replacement = "const PINNED_KIND: f32 = \(Int(kind.rawValue)).0;"
    return replaceFirstOccurrence(
      in: windfoil,
      target: ShadersWGSL.pinnedKindOffDecl,
      replacement: replacement
    )
  }

  /// Composes the backdrop composite shader prepended with shared `clipWGSL` math.
  package static func backdropCompositeWGSL() -> String {
    "\(ShadersWGSL.clipWGSL)\n\(ShadersWGSL.backdropCompositeWGSL)"
  }

  /// Composes the built-in `PrimitiveKind.effect` shader prepended with shared `clipWGSL` math.
  package static func effectWGSL() -> String {
    "\(ShadersWGSL.clipWGSL)\n\(ShadersWGSL.effectBodyWGSL)\n\(ShadersWGSL.effectEntryWGSL)"
  }

  static func countOccurrences(of needle: String, in haystack: String) -> Int {
    guard !needle.isEmpty else { return 0 }
    var count = 0
    var cursor = haystack.startIndex
    while let range = findRange(of: needle, in: haystack, from: cursor) {
      count += 1
      cursor = range.upperBound
    }
    return count
  }

  static func replaceFirstOccurrence(
    in haystack: String,
    target: String,
    replacement: String
  ) -> String {
    guard let range = findRange(of: target, in: haystack, from: haystack.startIndex) else {
      return haystack
    }
    var copy = haystack
    copy.replaceSubrange(range, with: replacement)
    return copy
  }

  private static func findRange(
    of needle: String,
    in haystack: String,
    from start: String.Index
  ) -> Range<String.Index>? {
    let needleChars = needle.utf8
    let hayChars = haystack.utf8
    let needleLen = needleChars.count
    var idx = start
    while idx < haystack.endIndex {
      guard let end = hayChars.index(idx, offsetBy: needleLen, limitedBy: hayChars.endIndex) else {
        return nil
      }
      if hayChars[idx..<end].elementsEqual(needleChars) {
        return idx..<end
      }
      idx = hayChars.index(after: idx)
    }
    return nil
  }
}
