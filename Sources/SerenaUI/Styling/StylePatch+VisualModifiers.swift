public import SerenaCore
public import SerenaHostSPI
private import SerenaLayout
public import SerenaRender
public import SerenaRuntime

extension View {
  // MARK: - Visuals

  /// Paints `style` (color, semantic token, or gradient) behind this view's bounds.
  public func background<S: ShapeStyle>(_ style: S) -> StyledView {
    let wrapped = AnyShapeStyle(style)
    let conflicts = StylePatchFields.paintGroup
      .union(.shapeClipGroup)
      .union(.effectGroup)
      .union(.offsetGroup)
      .union(.transformGroup)
    let paintedBarrier = StyledView.isUnwrappedPaintedLeaf(self)
    return updatingStyle(barrierConflictsWith: conflicts, forceBarrier: paintedBarrier) { patch in
      patch.backgroundStyle = wrapped
      patch.assigned.insert(.backgroundStyle)
    }
  }

  public func gradient(_ gradient: NodeGradient) -> StyledView {
    let conflicts = StylePatchFields.paintGroup
      .union(.shapeClipGroup)
      .union(.effectGroup)
      .union(.offsetGroup)
      .union(.transformGroup)
    let paintedBarrier = StyledView.isUnwrappedPaintedLeaf(self)
    return updatingStyle(barrierConflictsWith: conflicts, forceBarrier: paintedBarrier) { patch in
      patch.visual.gradient = gradient
      patch.assigned.insert(.gradient)
    }
  }

  public func cornerRadius(_ radius: Float) -> StyledView {
    updatingStyle(
      barrierConflictsWith: StylePatchFields([.cornerRadii])
        .union(.offsetGroup)
        .union(.transformGroup)
    ) { patch in
      patch.visual.cornerRadius = radius
      patch.assigned.insert(.cornerRadii)
    }
  }

  public func cornerRadii(_ radii: SIMD4<Float>) -> StyledView {
    updatingStyle(
      barrierConflictsWith: StylePatchFields([.cornerRadii])
        .union(.offsetGroup)
        .union(.transformGroup)
    ) { patch in
      patch.visual.cornerRadii = radii
      patch.assigned.insert(.cornerRadii)
    }
  }

  public func squircleRadius(_ radius: Float) -> StyledView {
    let magnitude = radius.isFinite ? abs(radius) : 0
    return cornerRadius(-magnitude)
  }

  public func border(_ color: Color, width: Float = 1.0) -> StyledView {
    let safeWidth = width.isFinite ? max(width, 0) : 0
    let conflicts = StylePatchFields.borderGroup
      .union(.effectGroup)
      .union(.offsetGroup)
    return updatingStyle(barrierConflictsWith: conflicts) { patch in
      patch.visual.borderColor = color
      patch.visual.borderWidth = safeWidth
      patch.layout.border = .all(safeWidth)
      patch.assigned.formUnion([.border, .borderLayout])
    }
  }

  /// Shadows the alpha of paths and isolated layers. Rounded boxes use an analytic shadow.
  public func shadow(
    color: Color = Color.black.opacity(0.33),
    radius: Float,
    x: Float = 0,
    y: Float = 0
  ) -> StyledView {
    let conflicts = StylePatchFields([.shadow, .clipToBounds]).union(.offsetGroup)
    return updatingStyle(barrierConflictsWith: conflicts) { patch in
      patch.visual.shadowColor = color
      patch.visual.shadowSigma = radius.isFinite ? max(radius, 0) : 0
      patch.visual.shadowOffset = SIMD2(x.isFinite ? x : 0, y.isFinite ? y : 0)
      patch.assigned.insert(.shadow)
    }
  }

  public func elevation(_ token: ElevationToken) -> StyledView {
    shadow(color: token.color, radius: token.sigma, x: token.offset.x, y: token.offset.y)
  }

  public func backdropBlur(_ sigma: Float) -> StyledView {
    let conflicts = StylePatchFields([.backdropBlur]).union(.offsetGroup)
    return updatingStyle(barrierConflictsWith: conflicts) { patch in
      patch.visual.backdropBlurSigma = sigma.isFinite ? max(sigma, 0) : 0
      patch.assigned.insert(.backdropBlur)
    }
  }

  /// Applies a Gaussian layer blur of `radius` logical points to this view.
  public func blur(radius: Float) -> StyledView {
    let conflicts = StylePatchFields([.layerBlur, .shadow]).union(.offsetGroup)
    return updatingStyle(barrierConflictsWith: conflicts) { patch in
      patch.visual.layerBlurSigma = radius.isFinite ? max(radius, 0) : 0
      patch.assigned.insert(.layerBlur)
    }
  }

  public func opacity(_ value: Float) -> StyledView {
    let conflicts = StylePatchFields.opacityGroup.union(.offsetGroup)
    return updatingStyle(barrierConflictsWith: conflicts) { patch in
      patch.visual.opacity = value.isFinite ? min(max(value, 0), 1) : 1
      patch.assigned.insert(.opacity)
    }
  }

  public func clipToBounds(_ clip: Bool = true) -> StyledView {
    let conflicts = StylePatchFields([.clipToBounds, .shadow]).union(.offsetGroup)
    return updatingStyle(barrierConflictsWith: conflicts) { patch in
      patch.visual.clipToBounds = clip
      patch.assigned.insert(.clipToBounds)
    }
  }

  /// Configures soft-edge GPU alpha clip fade widths `[top, right, bottom, left]` in logical
  /// points, automatically enabling `clipToBounds` when any edge is positive unless overridden.
  public func clipFade(_ edges: SIMD4<Float>) -> StyledView {
    let sanitized = SIMD4<Float>(
      edges.x.isFinite ? max(edges.x, 0) : 0,
      edges.y.isFinite ? max(edges.y, 0) : 0,
      edges.z.isFinite ? max(edges.z, 0) : 0,
      edges.w.isFinite ? max(edges.w, 0) : 0
    )
    let hasPositiveFade =
      sanitized.x > 0 || sanitized.y > 0 || sanitized.z > 0 || sanitized.w > 0
    let conflicts = StylePatchFields([.clipFade, .shadow]).union(.offsetGroup)
    return updatingStyle(barrierConflictsWith: conflicts) { patch in
      patch.visual.clipFade = sanitized
      patch.assigned.insert(.clipFade)
      if hasPositiveFade && !patch.assigned.contains(.clipToBounds) {
        patch.visual.clipToBounds = true
        patch.assigned.insert(.clipToBounds)
      }
    }
  }

  /// Configures soft-edge GPU alpha clip fade widths along individual edges in logical points.
  public func clipFade(
    top: Float = 0,
    right: Float = 0,
    bottom: Float = 0,
    left: Float = 0
  ) -> StyledView {
    clipFade(SIMD4(top, right, bottom, left))
  }

  /// Composites this view and its descendants into the enclosing layer.
  public func blendMode(_ mode: LayerBlendMode) -> StyledView {
    updatingStyle { patch in
      patch.visual.blendMode = mode
      patch.assigned.insert(.blendMode)
    }
  }

  /// Adds a signed offset in linear color space, preserving the source alpha.
  public func brightness(_ amount: Float) -> StyledView {
    updatingStyle { patch in
      patch.visual.brightness = amount
      patch.assigned.insert(.brightness)
    }
  }

  public func layerIsolation(_ isolated: Bool = true) -> StyledView {
    updatingStyle { patch in
      patch.visual.layerIsolation = isolated
      patch.assigned.insert(.layerIsolation)
    }
  }

  /// Sets sibling paint and hit-test priority (higher values paint and hit-test in front).
  public func zIndex(_ value: Float) -> StyledView {
    let sanitized: Float = (value.isFinite && value != 0.0) ? value : 0.0
    return updatingStyle { patch in
      patch.visual.zIndex = sanitized
      patch.assigned.insert(.zIndex)
    }
  }

  /// Configures GPU-accelerated `@RenderActor` sticky header pinning inside a scroll container.
  public func stickyPin(_ spec: StickyPinSpec?) -> StyledView {
    updatingStyle { patch in
      patch.visual.stickyPin = spec
      patch.assigned.insert(.stickyPin)
    }
  }

  /// Attaches custom 2D GPU canvas primitives directly onto this view's `NodeVisual`.
  public func canvasPrimitives(_ primitives: [CanvasPrimitive]) -> StyledView {
    updatingStyle { patch in
      patch.visual.canvasPrimitives = primitives
      patch.assigned.insert(.canvasPrimitives)
    }
  }

  // MARK: - Offset, Hit Testing, & Visibility

  /// Translates painted and hit-tested output by `(x, y)` points without altering layout bounds.
  public func offset(x: Float = 0, y: Float = 0) -> StyledView {
    offset(SIMD2(x, y))
  }

  /// Translates painted and hit-tested output by `offset` points without altering layout bounds.
  public func offset(_ offset: SIMD2<Float>) -> StyledView {
    let sanitized = SIMD2<Float>(
      offset.x.isFinite ? offset.x : 0,
      offset.y.isFinite ? offset.y : 0
    )
    let conflicts = StylePatchFields.offsetGroup.union(.transformGroup)
    return updatingStyle(barrierConflictsWith: conflicts) { patch in
      patch.visual.offset = sanitized
      patch.assigned.insert(.offset)
    }
  }

  /// Controls whether this view and its descendants participate in pointer hit testing.
  public func allowsHitTesting(_ enabled: Bool) -> StyledView {
    updatingStyle { patch in
      patch.visual.allowsHitTesting = enabled
      patch.assigned.insert(.allowsHitTesting)
    }
  }

  /// Defines the hit-testing shape of this view so transparent regions accept pointer hits.
  public func contentShape<S: Shape>(_ shape: S) -> StyledView {
    _ = shape
    return updatingStyle { patch in
      patch.visual.contentShapeRect = true
      patch.assigned.insert(.contentShapeRect)
    }
  }

  /// Hides this view visually and from accessibility while preserving its laid-out space.
  public func hidden() -> StyledView {
    updatingStyle { patch in
      patch.visual.isVisuallyHidden = true
      patch.accessibilityHidden = true
      patch.assigned.formUnion([.isVisuallyHidden, .accessibilityHidden])
    }
  }

  /// Collapses this view out of layout (`display: .none`) and accessibility.
  package func collapsed(_ isCollapsed: Bool = true) -> StyledView {
    updatingStyle { patch in
      patch.collapsed = isCollapsed
      patch.assigned.insert(.collapsed)
    }
  }

  /// Overrides the OS mouse cursor shown while hovering over this view.
  public func cursor(_ style: CursorStyle?) -> StyledView {
    updatingStyle { patch in
      patch.cursorStyle = style
      patch.assigned.insert(.cursorStyle)
    }
  }

  /// Overrides the OS pointer cursor style shown while hovering over this view.
  public func pointerStyle(_ style: CursorStyle?) -> StyledView {
    cursor(style)
  }

  /// Suppresses or re-enables the default outset keyboard focus ring on this view and its subtree.
  public func focusEffectDisabled(_ disabled: Bool = true) -> StyledView {
    updatingStyle { patch in
      patch.focusEffectDisabled = disabled
      patch.assigned.insert(.focusEffectDisabled)
    }
  }
}
