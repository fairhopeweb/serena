public import SerenaA11y
public import SerenaCore
public import SerenaHost
public import SerenaLayout
public import SerenaMotion
public import SerenaRuntime
public import SerenaText

extension View {
  /// Applies a batch mutation to the view's single flat `StylePatch` without nesting generic types.
  package func updatingStyle(_ mutate: (inout StylePatch) -> Void) -> StyledView {
    if var existing = self as? StyledView {
      mutate(&existing.stylePatch)
      return existing
    }
    var styled = StyledView(self)
    mutate(&styled.stylePatch)
    return styled
  }

  // MARK: - Layout

  /// Configures explicit point sizing bounds on the flat `StylePatch`.
  public func frame(
    width: Float? = nil,
    height: Float? = nil,
    minWidth: Float? = nil,
    minHeight: Float? = nil,
    maxWidth: Float? = nil,
    maxHeight: Float? = nil
  ) -> StyledView {
    updatingStyle { patch in
      if let width {
        patch.layout.width = .points(width)
        patch.assigned.insert(.width)
      }
      if let height {
        patch.layout.height = .points(height)
        patch.assigned.insert(.height)
      }
      if let minWidth {
        patch.layout.minWidth = .points(minWidth)
        patch.assigned.insert(.minWidth)
      }
      if let minHeight {
        patch.layout.minHeight = .points(minHeight)
        patch.assigned.insert(.minHeight)
      }
      if let maxWidth {
        patch.layout.maxWidth = .points(maxWidth)
        patch.assigned.insert(.maxWidth)
      }
      if let maxHeight {
        patch.layout.maxHeight = .points(maxHeight)
        patch.assigned.insert(.maxHeight)
      }
    }
  }

  /// Configures explicit `Dimension` sizing bounds (`.auto`, `.points`, `.percent`).
  public func frame(
    width: Dimension? = nil,
    height: Dimension? = nil,
    minWidth: Dimension? = nil,
    minHeight: Dimension? = nil,
    maxWidth: Dimension? = nil,
    maxHeight: Dimension? = nil
  ) -> StyledView {
    updatingStyle { patch in
      if let width {
        patch.layout.width = width
        patch.assigned.insert(.width)
      }
      if let height {
        patch.layout.height = height
        patch.assigned.insert(.height)
      }
      if let minWidth {
        patch.layout.minWidth = minWidth
        patch.assigned.insert(.minWidth)
      }
      if let minHeight {
        patch.layout.minHeight = minHeight
        patch.assigned.insert(.minHeight)
      }
      if let maxWidth {
        patch.layout.maxWidth = maxWidth
        patch.assigned.insert(.maxWidth)
      }
      if let maxHeight {
        patch.layout.maxHeight = maxHeight
        patch.assigned.insert(.maxHeight)
      }
    }
  }

  public func padding(_ edges: EdgeInsets) -> StyledView {
    updatingStyle { patch in
      patch.layout.padding = edges
      patch.assigned.insert(.padding)
    }
  }

  public func padding(_ all: Float) -> StyledView {
    padding(.all(all))
  }

  public func padding(horizontal: Float = 0, vertical: Float = 0) -> StyledView {
    padding(EdgeInsets(top: vertical, right: horizontal, bottom: vertical, left: horizontal))
  }

  public func padding(
    top: Float = 0,
    right: Float = 0,
    bottom: Float = 0,
    left: Float = 0
  ) -> StyledView {
    padding(EdgeInsets(top: top, right: right, bottom: bottom, left: left))
  }

  public func margin(_ edges: EdgeInsets) -> StyledView {
    updatingStyle { patch in
      patch.layout.margin = edges
      patch.assigned.insert(.margin)
    }
  }

  public func margin(_ all: Float) -> StyledView {
    margin(.all(all))
  }

  public func flexGrow(_ value: Float) -> StyledView {
    updatingStyle { patch in
      patch.layout.flexGrow = value
      patch.assigned.insert(.flexGrow)
    }
  }

  public func flexShrink(_ value: Float) -> StyledView {
    updatingStyle { patch in
      patch.layout.flexShrink = value
      patch.assigned.insert(.flexShrink)
    }
  }

  public func alignSelf(_ alignment: AlignItems?) -> StyledView {
    updatingStyle { patch in
      patch.layout.alignSelf = alignment
      patch.assigned.insert(.alignSelf)
    }
  }

  public func position(
    _ type: PositionType,
    insets: PositionInsets = .none
  ) -> StyledView {
    updatingStyle { patch in
      patch.layout.position = type
      patch.layout.insets = insets
      patch.assigned.formUnion([.position, .insets])
    }
  }

  public func aspectRatio(_ ratio: Float?) -> StyledView {
    updatingStyle { patch in
      patch.layout.aspectRatio = ratio
      patch.assigned.insert(.aspectRatio)
    }
  }

  public func gridSpan(columns: UInt16 = 1, rows: UInt16 = 1) -> StyledView {
    updatingStyle { patch in
      patch.layout.gridColumnSpan = max(1, columns)
      patch.layout.gridRowSpan = max(1, rows)
      patch.assigned.insert(.gridSpan)
    }
  }

  // MARK: - Visuals

  public func fill(_ color: Color) -> StyledView {
    updatingStyle { patch in
      patch.visual.background = color
      patch.assigned.insert(.background)
    }
  }

  public func gradient(_ gradient: NodeGradient) -> StyledView {
    updatingStyle { patch in
      patch.visual.gradient = gradient
      patch.assigned.insert(.gradient)
    }
  }

  public func cornerRadius(_ radius: Float) -> StyledView {
    updatingStyle { patch in
      patch.visual.cornerRadius = radius
      patch.assigned.insert(.cornerRadii)
    }
  }

  public func cornerRadii(_ radii: SIMD4<Float>) -> StyledView {
    updatingStyle { patch in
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
    return updatingStyle { patch in
      patch.visual.borderColor = color
      patch.visual.borderWidth = safeWidth
      patch.layout.border = .all(safeWidth)
      patch.assigned.formUnion([.border, .borderLayout])
    }
  }

  public func shadow(
    color: Color,
    sigma: Float,
    offset: SIMD2<Float> = .zero
  ) -> StyledView {
    updatingStyle { patch in
      patch.visual.shadowColor = color
      patch.visual.shadowSigma = sigma.isFinite ? max(sigma, 0) : 0
      patch.visual.shadowOffset = offset
      patch.assigned.insert(.shadow)
    }
  }

  public func elevation(_ token: ElevationToken) -> StyledView {
    shadow(color: token.color, sigma: token.sigma, offset: token.offset)
  }

  public func backdropBlur(_ sigma: Float) -> StyledView {
    updatingStyle { patch in
      patch.visual.backdropBlurSigma = sigma.isFinite ? max(sigma, 0) : 0
      patch.assigned.insert(.backdropBlur)
    }
  }

  public func layerBlur(_ sigma: Float) -> StyledView {
    updatingStyle { patch in
      patch.visual.layerBlurSigma = sigma.isFinite ? max(sigma, 0) : 0
      patch.assigned.insert(.layerBlur)
    }
  }

  public func opacity(_ value: Float) -> StyledView {
    updatingStyle { patch in
      patch.visual.opacity = value.isFinite ? min(max(value, 0), 1) : 1
      patch.assigned.insert(.opacity)
    }
  }

  public func clipToBounds(_ clip: Bool = true) -> StyledView {
    updatingStyle { patch in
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
    return updatingStyle { patch in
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
}

extension View {
  // MARK: - Motion & Live 120 Hz Bindings

  public func motion(_ curve: MotionCurve) -> StyledView {
    updatingStyle { patch in
      patch.motion = curve
      patch.assigned.insert(.motion)
    }
  }

  public func motion(_ spring: Spring) -> StyledView {
    motion(.spring(spring))
  }

  public func transition(_ transition: Transition) -> StyledView {
    updatingStyle { patch in
      patch.transition = transition
      patch.assigned.insert(.transition)
    }
  }

  public func liveOffset(_ live: Live<SIMD2<Float>>) -> StyledView {
    updatingStyle { patch in
      patch.visual.liveOffset = live
      patch.assigned.insert(.liveOffset)
    }
  }

  public func liveColor(_ live: Live<Color>) -> StyledView {
    updatingStyle { patch in
      patch.visual.liveBackground = live
      patch.assigned.insert(.liveBackground)
    }
  }

  public func liveOpacity(_ live: Live<Float>) -> StyledView {
    updatingStyle { patch in
      patch.visual.liveOpacity = live
      patch.assigned.insert(.liveOpacity)
    }
  }

  // MARK: - Typography Overrides

  public func foregroundColor(_ color: Color) -> StyledView {
    updatingStyle { patch in
      patch.textColor = color
      patch.assigned.insert(.textColor)
    }
  }

  public func fontSize(_ size: Float) -> StyledView {
    updatingStyle { patch in
      patch.fontSize = size
      patch.assigned.insert(.fontSize)
    }
  }

  public func fontWeight(_ weight: FontWeight) -> StyledView {
    updatingStyle { patch in
      patch.fontWeight = weight
      patch.assigned.insert(.fontWeight)
    }
  }

  // MARK: - Semantics & Interaction

  public func id(_ id: String) -> StyledView {
    updatingStyle { patch in
      patch.id = id
      patch.assigned.insert(.id)
    }
  }

  public func role(_ role: SemanticRole) -> StyledView {
    updatingStyle { patch in
      patch.role = role
      patch.assigned.insert(.role)
    }
  }

  public func label(_ label: String) -> StyledView {
    updatingStyle { patch in
      patch.label = label
      patch.assigned.insert(.label)
    }
  }

  public func value(_ value: String) -> StyledView {
    updatingStyle { patch in
      patch.value = value
      patch.assigned.insert(.value)
    }
  }

  public func accessibilityDescription(_ description: String) -> StyledView {
    updatingStyle { patch in
      patch.accessibilityDescription = description
      patch.assigned.insert(.description)
    }
  }

  public func checked(_ isChecked: Bool) -> StyledView {
    updatingStyle { patch in
      patch.checked = isChecked
      patch.assigned.insert(.checked)
    }
  }

  public func disabled(_ isDisabled: Bool = true) -> StyledView {
    updatingStyle { patch in
      patch.disabled = isDisabled
      patch.assigned.insert(.disabled)
    }
  }

  public func focusable(_ isFocusable: Bool = true) -> StyledView {
    updatingStyle { patch in
      patch.focusable = isFocusable
      patch.assigned.insert(.focusable)
    }
  }

  public func modal(_ isModal: Bool = true) -> StyledView {
    updatingStyle { patch in
      patch.modal = isModal
      patch.assigned.insert(.modal)
    }
  }

  public func hidden(_ isHidden: Bool = true) -> StyledView {
    updatingStyle { patch in
      patch.hidden = isHidden
      patch.assigned.insert(.hidden)
    }
  }

  public func liveRegion(_ politeness: LiveRegionPoliteness) -> StyledView {
    updatingStyle { patch in
      patch.liveRegion = politeness
      patch.assigned.insert(.liveRegion)
    }
  }

  public func scrollEnabled(
    _ enabled: Bool = true,
    axisLock: ScrollAxisLock = .none
  ) -> StyledView {
    updatingStyle { patch in
      patch.scrollEnabled = enabled
      patch.scrollAxisLock = axisLock
      patch.assigned.insert(.scroll)
    }
  }

  public func onPress(_ action: @escaping @AppActor () -> Void) -> StyledView {
    updatingStyle { patch in
      patch.onPress = action
      patch.assigned.insert(.onPress)
    }
  }

  public func onHover(_ action: @escaping @AppActor (Bool) -> Void) -> StyledView {
    updatingStyle { patch in
      patch.onHover = action
      patch.assigned.insert(.onHover)
    }
  }

  public func onTextChange(_ action: @escaping @AppActor (String) -> Void) -> StyledView {
    updatingStyle { patch in
      patch.onTextChange = action
      patch.assigned.insert(.onTextChange)
    }
  }

  /// Captures pointer drag sequences from `.down` until `.up`/`.cancelled` with the node's rect.
  public func onPointerEvent(
    _ handler: @escaping @AppActor (PointerEvent, LayoutRect) -> Void
  ) -> StyledView {
    updatingStyle { patch in
      patch.onPointer = handler
      patch.assigned.insert(.onPointer)
    }
  }

  /// Registers a key-down handler invoked when this view or a focused descendant receives a key
  /// event; return `true` to consume the event.
  public func onKeyDown(_ handler: @escaping @AppActor (KeyEvent) -> Bool) -> StyledView {
    updatingStyle { patch in
      patch.onKeyDown = handler
      patch.assigned.insert(.onKeyDown)
    }
  }

  /// Registers semantic `.increment` and/or `.decrement` adjustment callbacks for controls such as
  /// `Slider` and `Stepper`.
  public func onSemanticAdjust(
    onIncrement: (@AppActor () -> Void)? = nil,
    onDecrement: (@AppActor () -> Void)? = nil
  ) -> StyledView {
    updatingStyle { patch in
      if let onIncrement {
        patch.onIncrement = onIncrement
        patch.assigned.insert(.onIncrement)
      }
      if let onDecrement {
        patch.onDecrement = onDecrement
        patch.assigned.insert(.onDecrement)
      }
    }
  }
}
