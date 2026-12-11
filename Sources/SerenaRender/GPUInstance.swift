package import SerenaCore

/// Primitive discriminant stored in `GPUInstance.params.y`, matching the WGSL uber-shader ABI.
///
/// Mirrors Rune's 14-kind instanced uber-quad architecture (`crates/rune/src/render/instance.rs`).
@frozen
package enum PrimitiveKind: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case rect = 0
  case shadow = 1
  case glyph = 2
  case insetShadow = 3
  case verticalGradient = 4
  case segment = 5
  case triangle = 6
  case image = 7
  case layer = 8
  case layerEnd = 9
  case dashedBorder = 10
  case radialGradient = 11
  case effect = 12
  case backdropBlur = 13

  @inlinable
  package var shaderValue: Float {
    Float(rawValue)
  }
}

/// 32-byte per-frame uniform block bound at `@group(0) @binding(0)` by the uber-shader.
@frozen
package struct GlobalsUniform: BitwiseCopyable, Sendable, Equatable {
  package var viewport: SIMD2<Float>
  /// Split presentation timestamp `[tHi, tLo]` for analytic GPU springs.
  package var splitTime: SIMD2<Float>
  /// `[srgbBlend, byteSource, fadeStop0, fadeStop1]`.
  package var flags: SIMD4<Float>

  @inlinable
  package init(
    viewport: SIMD2<Float>,
    splitTime: SIMD2<Float> = .zero,
    flags: SIMD4<Float> = .zero
  ) {
    self.viewport = viewport
    self.splitTime = splitTime
    self.flags = flags
  }
}

/// Single 128-byte (8 × 16-byte vector) GPU instance record in device pixels.
///
/// Layout is verified at compile/test time to match WGSL `@location(0)...(7)` vertex instance
/// attributes with zero padding bytes, making `Span<GPUInstance>` / `RawSpan` uploads zero-copy.
@frozen
package struct GPUInstance: BitwiseCopyable, Sendable, Equatable {
  /// `[x, y, width, height]` in device pixels.
  package var rect: SIMD4<Float>
  /// Corner radii `[tl, tr, br, bl]` (negative selects Apple continuous squircle curve).
  package var radii: SIMD4<Float>
  /// Premultiplied linear RGBA fill color.
  package var fill: SIMD4<Float>
  /// Premultiplied linear RGBA border color (or kind-specific metadata for glyph/image/layer).
  package var border: SIMD4<Float>
  /// `[borderWidth, kind, shadowSigma, opacityOrGamma]`.
  package var params: SIMD4<Float>
  /// Atlas UV rect, gradient stops, or per-side border widths.
  package var uv: SIMD4<Float>
  /// Clip rect `[x0, y0, x1, y1]` in device pixels.
  package var clip: SIMD4<Float>
  /// Packed f16 soft-edge fade widths (`fade[0..1]`), normalized offsets (`fade[2]`), and
  /// signed/mixed clip corner radii (`fade[3]`).
  package var fade: SIMD4<UInt32>

  package static let noClip = SIMD4<Float>(-1e6, -1e6, 1e6, 1e6)

  @inlinable
  package init(
    rect: SIMD4<Float>,
    radii: SIMD4<Float> = .zero,
    fill: SIMD4<Float> = .zero,
    border: SIMD4<Float> = .zero,
    params: SIMD4<Float> = .zero,
    uv: SIMD4<Float> = .zero,
    clip: SIMD4<Float> = GPUInstance.noClip,
    fade: SIMD4<UInt32> = .zero
  ) {
    self.rect = rect
    self.radii = radii
    self.fill = fill
    self.border = border
    self.params = params
    self.uv = uv
    self.clip = clip
    self.fade = fade
  }

  /// Convenience factory for a rounded rectangle primitive (`PrimitiveKind.rect`).
  @inlinable
  package static func roundedRect(
    rect: SIMD4<Float>,
    radius: Float = 0,
    fill: Color,
    border: Color = .clear,
    borderWidth: Float = 0,
    clip: SIMD4<Float> = GPUInstance.noClip
  ) -> GPUInstance {
    GPUInstance(
      rect: rect,
      radii: SIMD4(repeating: radius),
      fill: fill.simd,
      border: border.simd,
      params: SIMD4(borderWidth, PrimitiveKind.rect.shaderValue, 0, 1.0),
      uv: .zero,
      clip: clip,
      fade: .zero
    )
  }

  /// Convenience factory for an analytic Gaussian rounded-box shadow (`PrimitiveKind.shadow`).
  @inlinable
  package static func shadow(
    rect: SIMD4<Float>,
    radius: Float = 0,
    color: Color,
    sigma: Float,
    clip: SIMD4<Float> = GPUInstance.noClip
  ) -> GPUInstance {
    GPUInstance(
      rect: rect,
      radii: SIMD4(repeating: radius),
      fill: color.simd,
      border: .zero,
      params: SIMD4(0, PrimitiveKind.shadow.shaderValue, sigma, 1.0),
      uv: .zero,
      clip: clip,
      fade: .zero
    )
  }
}

/// Abstract GPU/CPU rendering backend contract (implemented by `SerenaRef` CPU oracle in Phase 1
/// and WebGPU/Dawn or Vulkan/Metal in Phase 2).
package protocol RenderBackend: ~Copyable {
  associatedtype BackendError: Error

  mutating func submit(
    globals: GlobalsUniform,
    instances: Span<GPUInstance>
  ) throws(BackendError)
}
