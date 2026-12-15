private import Synchronization

/// Discriminant identifying the GPU effect pipeline evaluated for a `PrimitiveKind.effect` slot.
@frozen
package enum EffectKind: UInt32, BitwiseCopyable, Sendable, Equatable, Hashable {
  case meshGradient = 0
  case glow = 1
  case pulse = 2
  case grain = 3
  case shimmer = 4
  case liquidGlass = 5
  case audioBars = 6
  case custom = 7
}

/// Execution phase controlling whether a `PrimitiveKind.effect` requires a backdrop capture.
@frozen
public enum EffectPhase: UInt32, BitwiseCopyable, Sendable, Equatable, Hashable {
  case backdrop = 0
  case draw = 1
}

/// Visual bloom profile for `EffectKind.glow`.
@frozen
public enum GlowStyle: UInt32, BitwiseCopyable, Sendable, Equatable, Hashable {
  case soft = 0
  case neon = 1
  case aura = 2
}

/// Animated emission profile for `EffectKind.pulse`.
@frozen
public enum PulseStyle: UInt32, BitwiseCopyable, Sendable, Equatable, Hashable {
  case radar = 0
  case breathe = 1
  case ripple = 2
}

/// Optical preset for `EffectKind.liquidGlass`.
@frozen
package enum GlassVisualStyle: UInt32, BitwiseCopyable, Sendable, Equatable, Hashable {
  case regular = 0
  case clear = 1
  case tinted = 2
}

/// Fixed 256-byte (16 × 16-byte SIMD) C-ABI effect payload shared lockstep across Swift, MSL,
/// WGSL, and `SerenaRef`.
@frozen
package struct GPUEffectPayload: BitwiseCopyable, Sendable, Equatable {
  /// `[x, y, width, height]` in device pixels.
  package var rect: SIMD4<Float>
  /// Corner radii `[tl, tr, br, bl]` in device pixels (negative selects Apple continuous squircle).
  package var radii: SIMD4<Float>
  /// Scissor clip rect `[x0, y0, x1, y1]` in device pixels.
  package var clip: SIMD4<Float>
  /// `[kind, phase, style, customShaderID]`.
  package var header: SIMD4<UInt32>
  /// `[time, intensity, radius, opacity]`.
  package var timing: SIMD4<Float>
  /// `[param0, param1, pointerU, pointerV]` (bevel/speed/gap, smin-k/angle/align, pointer UV).
  package var params: SIMD4<Float>
  /// Primary premultiplied linear RGBA color.
  package var color0: SIMD4<Float>
  /// Secondary premultiplied linear RGBA color.
  package var color1: SIMD4<Float>
  /// Tertiary premultiplied linear RGBA color.
  package var color2: SIMD4<Float>
  /// Quaternary premultiplied linear RGBA color.
  package var color3: SIMD4<Float>
  /// Optional paired sibling rect `[x, y, w, h]` for `GlassEffectContainer` `smin` smooth union.
  package var siblingRect: SIMD4<Float>
  /// Optional paired sibling corner radii `[tl, tr, br, bl]`.
  package var siblingRadii: SIMD4<Float>
  /// Audio waveform bar levels `0...3` in `[0, 1]`.
  package var bars0: SIMD4<Float>
  /// Audio waveform bar levels `4...7` in `[0, 1]`.
  package var bars1: SIMD4<Float>
  /// Audio waveform bar levels `8...11` in `[0, 1]`.
  package var bars2: SIMD4<Float>
  /// Audio levels `12...15`, or bit-cast vector offset/count in xy for other kinds.
  package var bars3: SIMD4<Float>

  @inlinable
  package init(
    rect: SIMD4<Float>,
    radii: SIMD4<Float> = .zero,
    clip: SIMD4<Float> = GPUInstance.noClip,
    kind: EffectKind,
    phase: EffectPhase = .draw,
    style: UInt32 = 0,
    customShaderID: UInt32 = 0,
    time: Float = 0.0,
    intensity: Float = 1.0,
    radius: Float = 0.0,
    opacity: Float = 1.0,
    params: SIMD4<Float> = SIMD4(0.0, 0.0, -1.0, -1.0),
    color0: SIMD4<Float> = .zero,
    color1: SIMD4<Float> = .zero,
    color2: SIMD4<Float> = .zero,
    color3: SIMD4<Float> = .zero,
    siblingRect: SIMD4<Float> = .zero,
    siblingRadii: SIMD4<Float> = .zero,
    bars0: SIMD4<Float> = .zero,
    bars1: SIMD4<Float> = .zero,
    bars2: SIMD4<Float> = .zero,
    bars3: SIMD4<Float> = .zero
  ) {
    self.rect = rect
    self.radii = radii
    self.clip = clip
    self.header = SIMD4(kind.rawValue, phase.rawValue, style, customShaderID)
    self.timing = SIMD4(time, intensity, radius, opacity)
    self.params = params
    self.color0 = color0
    self.color1 = color1
    self.color2 = color2
    self.color3 = color3
    self.siblingRect = siblingRect
    self.siblingRadii = siblingRadii
    self.bars0 = bars0
    self.bars1 = bars1
    self.bars2 = bars2
    self.bars3 = bars3
  }

  @inlinable
  package var kind: EffectKind {
    EffectKind(rawValue: header.x) ?? .meshGradient
  }

  @inlinable
  package var phase: EffectPhase {
    EffectPhase(rawValue: header.y) ?? .draw
  }

  @inlinable
  package var style: UInt32 {
    header.z
  }

  @inlinable
  package var customShaderID: UInt32 {
    header.w
  }

  @inlinable
  package var needsBackdrop: Bool {
    kind == .liquidGlass || (kind == .custom && phase == .backdrop)
  }

  /// Outward pixel expansion beyond `rect` required for glow/pulse halos or AA edges.
  @inlinable
  package var drawOutset: Float {
    let rawR = timing.z.isFinite ? min(max(timing.z, 0.0), 256.0) : 0.0
    switch kind {
    case .glow:
      return rawR * 3.0 + 2.0
    case .pulse:
      return rawR + 2.0
    default:
      return 1.5
    }
  }

  /// World-space pixel bounding box `[x, y, width, height]` covering this effect (including glow
  /// halos or paired `liquidGlass` smooth-union siblings).
  @inlinable
  package var drawBounds: SIMD4<Float> {
    guard rect.x.isFinite && rect.y.isFinite && rect.z.isFinite && rect.w.isFinite,
      rect.z > 0.0 && rect.w > 0.0
    else {
      return .zero
    }
    var minX = rect.x
    var minY = rect.y
    var maxX = rect.x + rect.z
    var maxY = rect.y + rect.w
    if kind == .liquidGlass,
      siblingRect.x.isFinite && siblingRect.y.isFinite
        && siblingRect.z.isFinite && siblingRect.w.isFinite,
      siblingRect.z > 0.0 && siblingRect.w > 0.0,
      params.y.isFinite && params.y > 0.0 && params.y < 1e20
    {
      minX = min(minX, siblingRect.x)
      minY = min(minY, siblingRect.y)
      maxX = max(maxX, siblingRect.x + siblingRect.z)
      maxY = max(maxY, siblingRect.y + siblingRect.w)
    }
    let pad = drawOutset
    let ox = minX - pad
    let oy = minY - pad
    return SIMD4(ox, oy, max((maxX + pad) - ox, 0.0), max((maxY + pad) - oy, 0.0))
  }

  /// Clamped integer backdrop capture rectangle `(x0, y0, width, height)` in target-local pixels
  /// matching across `SerenaRef`, `SerenaMetal`, and `SerenaGPU`.
  package func backdropCaptureRegion(
    targetOrigin: SIMD2<Float>,
    targetWidth: Int,
    targetHeight: Int
  ) -> (x0: Int, y0: Int, width: Int, height: Int, blurSigma: Float) {
    let bounds = drawBounds
    guard bounds.z > 0.0 && bounds.w > 0.0 && targetWidth > 0 && targetHeight > 0 else {
      return (0, 0, 0, 0, 0.0)
    }
    let sigma = (timing.z.isFinite && timing.z > 0.0) ? min(timing.z, 156.2) : 0.0
    let bevel: Float =
      kind == .liquidGlass
      ? min(max(params.x.isFinite && params.x > 0.0 ? params.x : 14.0, 2.0), 48.0)
      : 0.0
    let reach = sigma * 3.0 + bevel * 0.75 + 4.0
    let x0 = Self.clampInt(
      (bounds.x - reach - targetOrigin.x).rounded(.down), min: 0, max: targetWidth
    )
    let y0 = Self.clampInt(
      (bounds.y - reach - targetOrigin.y).rounded(.down), min: 0, max: targetHeight
    )
    let x1 = Self.clampInt(
      (bounds.x + bounds.z + reach - targetOrigin.x).rounded(.up), min: x0, max: targetWidth
    )
    let y1 = Self.clampInt(
      (bounds.y + bounds.w + reach - targetOrigin.y).rounded(.up), min: y0, max: targetHeight
    )
    return (x0, y0, max(x1 - x0, 0), max(y1 - y0, 0), sigma)
  }

  private static func clampInt(_ value: Float, min lo: Int, max hi: Int) -> Int {
    guard value.isFinite else { return lo }
    if value <= Float(lo) { return lo }
    if value >= Float(hi) { return hi }
    return Int(value)
  }
}

/// 80-byte per-draw effect pass uniform block shared lockstep between Swift, MSL, and WGSL.
@frozen
package struct EffectPassUniform: BitwiseCopyable, Sendable, Equatable {
  /// `[viewport.x, viewport.y, splitTime.x, splitTime.y]`.
  package var viewportTime: SIMD4<Float>
  /// `GlobalsUniform.flags`.
  package var flags: SIMD4<Float>
  /// Isolated layer projection `[originX, originY, width, height]` or `.zero` for main target.
  package var projection: SIMD4<Float>
  /// Captured backdrop placement `[originX, originY, width, height]` in world device pixels.
  package var backdropPlace: SIMD4<Float>
  /// Packed soft-edge clip fade words copied from the emitting `GPUInstance.fade`.
  package var fade: SIMD4<UInt32>

  @inlinable
  package init(
    globals: GlobalsUniform,
    projection: SIMD4<Float> = .zero,
    backdropPlace: SIMD4<Float> = SIMD4(0.0, 0.0, 1.0, 1.0),
    fade: SIMD4<UInt32> = .zero
  ) {
    self.viewportTime = SIMD4(
      globals.viewport.x, globals.viewport.y, globals.splitTime.x, globals.splitTime.y
    )
    self.flags = globals.flags
    self.projection = projection
    self.backdropPlace = backdropPlace
    self.fade = fade
  }
}

extension GPUInstance {
  /// Encodes a `PrimitiveKind.effect` draw record referencing `payloadIndex` in `effects`.
  @inlinable
  package static func effect(
    payloadIndex: Int,
    payload: GPUEffectPayload,
    fade: SIMD4<UInt32> = .zero
  ) -> GPUInstance {
    let opacity = payload.timing.w.isFinite ? min(max(payload.timing.w, 0.0), 1.0) : 1.0
    return GPUInstance(
      rect: payload.drawBounds,
      radii: payload.radii,
      fill: SIMD4(0.0, 0.0, 0.0, opacity),
      border: .zero,
      params: SIMD4(
        Float(max(payloadIndex, 0)),
        PrimitiveKind.effect.shaderValue,
        payload.drawOutset,
        opacity
      ),
      uv: .zero,
      clip: payload.clip,
      fade: fade
    )
  }
}

/// Evaluation context passed to custom CPU `EffectRegistry` evaluators (`SerenaRef`) and effect
/// hooks describing the active effect geometry, timing, uniforms, and colors.
@frozen
public struct EffectSite: BitwiseCopyable, Sendable, Equatable {
  public var rect: SIMD4<Float>
  public var radii: SIMD4<Float>
  public var clip: SIMD4<Float>
  public var opacity: Float
  public var time: Float
  public var intensity: Float
  public var radius: Float
  public var params: SIMD4<Float>
  public var color0: SIMD4<Float>
  public var color1: SIMD4<Float>
  public var color2: SIMD4<Float>
  public var color3: SIMD4<Float>
  public var arenaOffset: UInt32
  public var arenaCount: UInt16
  public var phase: EffectPhase
  public var style: UInt32

  package init(payload: GPUEffectPayload) {
    self.rect = payload.rect
    self.radii = payload.radii
    self.clip = payload.clip
    self.opacity = payload.timing.w
    self.time = payload.timing.x
    self.intensity = payload.timing.y
    self.radius = payload.timing.z
    self.params = payload.params
    self.color0 = payload.color0
    self.color1 = payload.color1
    self.color2 = payload.color2
    self.color3 = payload.color3
    self.arenaOffset = payload.arenaOffset
    self.arenaCount = payload.arenaCount
    self.phase = payload.phase
    self.style = payload.style
  }
}

/// CPU evaluator callback for a custom `ShaderEffect` or `LayerEffect` rendered by `SerenaRef`.
///
/// The uniforms span is already sliced to this site. Backdrop sampling takes world pixels,
/// auxiliary sampling takes slot 0 or 1 and normalized, clamp-to-edge UV coordinates.
/// Must return premultiplied linear RGBA.
public typealias CustomEffectCPUEvaluator =
  @Sendable (
    _ point: SIMD2<Float>,
    _ site: EffectSite,
    _ sampleBackdrop: (SIMD2<Float>) -> SIMD4<Float>,
    _ sampleBlurred: (SIMD2<Float>) -> SIMD4<Float>,
    _ uniforms: Span<SIMD4<Float>>,
    _ sampleAuxiliary: (Int, SIMD2<Float>) -> SIMD4<Float>
  ) -> SIMD4<Float>

/// Registration record for a custom `ShaderEffect` (`.draw`) or `LayerEffect` (`.backdrop`) hook
/// providing optional MSL, WGSL, and CPU (`SerenaRef`) fragment implementations.
package final class CustomEffectShader: Sendable {
  /// A registration is immutable. Its identity includes source and compile options, even when
  /// another registry reuses the same numeric shader ID. No per-draw string keys are needed.
  private static let nextKey = Atomic<UInt64>(0)
  package let pipelineKey = nextKey.wrappingAdd(1, ordering: .relaxed).newValue
  package let id: UInt32
  package let name: String
  package let phase: EffectPhase
  package let safeMath: Bool
  /// Optional WGSL `eval_custom_effect` body accepting
  /// `(p, uv, payload, backdrop, blurred)` and returning `vec4<f32>`.
  package let wgslFunction: String?
  /// Optional MSL `eval_custom_effect` body accepting
  /// `(p, uv, payload, backdrop, blurred, inputs)` and returning `float4`.
  package let mslFunction: String?
  /// Optional CPU reference evaluator for `SerenaRef`.
  package let cpuEvaluator: CustomEffectCPUEvaluator?

  package init(
    id: UInt32,
    name: String,
    phase: EffectPhase = .draw,
    wgslFunction: String? = nil,
    mslFunction: String? = nil,
    safeMath: Bool = false,
    cpuEvaluator: CustomEffectCPUEvaluator? = nil
  ) {
    self.id = id
    self.name = name
    self.phase = phase
    self.wgslFunction = wgslFunction
    self.mslFunction = mslFunction
    self.safeMath = safeMath
    self.cpuEvaluator = cpuEvaluator
  }
}

/// Thread-safe registry mapping non-zero `customShaderID` handles to `CustomEffectShader` hooks
/// across `SerenaRef`, `SerenaMetal`, and `SerenaGPU`.
@safe
public final class EffectRegistry: Sendable {
  public static let shared = EffectRegistry()

  private struct State: Sendable {
    var revision: UInt64 = 0
    var nextID: UInt32 = 1
    var shaders: [UInt32: CustomEffectShader] = [:]
  }

  private let state = Mutex(State())
  package var revision: UInt64 { state.withLock { $0.revision } }

  package init() {}

  /// Registers a custom effect shader and returns its unique non-zero `customShaderID`.
  ///
  /// WGSL supplies `eval_custom_effect(p, uv, payload, backdrop, blurred)`. Use
  /// `effect_uniform(i)` and `effect_sample(slot, uv)` to read the bound inputs.
  /// MSL adds a final `thread const EffectInputs &inputs` argument. Pass `inputs` first
  /// to both helpers. Indices are unsigned. An unbound texture or out-of-range index yields
  /// transparent black. Samples use linear filtering, normalized UVs, clamp-to-edge, and
  /// hardware sRGB decoding only for sRGB texture formats. No alpha conversion is applied.
  /// Set `safeMath` to opt in to Metal safe floating-point compilation for sensitive hashes.
  @discardableResult
  public func register(
    name: String,
    phase: EffectPhase = .draw,
    wgslFunction: String? = nil,
    mslFunction: String? = nil,
    safeMath: Bool = false,
    cpuEvaluator: CustomEffectCPUEvaluator? = nil
  ) -> UInt32 {
    state.withLock { current in
      var id = current.nextID
      while current.shaders[id] != nil {
        id = id == .max ? 1 : id &+ 1
        precondition(id != current.nextID, "Effect registry exhausted")
      }
      current.nextID = id == .max ? 1 : id &+ 1
      current.revision &+= 1
      current.shaders[id] = CustomEffectShader(
        id: id,
        name: name,
        phase: phase,
        wgslFunction: wgslFunction,
        mslFunction: mslFunction,
        safeMath: safeMath,
        cpuEvaluator: cpuEvaluator
      )
      return id
    }
  }

  /// Registers a `CustomEffectShader` under its explicit non-zero `id`.
  package func register(_ shader: CustomEffectShader) {
    guard shader.id != 0 else { return }
    let replaced = state.withLock { current in
      current.revision &+= 1
      if current.nextID <= shader.id {
        current.nextID = shader.id == .max ? 1 : shader.id &+ 1
      }
      return current.shaders.updateValue(shader, forKey: shader.id)
    }
    withExtendedLifetime(replaced) {}
  }

  /// Looks up the registered shader for `id`, or `nil` if unknown.
  package func shader(for id: UInt32) -> CustomEffectShader? {
    guard id != 0 else { return nil }
    return state.withLock { $0.shaders[id] }
  }

  /// Unregisters the shader for `id`.
  public func unregister(_ id: UInt32) {
    let removed = state.withLock { current in
      let removed = current.shaders.removeValue(forKey: id)
      if removed != nil { current.revision &+= 1 }
      return removed
    }
    // A CPU evaluator's captures may reenter the registry during destruction.
    withExtendedLifetime(removed) {}
  }
}
