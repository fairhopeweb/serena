private import SerenaA11y
public import SerenaCore
public import SerenaHost
private import SerenaLayout
internal import SerenaMotion
internal import SerenaRuntime
public import SerenaText

#if canImport(FoundationEssentials)
  private import FoundationEssentials
#else
  private import Foundation
#endif

@AppActor
private final class PreviousTextContentBox {
  var text: String
  init(_ text: String) { self.text = text }
}

/// Deferred semantic `ShapeStyle` color override applied to a UTF-8 byte range at lowering time.
internal struct PendingStyleSpan: Sendable, Equatable {
  internal var range: Range<Int>
  internal var style: AnyShapeStyle
}

/// Leaf text view measured and rasterized by `SerenaText.TextSystem`.
public struct Text: PrimitiveView, Equatable, ViewLowerable {
  public var content: String
  public var spans: [TextSpan]
  internal var pendingStyleSpans: [PendingStyleSpan]
  public var linkRanges: [TextLinkRange]
  public var explicitStyle: TextStyle?
  public var explicitFont: Font?
  public var fontDesignOverride: Font.Design?
  public var fontWidthOverride: Font.Width?
  public var fontFamilyOverride: String?
  public var fontSizeOverride: Float?
  public var weightOverride: FontWeight?
  public var fontStyleOverride: FontStyle?
  public var foregroundStyleOverride: AnyShapeStyle?
  public var alignmentOverride: TextAlignment?
  public var maxLinesOverride: Int?
  internal var hasExplicitLineLimit: Bool
  public var truncationModeOverride: TruncationMode?
  public var minimumScaleFactorOverride: Float?
  public var baselineOffsetOverride: Float?
  public var underlineOverride: Bool?
  public var strikethroughOverride: Bool?
  public let provenance: SourceProvenance

  public init(
    _ content: String,
    style: TextStyle? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.content = content
    self.spans = []
    self.pendingStyleSpans = []
    self.linkRanges = []
    self.explicitStyle = style
    self.hasExplicitLineLimit = false
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  internal init(
    content: String,
    spans: [TextSpan],
    pendingStyleSpans: [PendingStyleSpan],
    linkRanges: [TextLinkRange] = [],
    explicitStyle: TextStyle?,
    explicitFont: Font? = nil,
    fontDesignOverride: Font.Design? = nil,
    fontWidthOverride: Font.Width? = nil,
    fontFamilyOverride: String?,
    alignmentOverride: TextAlignment?,
    maxLinesOverride: Int?,
    hasExplicitLineLimit: Bool,
    truncationModeOverride: TruncationMode? = nil,
    minimumScaleFactorOverride: Float? = nil,
    baselineOffsetOverride: Float? = nil,
    provenance: SourceProvenance
  ) {
    self.content = content
    self.spans = spans
    self.pendingStyleSpans = pendingStyleSpans
    self.linkRanges = linkRanges
    self.explicitStyle = explicitStyle
    self.explicitFont = explicitFont
    self.fontDesignOverride = fontDesignOverride
    self.fontWidthOverride = fontWidthOverride
    self.fontFamilyOverride = fontFamilyOverride
    self.alignmentOverride = alignmentOverride
    self.maxLinesOverride = maxLinesOverride
    self.hasExplicitLineLimit = hasExplicitLineLimit
    self.truncationModeOverride = truncationModeOverride
    self.minimumScaleFactorOverride = minimumScaleFactorOverride
    self.baselineOffsetOverride = baselineOffsetOverride
    self.provenance = provenance
  }

  public func font(_ style: TextStyle) -> Text {
    var copy = self
    if copy.explicitStyle == nil && copy.explicitFont == nil {
      copy.explicitStyle = style
    }
    return copy
  }

  /// Sets a declarative SwiftUI-aligned `Font` on this `Text` while preserving `Text` for `+`
  /// composition and inner-wins modifier precedence.
  public func font(_ font: Font?) -> Text {
    var copy = self
    if let font, copy.explicitFont == nil && copy.explicitStyle == nil {
      copy.explicitFont = font
    }
    return copy
  }

  private var hasExplicitFaceSelection: Bool {
    explicitStyle != nil
      || fontDesignOverride != nil
      || fontFamilyOverride != nil
      || (explicitFont?.hasExplicitCustomFamily ?? false)
      || (explicitFont?.hasExplicitDesign ?? false)
  }

  /// Sets an inline typeface design override (`.serif`, `.rounded`, `.monospaced`, `.default`).
  public func fontDesign(_ design: Font.Design?) -> Text {
    var copy = self
    if !copy.hasExplicitFaceSelection {
      copy.fontDesignOverride = design
    }
    return copy
  }

  /// Sets an inline OpenType `wdth` width override (`.compressed`, `.condensed`, `.standard`,
  /// `.expanded`).
  public func fontWidth(_ width: Font.Width?) -> Text {
    var copy = self
    if copy.fontWidthOverride == nil {
      copy.fontWidthOverride = width
    }
    return copy
  }

  public func fontFamily(_ family: String) -> Text {
    var copy = self
    if !copy.hasExplicitFaceSelection {
      copy.fontFamilyOverride = family
    }
    return copy
  }

  /// Sets an inline foreground `ShapeStyle` override while preserving `Text` for `+` composition.
  public func foregroundStyle<S: ShapeStyle>(_ style: S) -> Text {
    var copy = self
    if copy.foregroundStyleOverride == nil {
      copy.foregroundStyleOverride = AnyShapeStyle(style)
    }
    return copy
  }

  /// Sets an inline font weight override while preserving `Text` for `+` composition.
  public func fontWeight(_ weight: FontWeight) -> Text {
    var copy = self
    if copy.weightOverride == nil {
      copy.weightOverride = weight
    }
    return copy
  }

  public func multilineTextAlignment(_ alignment: TextAlignment) -> Text {
    var copy = self
    if copy.alignmentOverride == nil {
      copy.alignmentOverride = alignment
    }
    return copy
  }

  public func lineLimit(_ number: Int?) -> Text {
    var copy = self
    if !copy.hasExplicitLineLimit {
      copy.maxLinesOverride = number.map { max($0, 1) }
      copy.hasExplicitLineLimit = true
    }
    return copy
  }

  /// Sets the ellipsis truncation mode (`.head`, `.middle`, `.tail`) while preserving `Text`.
  public func truncationMode(_ mode: TruncationMode) -> Text {
    var copy = self
    if copy.truncationModeOverride == nil {
      copy.truncationModeOverride = mode
    }
    return copy
  }

  /// Sets the minimum font scale factor (`0.05...1.0`) while preserving `Text`.
  public func minimumScaleFactor(_ factor: Float) -> Text {
    var copy = self
    if copy.minimumScaleFactorOverride == nil {
      copy.minimumScaleFactorOverride = TextStyle.sanitizeMinimumScaleFactor(factor)
    }
    return copy
  }

  /// Sets the vertical baseline offset in logical points while preserving `Text`.
  public func baselineOffset(_ offset: Float) -> Text {
    var copy = self
    if copy.baselineOffsetOverride == nil {
      copy.baselineOffsetOverride = offset.isFinite ? offset : 0.0
    }
    return copy
  }

  public func underline(_ enabled: Bool = true) -> Text {
    var copy = self
    if copy.underlineOverride == nil {
      copy.underlineOverride = enabled
    }
    return copy
  }

  public func strikethrough(_ enabled: Bool = true) -> Text {
    var copy = self
    if copy.strikethroughOverride == nil {
      copy.strikethroughOverride = enabled
    }
    return copy
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = StylePatch()
    base.role = .text
    base.label = content
    var merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    applyContentTransitionIfNeeded(in: &session, nodePath: nodePath, to: &merged)
    let resolvedStyle = resolveTextStyle(environment: session.environment, patch: merged)
    var resolvedSpans = spans
    if !pendingStyleSpans.isEmpty {
      resolvedSpans.reserveCapacity(spans.count + pendingStyleSpans.count)
      for pending in pendingStyleSpans {
        let color = pending.style.resolve(in: session.environment).primaryColor
        resolvedSpans.append(TextSpan(range: pending.range, color: color))
      }
    }
    var node = session.makeLeafNode(
      path: nodePath,
      patch: merged,
      text: (content, resolvedStyle),
      textSpans: resolvedSpans,
      provenance: provenance
    )
    let isSelectable = session.environment.textSelectionEnabled && !content.isEmpty
    let hasLinks = !linkRanges.isEmpty
    if isSelectable || hasLinks {
      let layer = session.environmentLayer
      let envOpenURL = session.environment.openURL
      var record =
        node.action
        ?? ActionRecord(
          nodeID: nodePath.nodeID,
          key: node.descriptor.key,
          disabled: node.semantic.states.contains(.disabled),
          scrollEnabled: false
        )
      if isSelectable {
        record.isTextSelectable = true
      }
      if hasLinks {
        record.textLinkRanges = linkRanges.map { link in
          let handler: @AppActor (String) -> Void
          if let custom = link.onOpen {
            handler = { urlStr in layer.withCurrent { custom(urlStr) } }
          } else {
            handler = { urlStr in
              layer.withCurrent {
                if let safe = SerenaURLSanitizer.sanitize(urlStr), let parsed = URL(string: safe) {
                  envOpenURL(parsed)
                }
              }
            }
          }
          return TextLinkRange(range: link.range, url: link.url, onOpen: handler)
        }
      }
      node.action = record
    }
    return [node]
  }

  @AppActor
  private func applyContentTransitionIfNeeded(
    in session: inout LoweringSession,
    nodePath: StructuralPath,
    to merged: inout StylePatch
  ) {
    let ct = session.environment.contentTransition
    guard ct != .identity else { return }
    let statePath = nodePath.child(tag: 0x1A, value: 0)
    let didChange: Bool
    if session.isCommit {
      session.visitedStatePaths.insert(statePath)
      if !session.collectedStatePathsStack.isEmpty {
        session.collectedStatePathsStack[session.collectedStatePathsStack.count - 1].append(
          statePath)
      }
      if let box = session.cache.viewStateStore.existingEntry(
        as: PreviousTextContentBox.self,
        at: statePath,
        slot: 0
      ) {
        didChange = (box.text != content)
        box.text = content
      } else {
        session.cache.viewStateStore.storeEntry(
          PreviousTextContentBox(content),
          at: statePath,
          slot: 0
        )
        didChange = false
      }
    } else if let box = session.cache.viewStateStore.existingEntry(
      as: PreviousTextContentBox.self,
      at: statePath,
      slot: 0
    ) {
      didChange = (box.text != content)
    } else {
      didChange = false
    }
    guard didChange else { return }
    let reduced = session.environment.reducedMotion
    switch ct {
    case .identity:
      break
    case .interpolate:
      if merged.motion == nil {
        merged.motion = .easeInOut(duration: reduced ? 0.14 : 0.22)
        merged.assigned.insert(.motion)
      }
    case .numericText(let countsDown):
      let curve: MotionCurve = reduced ? .easeInOut(duration: 0.14) : .spring(.snappy)
      if merged.motion == nil {
        merged.motion = curve
        merged.assigned.insert(.motion)
      }
      if merged.transition == nil {
        let dy: Double = reduced ? 0.0 : (countsDown ? -8.0 : 8.0)
        merged.transition = Transition(
          opacity: 0.0,
          offset: SIMD2(0, dy),
          enterCurve: curve,
          exitCurve: curve
        )
        merged.assigned.insert(.transition)
      }
    }
  }
}

/// Flexible layout spacer expanding along its parent stack's main axis.
public struct Spacer: PrimitiveView, Equatable, ViewLowerable {
  public let minLength: Float
  public let provenance: SourceProvenance

  public init(
    minLength: Float = 0,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.minLength = minLength.isFinite ? max(minLength, 0) : 0
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = StylePatch()
    base.layout.flexGrow = 1
    base.layout.flexShrink = 1
    if minLength > 0 {
      base.layout.minWidth = .points(minLength)
      base.layout.minHeight = .points(minLength)
    }
    base.role = .generic
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    return [
      session.makeLeafNode(
        path: nodePath,
        patch: merged,
        text: nil,
        provenance: provenance
      )
    ]
  }
}

/// Visual separator rule that auto-orients vertically inside `HStack` and horizontally inside
/// `VStack` unless an explicit `orientation` is provided.
public struct Divider: PrimitiveView, Equatable, ViewLowerable, PaintedLeafView {
  @frozen
  public enum Orientation: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
    case horizontal = 0
    case vertical = 1
  }

  public let orientation: Orientation?
  public let thickness: Float
  public let color: Color?
  public let provenance: SourceProvenance

  public init(
    orientation: Orientation? = nil,
    thickness: Float = 1.0,
    color: Color? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.orientation = orientation
    self.thickness = thickness.isFinite ? max(thickness, 0.5) : 1.0
    self.color = color
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let semanticAxis = session.enclosingStackAxis ?? session.parentStackAxis
    let resolvedOrientation: Orientation =
      orientation ?? (semanticAxis == .horizontal ? .vertical : .horizontal)
    var base = StylePatch()
    base.visual.background = color ?? session.environment.theme.palette.border
    let hasExplicitWidth = overlayPatch?.assigned.contains(.width) == true
    let hasExplicitHeight = overlayPatch?.assigned.contains(.height) == true
    switch resolvedOrientation {
    case .horizontal:
      base.layout.height = .points(thickness)
      if session.parentStackAxis == .horizontal {
        if !hasExplicitWidth { base.layout.flexGrow = 1 }
      } else if !hasExplicitWidth {
        base.layout.alignSelf = .stretch
      }
    case .vertical:
      base.layout.width = .points(thickness)
      if session.parentStackAxis == .horizontal {
        if !hasExplicitHeight { base.layout.alignSelf = .stretch }
      } else if !hasExplicitHeight {
        base.layout.flexGrow = 1
      }
    }
    base.role = .separator
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    return [
      session.makeLeafNode(
        path: nodePath,
        patch: merged,
        text: nil,
        provenance: provenance
      )
    ]
  }
}

/// Anchored floating or modal overlay layer matching `SerenaHost.OverlaySpec`.
public struct OverlayView<Content: View>: PrimitiveView, ViewLowerable {
  public let spec: OverlaySpec
  public let isModal: Bool
  public let provenance: SourceProvenance
  public let content: Content

  public init(
    spec: OverlaySpec = .floatingHUD,
    isModal: Bool = false,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.spec = spec
    self.isModal = isModal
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
    base.layout.position = .absolute
    base.layout.insets = PositionInsets(
      top: spec.anchors.contains(.top) ? 0 : nil,
      right: spec.anchors.contains(.right) ? 0 : nil,
      bottom: spec.anchors.contains(.bottom) ? 0 : nil,
      left: spec.anchors.contains(.left) ? 0 : nil
    )
    base.visual.cornerRadius = spec.cornerRadius
    base.visual.layerIsolation = true
    base.modal = isModal
    base.role = isModal ? .dialog : .group
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    let children = session.withParentStackAxis(nil) { session in
      session.withContainerDepth { session in
        session.lowerView(content, path: nodePath.child(0), overlayPatch: nil)
      }
    }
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
