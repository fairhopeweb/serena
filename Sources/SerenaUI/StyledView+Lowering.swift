private import SerenaA11y
internal import SerenaCore
private import SerenaLayout
internal import SerenaRuntime
internal import SerenaText

extension StyledView {
  internal struct BarrierFrame {
    let nodePath: StructuralPath
    let patch: StylePatch
    let provenance: SourceProvenance
    let parentAxis: Axis?
    let isRoot: Bool
    let hasFrameAlignment: Bool
  }

  internal struct DirectControlTextStyle {
    var foregroundStyle: AnyShapeStyle?
    var hasForegroundStyle: Bool = false
    var fontWeight: FontWeight?
    var hasFontWeight: Bool = false
  }

  internal struct ChainLoweringState {
    var allShadowedKeys: [EnvironmentKeyID] = []
    var didScopeEnv: Bool = false
    var barrierFrames: [BarrierFrame] = []
    var currentPath: StructuralPath
    var pendingOverlay: StylePatch?
    var directControlStyle = DirectControlTextStyle()
  }

  internal func unrollChain() -> (chain: [StyledView], cursor: any View) {
    var chain: [StyledView] = [self]
    var cursor: any View = wrapped
    while let inner = cursor as? StyledView {
      chain.append(inner)
      cursor = inner.wrapped
    }
    return (chain, cursor)
  }

  @AppActor
  internal func processChainItem(
    _ item: StyledView,
    isLast: Bool,
    cursor: any View,
    isDirectControl: Bool,
    state: inout ChainLoweringState,
    session: inout LoweringSession
  ) {
    let resolvedSelf = Self.resolveDynamicFields(of: item.stylePatch, in: session)
    let scopedPatch = session.wrapStylePatchCallbacks(
      resolvedSelf,
      with: session.environmentLayer
    )
    let effective = state.pendingOverlay.map { scopedPatch.merged(with: $0) } ?? scopedPatch
    let f = effective.assigned
    let disablesSubtree = f.contains(.disabled) && effective.disabled
    let hasTextEnv = !f.isDisjoint(with: .textEnvironmentGroup)
    let hasCornerEnv =
      f.contains(.cornerRadii)
      || (f.contains(.padding) && !session.environment.storage.custom.isEmpty
        && session.environment.containerCornerStyle.radii != .zero)
    if disablesSubtree || hasTextEnv || hasCornerEnv {
      var nextEnv = session.environment
      var keys: [EnvironmentKeyID] = []
      let overrides = Self.captureEnvironmentOverrides(
        from: effective,
        disablesSubtree: disablesSubtree,
        hasCornerEnv: hasCornerEnv,
        into: &nextEnv,
        shadowed: &keys
      )
      session.environment = nextEnv
      session.environmentLayer = EnvironmentScopeLayer(
        parent: session.environmentLayer,
        apply: { env in overrides.apply(to: &env) }
      )
      session.accessRecorder?.pushShadowedKeys(keys)
      state.allShadowedKeys.append(contentsOf: keys)
      state.didScopeEnv = true
    }

    let wrapsContainer =
      item.isLayerBarrier
      || (isLast && f.contains(.frameAlignment) && !(cursor is EmptyView))

    if wrapsContainer {
      let nodePath = session.resolvePath(state.currentPath, key: effective.id)
      state.barrierFrames.append(
        BarrierFrame(
          nodePath: nodePath,
          patch: effective,
          provenance: item.provenance,
          parentAxis: session.parentStackAxis,
          isRoot: session.containerDepth == 0,
          hasFrameAlignment: f.contains(.frameAlignment)
        )
      )
      session.containerDepth += 1
      session.parentStackAxis = .vertical
      state.currentPath = nodePath.child(tag: 0x11, value: 0)
      state.pendingOverlay = nil
      state.directControlStyle = DirectControlTextStyle()
    } else {
      if isDirectControl {
        if f.contains(.foregroundStyle) {
          state.directControlStyle.foregroundStyle = effective.foregroundStyle
          state.directControlStyle.hasForegroundStyle = true
        }
        if f.contains(.fontWeight) {
          state.directControlStyle.fontWeight = effective.fontWeight
          state.directControlStyle.hasFontWeight = true
        }
      }
      state.pendingOverlay = Self.stripTextEnvironmentFields(from: effective)
    }
  }

  internal static func stripTextEnvironmentFields(from patch: StylePatch) -> StylePatch? {
    guard !patch.assigned.isDisjoint(with: .textEnvironmentGroup) else {
      return patch.assigned.isEmpty ? nil : patch
    }
    var stripped = patch
    stripped.assigned.subtract(.textEnvironmentGroup)
    stripped.foregroundStyle = nil
    stripped.textFont = nil
    stripped.fontWeight = nil
    stripped.isBold = nil
    stripped.isItalic = nil
    stripped.isUnderlined = nil
    stripped.isStrikethrough = nil
    stripped.multilineTextAlignment = nil
    stripped.lineLimit = nil
    return stripped.assigned.isEmpty ? nil : stripped
  }

  internal static func finalizeCursorOverlay(
    _ overlay: StylePatch?,
    directStyle: DirectControlTextStyle,
    isDirectControl: Bool
  ) -> StylePatch? {
    guard isDirectControl && (directStyle.hasForegroundStyle || directStyle.hasFontWeight) else {
      return overlay
    }
    var finalPatch = overlay ?? StylePatch()
    if directStyle.hasForegroundStyle {
      finalPatch.foregroundStyle = directStyle.foregroundStyle
      finalPatch.assigned.insert(.foregroundStyle)
    }
    if directStyle.hasFontWeight {
      finalPatch.fontWeight = directStyle.fontWeight
      finalPatch.assigned.insert(.fontWeight)
    }
    return finalPatch
  }

  @AppActor
  internal static func wrapBarrierFrames(
    _ frames: [BarrierFrame],
    around lowered: inout [LoweredNode],
    in session: inout LoweringSession
  ) -> [LoweredNode] {
    for frame in frames.reversed() {
      var base = StylePatch()
      base.layout.display = .flex
      base.layout.direction = .column
      if let alignment = frame.patch.frameAlignment {
        base.layout.alignItems = alignment.horizontal.alignItems
        base.layout.justifyContent = alignment.vertical.justifyContent
      } else {
        base.layout.alignItems = .stretch
        base.layout.justifyContent = .start
      }
      base.role = .generic
      var merged = base.merged(with: frame.patch)
      if lowered.count == 1 && !frame.hasFrameAlignment {
        propagateChildSizingHints(
          from: &lowered[0],
          into: &merged,
          parentAxis: frame.parentAxis,
          isRoot: frame.isRoot
        )
      }
      var container = session.makeContainerNode(
        path: frame.nodePath,
        patch: merged,
        provenance: frame.provenance,
        children: lowered
      )
      Self.propagateSingleChildExtras(into: &container)
      lowered = [container]
    }
    return lowered
  }

  @AppActor
  internal static func resolveDynamicFields(
    of patch: StylePatch,
    in session: LoweringSession
  ) -> StylePatch {
    let f = patch.assigned
    let needsResolution =
      f.contains(.backgroundStyle) || f.contains(.defaultPadding)
      || f.contains(.expandWidth) || f.contains(.expandHeight)
    guard needsResolution else { return patch }

    var resolved = patch
    if f.contains(.backgroundStyle), let bgStyle = resolved.backgroundStyle {
      switch bgStyle.resolve(in: session.environment) {
      case .color(let color):
        resolved.visual.background = color
        resolved.assigned.insert(.background)
      case .gradient(let gradient):
        resolved.visual.gradient = gradient
        resolved.assigned.insert(.gradient)
      case .material(let tint, let blurSigma):
        resolved.visual.background = tint
        resolved.assigned.insert(.background)
        if !resolved.assigned.contains(.backdropBlur) {
          resolved.visual.backdropBlurSigma = blurSigma
          resolved.assigned.insert(.backdropBlur)
        }
      }
      resolved.backgroundStyle = nil
      resolved.assigned.remove(.backgroundStyle)
    }
    if f.contains(.defaultPadding) {
      let amount = session.environment.theme.spacing.md
      let edges = resolved.defaultPaddingEdges
      resolved.layout.padding = EdgeInsets(
        top: edges.contains(.top) ? amount : 0,
        leading: edges.contains(.leading) ? amount : 0,
        bottom: edges.contains(.bottom) ? amount : 0,
        trailing: edges.contains(.trailing) ? amount : 0
      )
      resolved.assigned.insert(.padding)
      resolved.defaultPaddingEdges = []
      resolved.assigned.remove(.defaultPadding)
    }
    resolveExpansion(in: &resolved, session: session)
    resolved.expandWidth = false
    resolved.expandHeight = false
    resolved.assigned.remove(.expandWidth)
    resolved.assigned.remove(.expandHeight)
    return resolved
  }

  @AppActor
  internal static func resolveExpansion(
    in patch: inout StylePatch,
    session: LoweringSession
  ) {
    let f = patch.assigned
    let axis = session.parentStackAxis
    let isRoot = session.containerDepth == 0
    if f.contains(.expandWidth) && patch.expandWidth {
      if isRoot {
        if !f.contains(.width) {
          patch.layout.width = .percent(1.0)
          patch.assigned.insert(.width)
        }
      } else if axis == .horizontal {
        if !f.contains(.flexGrow) {
          patch.layout.flexGrow = 1
          patch.assigned.insert(.flexGrow)
        }
        if !f.contains(.flexShrink) {
          patch.layout.flexShrink = 1
          patch.assigned.insert(.flexShrink)
        }
      } else {
        if !f.contains(.alignSelf) {
          patch.layout.alignSelf = .stretch
          patch.assigned.insert(.alignSelf)
        }
      }
    }
    if f.contains(.expandHeight) && patch.expandHeight {
      if isRoot {
        if !f.contains(.height) {
          patch.layout.height = .percent(1.0)
          patch.assigned.insert(.height)
        }
      } else if axis == .horizontal {
        if !f.contains(.alignSelf) {
          patch.layout.alignSelf = .stretch
          patch.assigned.insert(.alignSelf)
        }
      } else {
        if !f.contains(.flexGrow) {
          patch.layout.flexGrow = 1
          patch.assigned.insert(.flexGrow)
        }
        if !f.contains(.flexShrink) {
          patch.layout.flexShrink = 1
          patch.assigned.insert(.flexShrink)
        }
      }
    }
  }

  internal static func propagateChildSizingHints(
    from child: inout LoweredNode,
    into merged: inout StylePatch,
    parentAxis: Axis?,
    isRoot: Bool
  ) {
    let style = child.descriptor.style
    let f = merged.assigned
    if !f.contains(.width), case .percent(let p) = style.width, p.isFinite {
      merged.layout.width = .percent(p)
      child.descriptor.style.width = .percent(1.0)
    }
    if !f.contains(.height), case .percent(let p) = style.height, p.isFinite {
      merged.layout.height = .percent(p)
      child.descriptor.style.height = .percent(1.0)
    }
    let childWantsHorizontal = style.alignSelf == .stretch
    let childWantsVertical = style.flexGrow > 0
    if isRoot {
      if !f.contains(.width) && childWantsHorizontal {
        merged.layout.width = .percent(1.0)
      }
      if !f.contains(.height) && childWantsVertical {
        merged.layout.height = .percent(1.0)
      }
    } else if parentAxis == .horizontal {
      if !f.contains(.flexGrow) && childWantsHorizontal {
        merged.layout.flexGrow = 1
        if !f.contains(.flexShrink) {
          merged.layout.flexShrink = 1
        }
      }
      if !f.contains(.alignSelf) && childWantsVertical {
        merged.layout.alignSelf = .stretch
      }
    } else {
      if !f.contains(.alignSelf) && childWantsHorizontal {
        merged.layout.alignSelf = .stretch
      }
      if !f.contains(.flexGrow) && childWantsVertical {
        merged.layout.flexGrow = style.flexGrow
      }
    }
  }
}

private final class EnvironmentOverrides {
  let disables: Bool
  let foregroundStyle: (set: Bool, value: AnyShapeStyle?)
  let font: (set: Bool, value: TextStyle?)
  let fontWeight: (set: Bool, value: FontWeight?)
  let isBold: (set: Bool, value: Bool?)
  let isItalic: (set: Bool, value: Bool?)
  let isUnderlined: (set: Bool, value: Bool?)
  let isStrikethrough: (set: Bool, value: Bool?)
  let multilineAlignment: (set: Bool, value: TextAlignment?)
  let lineLimit: (set: Bool, value: Int?)
  let containerCorner: ContainerCornerStyle?

  init(
    from patch: StylePatch,
    disablesSubtree: Bool,
    hasCornerEnv: Bool,
    baseCorner: ContainerCornerStyle
  ) {
    let f = patch.assigned
    self.disables = disablesSubtree
    self.foregroundStyle = (f.contains(.foregroundStyle), patch.foregroundStyle)
    self.font = (f.contains(.textFont), patch.textFont)
    self.fontWeight = (f.contains(.fontWeight), patch.fontWeight)
    self.isBold = (f.contains(.isBold), patch.isBold)
    self.isItalic = (f.contains(.isItalic), patch.isItalic)
    self.isUnderlined = (f.contains(.isUnderlined), patch.isUnderlined)
    self.isStrikethrough = (f.contains(.isStrikethrough), patch.isStrikethrough)
    self.multilineAlignment = (
      f.contains(.multilineTextAlignment), patch.multilineTextAlignment
    )
    self.lineLimit = (f.contains(.lineLimit), patch.lineLimit)
    if hasCornerEnv {
      var style =
        f.contains(.cornerRadii)
        ? ContainerCornerStyle(signedRadii: patch.visual.cornerRadii)
        : baseCorner
      if f.contains(.padding) {
        style = style.inset(by: patch.layout.padding)
      }
      self.containerCorner = style
    } else {
      self.containerCorner = nil
    }
  }

  func apply(to env: inout EnvironmentValues, shadowed: inout [EnvironmentKeyID]?) {
    if disables {
      env.isEnabled = false
      shadowed?.append(.isEnabled)
    }
    if foregroundStyle.set {
      env.foregroundStyle = foregroundStyle.value
      shadowed?.append(.foregroundStyle)
    }
    if font.set {
      env.font = font.value
      shadowed?.append(.font)
    }
    if fontWeight.set {
      env.fontWeight = fontWeight.value
      shadowed?.append(.fontWeight)
      if !isBold.set {
        env.isBold = nil
        shadowed?.append(.isBold)
      }
    }
    if isBold.set {
      env.isBold = isBold.value
      shadowed?.append(.isBold)
      if let bold = isBold.value {
        env.fontWeight = bold ? .bold : .regular
        shadowed?.append(.fontWeight)
      }
    }
    if isItalic.set {
      env.isItalic = isItalic.value
      shadowed?.append(.isItalic)
    }
    if isUnderlined.set {
      env.isUnderlined = isUnderlined.value
      shadowed?.append(.isUnderlined)
    }
    if isStrikethrough.set {
      env.isStrikethrough = isStrikethrough.value
      shadowed?.append(.isStrikethrough)
    }
    if multilineAlignment.set {
      env.multilineTextAlignment = multilineAlignment.value
      shadowed?.append(.multilineTextAlignment)
    }
    if lineLimit.set {
      env.lineLimit = lineLimit.value
      shadowed?.append(.lineLimit)
    }
    if let containerCorner {
      let keys = env.setTrackingKeys(\.containerCornerStyle, to: containerCorner)
      shadowed?.append(contentsOf: keys)
    }
  }

  func apply(to env: inout EnvironmentValues) {
    var unused: [EnvironmentKeyID]? = nil
    apply(to: &env, shadowed: &unused)
  }
}

extension StyledView {
  fileprivate static func captureEnvironmentOverrides(
    from patch: StylePatch,
    disablesSubtree: Bool,
    hasCornerEnv: Bool,
    into env: inout EnvironmentValues,
    shadowed: inout [EnvironmentKeyID]
  ) -> EnvironmentOverrides {
    let overrides = EnvironmentOverrides(
      from: patch,
      disablesSubtree: disablesSubtree,
      hasCornerEnv: hasCornerEnv,
      baseCorner: env.containerCornerStyle
    )
    var keys: [EnvironmentKeyID]? = shadowed
    overrides.apply(to: &env, shadowed: &keys)
    if let keys { shadowed = keys }
    return overrides
  }
}
