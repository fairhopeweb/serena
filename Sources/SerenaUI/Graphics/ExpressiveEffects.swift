public import SerenaCore
private import SerenaLayout
public import SerenaRender
internal import SerenaRuntime

// MARK: - MeshGradient View

/// GPU-evaluated 2×2 smooth Hermite mesh gradient with optional animated organic wave warp.
public struct MeshGradient: PrimitiveView, ViewLowerable, PaintedLeafView {
  public let colors: [Color]
  public let speed: Float
  public let intensity: Float
  internal let provenance: SourceProvenance

  public init(
    colors: [Color],
    speed: Float = 0.0,
    intensity: Float = 0.15,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.colors = colors
    self.speed = speed.isFinite ? max(speed, 0.0) : 0.0
    self.intensity = intensity.isFinite ? min(max(intensity, 0.0), 0.5) : 0.15
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = ShapeStyleViewHelper.flexibleBoxPatch(overlay: overlayPatch, session: session)
    base.visual.effectSpec = Self.makeSpec(colors: colors, speed: speed, intensity: intensity)
    base.assigned.insert(.effectSpec)
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    return [
      session.makeLeafNode(path: nodePath, patch: merged, text: nil, provenance: provenance)
    ]
  }

  internal static func makeSpec(
    colors: [Color],
    speed: Float,
    intensity: Float
  ) -> NodeEffectSpec {
    let (c0, c1, c2, c3) = resolveCorners(colors)
    let safeSpeed = speed.isFinite ? max(speed, 0.0) : 0.0
    let safeAmp = intensity.isFinite ? min(max(intensity, 0.0), 0.5) : 0.15
    return NodeEffectSpec(
      kind: .meshGradient,
      phase: .draw,
      intensity: safeAmp,
      speed: safeSpeed > 0.0 ? safeSpeed : 1.0,
      color0: c0,
      color1: c1,
      color2: c2,
      color3: c3,
      animated: safeSpeed > 0.0 && safeAmp > 0.0
    )
  }

  private static func resolveCorners(_ colors: [Color]) -> (Color, Color, Color, Color) {
    switch colors.count {
    case 0:
      return (.indigo, .blue, .purple, .teal)
    case 1:
      return (colors[0], colors[0], colors[0], colors[0])
    case 2:
      return (colors[0], colors[0], colors[1], colors[1])
    case 3:
      return (colors[0], colors[1], colors[2], colors[2])
    default:
      return (colors[0], colors[1], colors[2], colors[3])
    }
  }
}

// MARK: - Custom ShaderEffect & LayerEffect Specs

/// Declarative specification for `.shaderEffect(_:)`, evaluating a custom registered GPU/CPU
/// draw-phase shader (`EffectPhase.draw`) over a view's bounds.
public struct ShaderEffectSpec: Sendable, Equatable {
  public var shaderID: UInt32
  public var intensity: Float
  public var radius: Float
  public var speed: Float
  public var param0: Float
  public var param1: Float
  public var color0: Color
  public var color1: Color
  public var color2: Color
  public var color3: Color
  public var liveUniforms: LiveUniforms?
  public var uniforms: EffectUniforms?
  public var auxiliary0: ExternalTextureID?
  public var auxiliary1: ExternalTextureID?
  public var animated: Bool

  public init(
    shaderID: UInt32 = 0,
    intensity: Float = 1.0,
    radius: Float = 0.0,
    speed: Float = 1.0,
    param0: Float = 0.0,
    param1: Float = 0.0,
    color0: Color = .clear,
    color1: Color = .clear,
    color2: Color = .clear,
    color3: Color = .clear,
    liveUniforms: LiveUniforms? = nil,
    uniforms: EffectUniforms? = nil,
    auxiliary0: ExternalTextureID? = nil,
    auxiliary1: ExternalTextureID? = nil,
    animated: Bool = false
  ) {
    self.shaderID = shaderID
    self.intensity = intensity
    self.radius = radius
    self.speed = speed
    self.param0 = param0
    self.param1 = param1
    self.color0 = color0
    self.color1 = color1
    self.color2 = color2
    self.color3 = color3
    self.liveUniforms = liveUniforms
    self.uniforms = uniforms
    self.auxiliary0 = auxiliary0
    self.auxiliary1 = auxiliary1
    self.animated = animated
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.shaderID == rhs.shaderID
      && lhs.intensity == rhs.intensity
      && lhs.radius == rhs.radius
      && lhs.speed == rhs.speed
      && lhs.param0 == rhs.param0
      && lhs.param1 == rhs.param1
      && lhs.color0 == rhs.color0
      && lhs.color1 == rhs.color1
      && lhs.color2 == rhs.color2
      && lhs.color3 == rhs.color3
      && lhs.liveUniforms === rhs.liveUniforms
      && lhs.uniforms === rhs.uniforms
      && lhs.auxiliary0 == rhs.auxiliary0
      && lhs.auxiliary1 == rhs.auxiliary1
      && lhs.animated == rhs.animated
  }
}

/// Declarative specification for `.layerEffect(_:)`, evaluating a custom registered GPU/CPU
/// backdrop-sampling shader (`EffectPhase.backdrop`) with optional dual-filter preblur.
public struct LayerEffectSpec: Sendable, Equatable {
  public var shaderID: UInt32
  public var intensity: Float
  public var blurRadius: Float
  public var speed: Float
  public var param0: Float
  public var param1: Float
  public var color0: Color
  public var color1: Color
  public var color2: Color
  public var color3: Color
  public var liveUniforms: LiveUniforms?
  public var uniforms: EffectUniforms?
  public var auxiliary0: ExternalTextureID?
  public var auxiliary1: ExternalTextureID?
  public var animated: Bool

  public init(
    shaderID: UInt32 = 0,
    intensity: Float = 1.0,
    blurRadius: Float = 0.0,
    speed: Float = 1.0,
    param0: Float = 0.0,
    param1: Float = 0.0,
    color0: Color = .clear,
    color1: Color = .clear,
    color2: Color = .clear,
    color3: Color = .clear,
    liveUniforms: LiveUniforms? = nil,
    uniforms: EffectUniforms? = nil,
    auxiliary0: ExternalTextureID? = nil,
    auxiliary1: ExternalTextureID? = nil,
    animated: Bool = false
  ) {
    self.shaderID = shaderID
    self.intensity = intensity
    self.blurRadius = blurRadius
    self.speed = speed
    self.param0 = param0
    self.param1 = param1
    self.color0 = color0
    self.color1 = color1
    self.color2 = color2
    self.color3 = color3
    self.liveUniforms = liveUniforms
    self.uniforms = uniforms
    self.auxiliary0 = auxiliary0
    self.auxiliary1 = auxiliary1
    self.animated = animated
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.shaderID == rhs.shaderID
      && lhs.intensity == rhs.intensity
      && lhs.blurRadius == rhs.blurRadius
      && lhs.speed == rhs.speed
      && lhs.param0 == rhs.param0
      && lhs.param1 == rhs.param1
      && lhs.color0 == rhs.color0
      && lhs.color1 == rhs.color1
      && lhs.color2 == rhs.color2
      && lhs.color3 == rhs.color3
      && lhs.liveUniforms === rhs.liveUniforms
      && lhs.uniforms === rhs.uniforms
      && lhs.auxiliary0 == rhs.auxiliary0
      && lhs.auxiliary1 == rhs.auxiliary1
      && lhs.animated == rhs.animated
  }
}

// MARK: - LiveWaveformView (Zero-Commit 120 Hz Audio Bars)

/// GPU fragment-rendered 16-bar rounded vertical pill waveform bound directly to `LiveBars` on
/// `@RenderActor` with zero `@AppActor` commits and zero vertex/instance churn at 120 Hz.
public struct LiveWaveformView: PrimitiveView, ViewLowerable, PaintedLeafView {
  public let bars: LiveBars
  public let color: Color
  public let secondaryColor: Color?
  public let barCount: Int
  public let gapRatio: Float
  public let bottomAligned: Bool
  internal let provenance: SourceProvenance

  public init(
    bars: LiveBars,
    color: Color,
    secondaryColor: Color? = nil,
    barCount: Int = 16,
    gapRatio: Float = 0.32,
    bottomAligned: Bool = false,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.bars = bars
    self.color = color
    self.secondaryColor = secondaryColor
    self.barCount = min(max(barCount, 1), LiveBars.capacity)
    self.gapRatio = gapRatio.isFinite ? min(max(gapRatio, 0.05), 0.8) : 0.32
    self.bottomAligned = bottomAligned
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = ShapeStyleViewHelper.flexibleBoxPatch(overlay: overlayPatch, session: session)
    if overlayPatch?.assigned.contains(.width) != true {
      base.layout.width = .points(Float(barCount) * 8.0)
      base.assigned.insert(.width)
    }
    if overlayPatch?.assigned.contains(.height) != true {
      base.layout.height = .points(32.0)
      base.assigned.insert(.height)
    }
    base.visual.effectSpec = NodeEffectSpec(
      kind: .audioBars,
      phase: .draw,
      style: UInt32(barCount),
      intensity: 1.0,
      radius: 0.0,
      param0: gapRatio,
      param1: bottomAligned ? 1.0 : 0.0,
      color0: color,
      color1: secondaryColor ?? color,
      liveBars: bars,
      animated: false
    )
    base.assigned.insert(.effectSpec)
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    return [
      session.makeLeafNode(path: nodePath, patch: merged, text: nil, provenance: provenance)
    ]
  }
}

// MARK: - Declarative View Effect Modifiers

extension View {
  /// Applies a GPU 2×2 `MeshGradient` fill effect behind this view's content.
  public func meshGradient(
    colors: [Color],
    speed: Float = 0.0,
    intensity: Float = 0.15
  ) -> StyledView {
    let spec = MeshGradient.makeSpec(colors: colors, speed: speed, intensity: intensity)
    return updatingStyle(barrierConflictsWith: .effectGroup) { patch in
      patch.visual.effectSpec = spec
      patch.assigned.insert(.effectSpec)
    }
  }

  /// Applies a signed-distance outer bloom glow (`.soft`, `.neon`, or `.aura`) around this view.
  public func glowEffect(
    color: Color,
    radius: Float = 16.0,
    intensity: Float = 1.0,
    style: GlowStyle = .soft,
    secondaryColor: Color = .clear
  ) -> StyledView {
    let spec = NodeEffectSpec(
      kind: .glow,
      phase: .draw,
      style: style.rawValue,
      intensity: intensity,
      radius: radius,
      color0: color,
      color1: secondaryColor,
      animated: style == .aura
    )
    return updatingStyle(barrierConflictsWith: .effectGroup) { patch in
      patch.visual.effectSpec = spec
      patch.assigned.insert(.effectSpec)
    }
  }

  /// Applies an animated `.radar`, `.breathe`, or `.ripple` pulse emission around this view.
  public func pulseEffect(
    color: Color,
    radius: Float = 24.0,
    speed: Float = 1.0,
    intensity: Float = 1.0,
    style: PulseStyle = .radar
  ) -> StyledView {
    let spec = NodeEffectSpec(
      kind: .pulse,
      phase: .draw,
      style: style.rawValue,
      intensity: intensity,
      radius: radius,
      speed: speed,
      color0: color,
      animated: true
    )
    return updatingStyle(barrierConflictsWith: .effectGroup) { patch in
      patch.visual.effectSpec = spec
      patch.assigned.insert(.effectSpec)
    }
  }

  /// Applies an angled traveling specular shimmer sweep over this view.
  public func shimmerEffect(
    color: Color = .white,
    speed: Float = 1.0,
    angle: Float = 0.45,
    intensity: Float = 0.65,
    bandWidth: Float = 0.28
  ) -> StyledView {
    let spec = NodeEffectSpec(
      kind: .shimmer,
      phase: .draw,
      intensity: intensity,
      radius: bandWidth,
      speed: speed,
      param1: angle,
      color0: color,
      animated: true
    )
    return updatingStyle(barrierConflictsWith: .effectGroup) { patch in
      patch.visual.effectSpec = spec
      patch.assigned.insert(.effectSpec)
    }
  }

  /// Applies a deterministic hash film-grain texture overlay over this view.
  public func grainEffect(
    intensity: Float = 0.08,
    color: Color = .white
  ) -> StyledView {
    let spec = NodeEffectSpec(
      kind: .grain,
      phase: .draw,
      intensity: intensity,
      color0: color,
      animated: false
    )
    return updatingStyle(barrierConflictsWith: .effectGroup) { patch in
      patch.visual.effectSpec = spec
      patch.assigned.insert(.effectSpec)
    }
  }

  /// Attaches a custom draw-phase GPU/CPU shader effect registered with `EffectRegistry`.
  public func shaderEffect(_ spec: ShaderEffectSpec) -> StyledView {
    let nodeSpec = NodeEffectSpec(
      kind: .custom,
      phase: .draw,
      customShaderID: spec.shaderID,
      intensity: spec.intensity,
      radius: spec.radius,
      speed: spec.speed,
      param0: spec.param0,
      param1: spec.param1,
      color0: spec.color0,
      color1: spec.color1,
      color2: spec.color2,
      color3: spec.color3,
      liveUniforms: spec.liveUniforms,
      uniforms: spec.uniforms,
      auxiliary0: spec.auxiliary0,
      auxiliary1: spec.auxiliary1,
      animated: spec.animated
    )
    return updatingStyle(barrierConflictsWith: .effectGroup) { patch in
      patch.visual.effectSpec = nodeSpec
      patch.assigned.insert(.effectSpec)
    }
  }

  /// Attaches a custom backdrop-sampling GPU/CPU layer effect registered with `EffectRegistry`.
  public func layerEffect(_ spec: LayerEffectSpec) -> StyledView {
    let nodeSpec = NodeEffectSpec(
      kind: .custom,
      phase: .backdrop,
      customShaderID: spec.shaderID,
      intensity: spec.intensity,
      radius: spec.blurRadius,
      speed: spec.speed,
      param0: spec.param0,
      param1: spec.param1,
      color0: spec.color0,
      color1: spec.color1,
      color2: spec.color2,
      color3: spec.color3,
      liveUniforms: spec.liveUniforms,
      uniforms: spec.uniforms,
      auxiliary0: spec.auxiliary0,
      auxiliary1: spec.auxiliary1,
      animated: spec.animated
    )
    return updatingStyle(barrierConflictsWith: .effectGroup) { patch in
      patch.visual.effectSpec = nodeSpec
      patch.assigned.insert(.effectSpec)
    }
  }
}
