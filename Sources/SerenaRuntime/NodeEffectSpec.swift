public import SerenaCore
public import SerenaRender

/// Retained render-thread specification for `PrimitiveKind.effect` attached to `NodeVisual`.
public struct NodeEffectSpec: Sendable, Equatable {
  public var kind: EffectKind
  public var phase: EffectPhase
  public var style: UInt32
  public var customShaderID: UInt32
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
  public var liveBars: LiveBars?
  public var glassContainerID: NodeID?
  public var glassContainerSpacing: Float
  public var isInteractiveGlass: Bool
  public var animated: Bool

  public init(
    kind: EffectKind,
    phase: EffectPhase = .draw,
    style: UInt32 = 0,
    customShaderID: UInt32 = 0,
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
    liveBars: LiveBars? = nil,
    glassContainerID: NodeID? = nil,
    glassContainerSpacing: Float = 0.0,
    isInteractiveGlass: Bool = false,
    animated: Bool = false
  ) {
    self.kind = kind
    self.phase = phase
    self.style = style
    self.customShaderID = customShaderID
    self.intensity = intensity.isFinite ? max(intensity, 0.0) : 1.0
    self.radius = radius.isFinite ? max(radius, 0.0) : 0.0
    self.speed = speed.isFinite ? max(speed, 0.0) : 1.0
    self.param0 = param0.isFinite ? param0 : 0.0
    self.param1 = param1.isFinite ? param1 : 0.0
    self.color0 = color0
    self.color1 = color1
    self.color2 = color2
    self.color3 = color3
    self.liveUniforms = liveUniforms
    self.liveBars = liveBars
    self.glassContainerID = glassContainerID
    self.glassContainerSpacing =
      glassContainerSpacing.isFinite ? max(glassContainerSpacing, 0.0) : 0.0
    self.isInteractiveGlass = isInteractiveGlass
    self.animated = animated
  }

  /// Whether this effect draws behind the node's own background fill and children.
  public var drawsBeforeBackground: Bool {
    switch kind {
    case .glow, .pulse, .liquidGlass, .meshGradient, .audioBars:
      return true
    case .grain, .shimmer:
      return false
    case .custom:
      return phase == .backdrop
    }
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.kind == rhs.kind
      && lhs.phase == rhs.phase
      && lhs.style == rhs.style
      && lhs.customShaderID == rhs.customShaderID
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
      && lhs.liveBars === rhs.liveBars
      && lhs.glassContainerID == rhs.glassContainerID
      && lhs.glassContainerSpacing == rhs.glassContainerSpacing
      && lhs.isInteractiveGlass == rhs.isInteractiveGlass
      && lhs.animated == rhs.animated
  }
}
