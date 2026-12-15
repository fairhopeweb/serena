private import SerenaA11y
public import SerenaCore
private import SerenaLayout
private import SerenaRender
internal import SerenaRuntime

// MARK: - Material

/// Translucent GPU backdrop-blurred material style adapting automatically to `colorScheme`.
@frozen
public enum Material:
  UInt8, BitwiseCopyable, Sendable, Equatable, Hashable, CaseIterable, ShapeStyle, PrimitiveView,
  ViewLowerable, PaintedLeafView
{
  case ultraThin = 0
  case thin = 1
  case regular = 2
  case thick = 3
  case ultraThick = 4

  @AppActor
  public func resolve(in environment: EnvironmentValues) -> ResolvedShapeStyle {
    let style = materialStyle(isDark: environment.colorScheme == .dark)
    if environment.reduceTransparency {
      return .color(style.primaryColor.opaque(over: environment.theme.palette.surface))
    }
    return style
  }

  private func materialStyle(isDark: Bool) -> ResolvedShapeStyle {
    switch self {
    case .ultraThin:
      let tint: Color =
        isDark
        ? .srgb(red: 0.14, green: 0.15, blue: 0.18, alpha: 0.42)
        : .srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.42)
      return .material(tint: tint, blurSigma: 8)
    case .thin:
      let tint: Color =
        isDark
        ? .srgb(red: 0.13, green: 0.14, blue: 0.17, alpha: 0.56)
        : .srgb(red: 0.99, green: 0.99, blue: 1.0, alpha: 0.56)
      return .material(tint: tint, blurSigma: 12)
    case .regular:
      let tint: Color =
        isDark
        ? .srgb(red: 0.12, green: 0.13, blue: 0.16, alpha: 0.70)
        : .srgb(red: 0.98, green: 0.98, blue: 0.99, alpha: 0.70)
      return .material(tint: tint, blurSigma: 18)
    case .thick:
      let tint: Color =
        isDark
        ? .srgb(red: 0.11, green: 0.12, blue: 0.15, alpha: 0.82)
        : .srgb(red: 0.97, green: 0.97, blue: 0.99, alpha: 0.82)
      return .material(tint: tint, blurSigma: 24)
    case .ultraThick:
      let tint: Color =
        isDark
        ? .srgb(red: 0.10, green: 0.11, blue: 0.14, alpha: 0.90)
        : .srgb(red: 0.96, green: 0.96, blue: 0.98, alpha: 0.90)
      return .material(tint: tint, blurSigma: 32)
    }
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = ShapeStyleViewHelper.flexibleBoxPatch(overlay: overlayPatch, session: session)
    let style = resolve(in: session.environment)
    base.visual.background = style.primaryColor
    base.assigned.insert(.background)
    if case .material(_, let blurSigma) = style {
      base.visual.backdropBlurSigma = blurSigma
      base.assigned.insert(.backdropBlur)
    }
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    return [
      session.makeLeafNode(
        path: nodePath,
        patch: merged,
        text: nil,
        provenance: SourceProvenance()
      )
    ]
  }
}

extension ShapeStyle where Self == Material {
  public static var ultraThinMaterial: Material { .ultraThin }
  public static var thinMaterial: Material { .thin }
  public static var regularMaterial: Material { .regular }
  public static var thickMaterial: Material { .thick }
  public static var ultraThickMaterial: Material { .ultraThick }
}

// MARK: - Glass & GlassEffectContainer

/// Liquid glass surface appearance specification applied via `.glassEffect(_:in:)`.
@frozen
public struct Glass: BitwiseCopyable, Sendable, Equatable, Hashable {
  @frozen
  public enum Variant: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
    case regular = 0
    case clear = 1
    case identity = 2
  }

  public var variant: Variant
  public var tintColor: Color?
  public var isInteractive: Bool

  @inlinable
  public init(variant: Variant = .regular, tintColor: Color? = nil, isInteractive: Bool = false) {
    self.variant = variant
    self.tintColor = tintColor
    self.isInteractive = isInteractive
  }

  public static let regular = Self(variant: .regular)
  public static let clear = Self(variant: .clear)
  public static let identity = Self(variant: .identity)

  /// Returns a glass configuration tinted with `color`.
  public func tint(_ color: Color?) -> Self {
    var copy = self
    copy.tintColor = color
    return copy
  }

  /// Marks this glass surface interactive for hover/press highlight feedback.
  public func interactive(_ isEnabled: Bool = true) -> Self {
    var copy = self
    copy.isInteractive = isEnabled
    return copy
  }
}

private struct GlassContainerSpacingKey: EnvironmentKey {
  static let defaultValue: Float? = nil
}

private struct GlassContainerIDKey: EnvironmentKey {
  static let defaultValue: NodeID? = nil
}

extension EnvironmentValues {
  internal var glassContainerSpacing: Float? {
    get { self[GlassContainerSpacingKey.self] }
    set { self[GlassContainerSpacingKey.self] = newValue }
  }

  internal var glassContainerID: NodeID? {
    get { self[GlassContainerIDKey.self] }
    set { self[GlassContainerIDKey.self] = newValue }
  }
}

/// Groups up to eight compatible sibling `.glassEffect` surfaces into one smooth union.
public struct GlassEffectContainer<Content: View>: PrimitiveView, ViewLowerable {
  internal let spacing: Float?
  internal let provenance: SourceProvenance
  internal let content: Content

  public init(
    spacing: Float? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.spacing = spacing.flatMap { $0.isFinite ? max($0, 0) : nil }
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = .column
    if let spacing {
      base.layout.rowGap = spacing
      base.layout.columnGap = spacing
    }
    base.role = .group
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    var scopedEnv = session.environment
    let gapValue = spacing ?? 12
    let containerID = nodePath.nodeID
    var shadowed = scopedEnv.setTrackingKeys(\.glassContainerSpacing, to: gapValue)
    shadowed.append(contentsOf: scopedEnv.setTrackingKeys(\.glassContainerID, to: containerID))
    let children = session.withScopedEnvironment(
      scopedEnv,
      shadowedKeys: shadowed,
      apply: {
        $0.glassContainerSpacing = gapValue
        $0.glassContainerID = containerID
      },
      body: { session in
        session.withContainerDepth { session in
          session.lowerView(content, path: nodePath.child(0), overlayPatch: nil)
        }
      }
    )
    return [
      session.makeContainerNode(
        path: nodePath,
        patch: merged,
        provenance: provenance,
        children: children
      )
    ]
  }
}

/// View wrapper applying GPU backdrop blur, continuous squircle corners, and specular hairline
/// border chrome for `.glassEffect(_:in:)`.
internal struct GlassEffectView<Content: View, ClipShape: Shape>: PrimitiveView, ViewLowerable {
  let content: Content
  let glass: Glass
  let shape: ClipShape
  let border: Bool
  let shadow: Bool
  let provenance: SourceProvenance

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    if glass.variant == .identity {
      return session.lowerView(content, path: path, overlayPatch: overlayPatch)
    }
    let isDark = session.environment.colorScheme == .dark
    let containerID = session.environment.glassContainerID
    let containerSpacing = session.environment.glassContainerSpacing ?? 0.0
    var base = makeGlassPatch(
      isDark: isDark,
      containerID: containerID,
      containerSpacing: containerSpacing
    )
    if session.environment.reduceTransparency {
      let tint = glass.tintColor ?? base.visual.background
      base.visual.background = tint.opaque(over: session.environment.theme.palette.surface)
      base.visual.backdropBlurSigma = 0
      base.visual.effectSpec = nil
      base.visual.shadowSigma = 0
      base.visual.shadowColor = .clear
    }
    var merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    let resolvedSize = ShapeLayoutHelper.resolveSize(
      merged: merged,
      nodeID: nodePath.nodeID,
      session: session
    )
    applyGlassShape(size: resolvedSize.size, to: &merged)
    let children = session.withContainerDepth { session in
      session.lowerView(content, path: nodePath.child(0), overlayPatch: nil)
    }
    var node = session.makeContainerNode(
      path: nodePath,
      patch: merged,
      provenance: provenance,
      children: children
    )
    if let reported = resolvedSize.reportedRect, requiresMeasuredSize {
      node.geometryReaderReport = GeometryReaderReport(
        reportedRect: reported,
        coordinateSpaces: []
      )
    }
    return [node]
  }

  private func makeGlassPatch(
    isDark: Bool,
    containerID: NodeID?,
    containerSpacing: Float
  ) -> StylePatch {
    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = .column
    base.layout.alignItems = .stretch
    base.role = .group
    let blurSigma: Float = glass.variant == .clear ? 10.0 : 18.0
    let bg = resolvedBackground(isDark: isDark)
    base.visual.backdropBlurSigma = blurSigma
    base.visual.background = bg
    if border {
      base.visual.borderColor =
        isDark
        ? .srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: glass.isInteractive ? 0.30 : 0.22)
        : .srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: glass.isInteractive ? 0.68 : 0.55)
      base.visual.borderWidth = 1.0
      base.layout.border = .all(1.0)
    }
    if shadow {
      base.visual.shadowColor = .srgb(red: 0, green: 0, blue: 0, alpha: isDark ? 0.28 : 0.10)
      base.visual.shadowSigma = 8.0
      base.visual.shadowOffset = SIMD2(0, 2)
    }
    base.visual.clipToBounds = true
    let glassStyle: GlassVisualStyle =
      if glass.variant == .clear {
        .clear
      } else if glass.tintColor != nil {
        .tinted
      } else {
        .regular
      }
    let rimColor: Color =
      isDark
      ? .srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: glass.isInteractive ? 0.95 : 0.72)
      : .srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: glass.isInteractive ? 1.0 : 0.85)
    base.visual.effectSpec = NodeEffectSpec(
      kind: .liquidGlass,
      phase: .backdrop,
      style: glassStyle.rawValue,
      intensity: 1.0,
      radius: blurSigma,
      param0: 14.0,
      color0: bg,
      color1: border ? rimColor : .clear,
      glassContainerID: containerID,
      glassContainerSpacing: containerSpacing,
      isInteractiveGlass: glass.isInteractive,
      animated: false
    )
    return base
  }

  private var requiresMeasuredSize: Bool {
    if let rect = shape as? Rectangle, rect.insetAmount == 0 { return false }
    if let rounded = shape as? RoundedRectangle, rounded.insetAmount == 0 { return false }
    return true
  }

  private func resolvedBackground(isDark: Bool) -> Color {
    let baseAlpha: Float = glass.variant == .clear ? 0.18 : 0.36
    if let tint = glass.tintColor {
      let targetAlpha = min(max(tint.alpha * (glass.variant == .clear ? 0.28 : 0.42), 0.08), 0.72)
      return tint.scaledOpacity(by: tint.alpha > 1e-4 ? (targetAlpha / tint.alpha) : 0)
    }
    return isDark
      ? .srgb(red: 0.16, green: 0.18, blue: 0.22, alpha: baseAlpha)
      : .srgb(red: 1.0, green: 1.0, blue: 1.0, alpha: baseAlpha)
  }

  private func applyGlassShape(size: SIMD2<Float>, to patch: inout StylePatch) {
    if let rect = shape as? Rectangle, rect.insetAmount == 0 {
      patch.visual.cornerRadii = .zero
      return
    }
    if let rounded = shape as? RoundedRectangle, rounded.insetAmount == 0 {
      let radii = rounded.cornerRadii
      patch.visual.cornerRadii = SIMD4(-radii.x, -radii.y, -radii.z, -radii.w)
      return
    }
    if let capsule = shape as? Capsule, capsule.insetAmount == 0 {
      let halfMin = min(size.x, size.y) * 0.5
      let r = halfMin > 0 ? halfMin : 16.0
      patch.visual.cornerRadii = SIMD4(repeating: -r)
      return
    }
    let primitives = shape.canvasPrimitives(
      in: size,
      fill: .white,
      stroke: .clear,
      lineWidth: 0
    )
    if !primitives.isEmpty {
      patch.visual.clipShapePrimitives = primitives
    }
  }
}

extension View {
  /// Applies a GPU-accelerated liquid glass surface behind and around this view in a capsule shape.
  public func glassEffect(
    _ glass: Glass = .regular,
    border: Bool = true,
    shadow: Bool = true,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    GlassEffectView(
      content: self,
      glass: glass,
      shape: Capsule(), border: border, shadow: shadow,
      provenance: SourceProvenance(fileID: fileID, line: line, column: column)
    )
  }

  /// Applies a GPU-accelerated liquid glass surface behind and around this view clipped to `shape`.
  public func glassEffect<S: Shape>(
    _ glass: Glass = .regular,
    in shape: S,
    border: Bool = true,
    shadow: Bool = true,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    GlassEffectView(
      content: self,
      glass: glass,
      shape: shape, border: border, shadow: shadow,
      provenance: SourceProvenance(fileID: fileID, line: line, column: column)
    )
  }
}
