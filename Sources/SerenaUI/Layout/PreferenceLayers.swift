internal import SerenaCore
internal import SerenaLayout
internal import SerenaRuntime

/// A geometry or preference builder can pass its input to a nested observed boundary by
/// capture. Compare the values as part of that boundary's cache key, including on retries.
internal enum BuilderInput: Equatable {
  case geometry(GeometryProxy)
  case preference(AnyPreferenceValue)

  static func == (lhs: Self, rhs: Self) -> Bool {
    switch (lhs, rhs) {
    case (.geometry(let l), .geometry(let r)): l == r
    case (.preference(let l), .preference(let r)): l.matches(r)
    default: false
    }
  }
}

extension LoweringSession {
  internal mutating func withBuilderInput<T>(
    _ input: BuilderInput, _ body: (inout Self) -> T
  ) -> T {
    builderInputs.append(input)
    defer { builderInputs.removeLast() }
    return body(&self)
  }
}

private struct PreferenceLayer<Content: View, Key: PreferenceKey, Layer: View>:
  PrimitiveView, ViewLowerable
{
  let content: Content
  let key: Key.Type
  let foreground: Bool
  let alignment: Alignment
  let provenance: SourceProvenance
  let build: @UIActor (Key.Value) -> Layer

  @UIActor
  func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = StylePatch()
    base.layout.display = .flex
    base.layout.direction = .column
    base.layout.alignItems = .stretch
    base.role = .group
    var merged = overlayPatch.map { base.merged(with: $0) } ?? base
    let nodePath = session.resolvePath(path, key: merged.id)
    let (main, preferences) = session.capturePreferences { session in
      session.withContainerDepth { session in
        session.lowerView(content, path: nodePath.child(0), overlayPatch: nil)
      }
    }
    let value = preferences.value(for: key)
    let (decoration, emitted) = session.capturePreferences { session in
      session.withBuilderInput(.preference(AnyPreferenceValue(key: key, value: value))) { s in
        s.withContainerDepth { s in
          s.lowerView(build(value), path: nodePath.child(1), overlayPatch: nil)
        }
      }
    }
    session.collectedPreferences.merge(foreground ? preferences : emitted)
    session.collectedPreferences.merge(foreground ? emitted : preferences)

    typealias Layers = BackgroundLayerView<Content, Layer>
    var children = main
    Layers.adoptForegroundBounds(from: &children, into: &merged)
    let layer = Layers.makeAbsoluteLayerNode(
      children: decoration, alignment: alignment, path: nodePath.child(2),
      provenance: provenance, session: &session
    )
    children.insert(layer, at: foreground ? children.count : 0)
    if session.isCommit {
      session.preferenceLayerCount += 1
      session.recordPreferenceGeometry(in: children)
    }
    return [
      session.makeContainerNode(
        path: nodePath, patch: merged, provenance: provenance, children: children
      )
    ]
  }
}

extension View {
  /// Layers a view behind this view using the reduced preference of its contents.
  public func backgroundPreferenceValue<Key: PreferenceKey, Layer: View>(
    _ key: Key.Type, alignment: Alignment = .center,
    fileID: StaticString = #fileID, line: UInt = #line, column: UInt = #column,
    @ViewBuilder _ transform: @escaping @UIActor (Key.Value) -> Layer
  ) -> some View {
    PreferenceLayer(
      content: self, key: key, foreground: false, alignment: alignment,
      provenance: SourceProvenance(fileID: fileID, line: line, column: column),
      build: transform
    )
  }

  /// Layers a view in front of this view using the reduced preference of its contents.
  public func overlayPreferenceValue<Key: PreferenceKey, Layer: View>(
    _ key: Key.Type, alignment: Alignment = .center,
    fileID: StaticString = #fileID, line: UInt = #line, column: UInt = #column,
    @ViewBuilder _ transform: @escaping @UIActor (Key.Value) -> Layer
  ) -> some View {
    PreferenceLayer(
      content: self, key: key, foreground: true, alignment: alignment,
      provenance: SourceProvenance(fileID: fileID, line: line, column: column),
      build: transform
    )
  }
}

extension LoweringSession {
  internal mutating func recordPreferenceGeometry(in nodes: [LoweredNode]) {
    var stack = nodes
    while let node = stack.popLast() {
      if let report = node.geometryReaderReport {
        preferenceGeometry[node.descriptor.id] = report
      }
      stack.append(contentsOf: node.children)
    }
  }
}

extension SerenaAppHost {
  /// Use the same measured tree for scroll windows and preference readers. The final layout
  /// and the only delivery of lifecycle events happen when the host builds its SceneCommit.
  internal func measureProposals(
    in root: LoweredNode, lowering: inout LoweringSession, progress: inout ScrollLayoutProgress
  ) -> Bool {
    let bucket = subtreeCache.scrollHost
    let scroll = !bucket.autoMeasureLists.isEmpty || !bucket.insetOverlays.isEmpty
    let reports = lowering.preferenceGeometry
    guard progress.canMeasure, scroll || !reports.isEmpty else { return false }
    progress.begin()
    let descriptor = root.materializeDescriptor()
    session.measureProvisionalLayout(root: descriptor, viewport: environment.viewportSize)
    let changedScroll = scroll && resolveScrollLayout(in: descriptor, progress: &progress)
    lowering.measuredChanges.removeAll(keepingCapacity: true)
    if !reports.isEmpty {
      geometry.geometryReaderReportsByNodeID = reports
      geometry.indexTransforms(in: root)
      for (id, report) in reports where !geometry.matches(report, nodeID: id, session: session) {
        lowering.measuredChanges.insert(id)
      }
    }
    return changedScroll || !lowering.measuredChanges.isEmpty
  }
}
