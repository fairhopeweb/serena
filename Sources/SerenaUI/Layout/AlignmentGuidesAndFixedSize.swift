private import SerenaA11y
package import SerenaCore
internal import SerenaLayout
internal import SerenaRuntime

// MARK: - AlignmentGuide Specification & Modifier

/// Explicit per-guide alignment value overrides attached to a `LoweredNode`.
internal struct AlignmentGuideSpec {
  internal var horizontal:
    [(guide: HorizontalAlignment, compute: @AppActor (ViewDimensions) -> Float)] =
      []
  internal var vertical:
    [(guide: VerticalAlignment, compute: @AppActor (ViewDimensions) -> Float)] = []

  internal init() {}

  internal func merged(with inner: AlignmentGuideSpec) -> AlignmentGuideSpec {
    var out = self
    out.horizontal.append(contentsOf: inner.horizontal)
    out.vertical.append(contentsOf: inner.vertical)
    return out
  }

  internal func hasHorizontal(_ guide: HorizontalAlignment) -> Bool {
    horizontal.contains { $0.guide == guide }
  }

  internal func hasVertical(_ guide: VerticalAlignment) -> Bool {
    vertical.contains { $0.guide == guide }
  }

  @AppActor
  internal func dimensions(from measurement: LeafMeasurement) -> ViewDimensions {
    let base = ViewDimensions(
      width: measurement.size.x,
      height: measurement.size.y,
      firstBaseline: measurement.firstBaseline,
      lastBaseline: measurement.lastBaseline
    )
    var expH: [HorizontalAlignment: Float] = [:]
    var expV: [VerticalAlignment: Float] = [:]
    for entry in horizontal.reversed() {
      let current = ViewDimensions(
        width: base.width,
        height: base.height,
        firstBaseline: base.firstBaseline,
        lastBaseline: base.lastBaseline,
        explicitHorizontal: expH,
        explicitVertical: expV
      )
      let val = entry.compute(current)
      if val.isFinite {
        expH[entry.guide] = val
      }
    }
    for entry in vertical.reversed() {
      let current = ViewDimensions(
        width: base.width,
        height: base.height,
        firstBaseline: base.firstBaseline,
        lastBaseline: base.lastBaseline,
        explicitHorizontal: expH,
        explicitVertical: expV
      )
      let val = entry.compute(current)
      if val.isFinite {
        expV[entry.guide] = val
      }
    }
    return ViewDimensions(
      width: base.width,
      height: base.height,
      firstBaseline: base.firstBaseline,
      lastBaseline: base.lastBaseline,
      explicitHorizontal: expH,
      explicitVertical: expV
    )
  }
}

/// Modifier view attaching an explicit horizontal or vertical `.alignmentGuide` override.
package struct AlignmentGuideModifierView<Content: View>: PrimitiveView, ViewLowerable {
  internal enum AxisGuide {
    case horizontal(HorizontalAlignment, @AppActor (ViewDimensions) -> Float)
    case vertical(VerticalAlignment, @AppActor (ViewDimensions) -> Float)
  }

  package let content: Content
  internal let guide: AxisGuide
  package let provenance: SourceProvenance

  internal init(
    guide: AxisGuide,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.guide = guide
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var nodes = session.lowerView(content, path: path, overlayPatch: overlayPatch)
    let layer = session.environmentLayer
    var spec = AlignmentGuideSpec()
    switch guide {
    case .horizontal(let g, let compute):
      spec.horizontal.append((g, { dims in layer.withCurrent { compute(dims) } }))
    case .vertical(let g, let compute):
      spec.vertical.append((g, { dims in layer.withCurrent { compute(dims) } }))
    }
    for idx in nodes.indices {
      if let existing = nodes[idx].alignmentGuides {
        nodes[idx].alignmentGuides = spec.merged(with: existing)
      } else {
        nodes[idx].alignmentGuides = spec
      }
    }
    return nodes
  }
}

// MARK: - Native DisplayMode.custom FixedSizeView

/// SwiftUI-accurate `.fixedSize(horizontal:vertical:)` container proposing `.maxContent` along
/// fixed axes directly inside `LayoutStore` on Frame 0 without mutating the non-fixed axis.
package struct FixedSizeView<Content: View>: PrimitiveView, ViewLowerable {
  package let horizontal: Bool
  package let vertical: Bool
  package let content: Content
  package let provenance: SourceProvenance

  package init(
    horizontal: Bool,
    vertical: Bool,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.horizontal = horizontal
    self.vertical = vertical
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    guard horizontal || vertical else {
      return session.lowerView(content, path: path, overlayPatch: overlayPatch)
    }
    var base = StylePatch()
    base.layout.display = .custom
    if (horizontal && session.parentStackAxis == .horizontal)
      || (vertical && session.parentStackAxis == .vertical)
    {
      base.layout.flexShrink = 0
    }
    if horizontal && session.parentStackAxis == nil {
      base.layout.alignSelf = .start
    }
    base.role = .generic
    let merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)

    let lowered = session.withParentStackAxis(nil) { s in
      s.withContainerDepth { s in
        s.lowerView(content, path: nodePath.child(0), overlayPatch: nil)
      }
    }
    let childNodes = Self.wrapSingleChild(
      lowered, path: nodePath.child(tag: 0x35, value: 0), provenance: provenance, session: session
    )
    var node = session.makeContainerNode(
      path: nodePath,
      patch: merged,
      customLayout: Self.makeSolver(horizontal: horizontal, vertical: vertical),
      provenance: provenance,
      children: childNodes
    )
    if childNodes.count == 1 {
      if let guides = childNodes[0].alignmentGuides {
        node.alignmentGuides = guides
      }
      if !merged.assigned.contains(.layoutPriority) && childNodes[0].hasExplicitLayoutPriority {
        node.layoutPriority = childNodes[0].layoutPriority
        node.descriptor.style.layoutPriority = Float(childNodes[0].layoutPriority)
      }
    }
    return [node]
  }

  @AppActor
  private static func wrapSingleChild(
    _ lowered: [LoweredNode],
    path: StructuralPath,
    provenance: SourceProvenance,
    session: LoweringSession
  ) -> [LoweredNode] {
    if lowered.count <= 1 { return lowered }
    var groupPatch = StylePatch()
    groupPatch.layout.display = .flex
    groupPatch.layout.direction = .column
    groupPatch.role = .group
    return [
      session.makeContainerNode(
        path: path, patch: groupPatch, provenance: provenance, children: lowered
      )
    ]
  }

  private static func makeSolver(horizontal: Bool, vertical: Bool) -> CustomLayoutBox {
    let cacheKey: UInt64 = 0xF1ED_512E_0000_0000 | (horizontal ? 1 : 0) | (vertical ? 2 : 0)
    return CustomLayoutBox(cacheKey: cacheKey) { _, availW, availH, driver in
      guard let childID = driver.childID(at: 0) else { return .zero }
      let measured = driver.measureChild(
        childID,
        availableWidth: horizontal ? .maxContent : availW,
        availableHeight: vertical ? .maxContent : availH
      )
      if driver.isPerformingLayout {
        driver.placeChild(childID, x: 0, y: 0, width: measured.size.x, height: measured.size.y)
      }
      return measured
    }
  }
}

extension View {
  /// Overrides the horizontal alignment guide `g` for this view inside enclosing containers.
  public func alignmentGuide(
    _ g: HorizontalAlignment,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    computeValue: @escaping @AppActor (ViewDimensions) -> Float
  ) -> some View {
    AlignmentGuideModifierView(
      guide: .horizontal(g, computeValue),
      fileID: fileID,
      line: line,
      column: column
    ) {
      self
    }
  }

  /// Overrides the vertical alignment guide `g` for this view inside enclosing containers.
  public func alignmentGuide(
    _ g: VerticalAlignment,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    computeValue: @escaping @AppActor (ViewDimensions) -> Float
  ) -> some View {
    AlignmentGuideModifierView(
      guide: .vertical(g, computeValue),
      fileID: fileID,
      line: line,
      column: column
    ) {
      self
    }
  }
}
