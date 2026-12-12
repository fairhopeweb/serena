package import SerenaCore
package import SerenaLayout
package import SerenaMotion
package import SerenaText

/// Single-level cold metadata and feature payload stored behind `Cold<NodeDescriptorCold>`
/// (`8` bytes inline on `NodeDescriptor`), avoiding double-`Cold` heap indirection while keeping
/// `MemoryLayout<NodeDescriptor>.size <= 240` bytes and zero cold allocations on plain boxes.
internal struct NodeDescriptorCold: Sendable {
  internal static let defaultRole = "view"
  internal static let defaultProvenance = SourceProvenance(fileID: "", line: 0, column: 0)

  internal var key: String? = nil
  internal var role: String = defaultRole
  internal var label: String? = nil
  internal var provenance: SourceProvenance = defaultProvenance
  internal var text: (String, TextStyle)? = nil
  internal var textSpans: [TextSpan] = []
  internal var editingSelections: [EditingSelection] = []
  internal var motionSpec: MotionAnimationSpec? = nil
  internal var transition: Transition? = nil
  internal var loopSpecs: [LoopSpec] = []
  internal var textContentTransition: TextContentTransitionMode = .none
  internal var travelMode: MatchedGeometryTravelMode = .local
  internal var scrollEnabled: Bool = false
  internal var scrollAxisLock: ScrollAxisLock = .none
  internal var scrollShowsIndicators: Bool = true
  internal var scrollContentSizeOverride: SIMD2<Double>? = nil
  internal var virtualScrollBaseOffset: Double = 0.0
  internal var gridColumns: [GridTrack] = []
  internal var gridRows: [GridTrack] = []
  internal var customLayout: CustomLayoutBox? = nil
  internal var maskDescriptor: [NodeDescriptor] = []

  internal static let empty = NodeDescriptorCold()
}

extension NodeDescriptor {
  private mutating func setCold<T: Equatable>(
    _ keyPath: WritableKeyPath<NodeDescriptorCold, T>,
    to value: T,
    default defaultValue: T
  ) {
    if cacheToken != 0 { cacheToken = 0 }
    if !cold.isAllocated && value == defaultValue { return }
    cold.mutate(default: .empty) { $0[keyPath: keyPath] = value }
  }

  package var key: String? {
    get { cold.value?.key }
    set { setCold(\.key, to: newValue, default: nil) }
  }

  package var role: String {
    get { cold.value?.role ?? NodeDescriptorCold.defaultRole }
    set { setCold(\.role, to: newValue, default: NodeDescriptorCold.defaultRole) }
  }

  package var label: String? {
    get { cold.value?.label }
    set { setCold(\.label, to: newValue, default: nil) }
  }

  package var provenance: SourceProvenance {
    get { cold.value?.provenance ?? NodeDescriptorCold.defaultProvenance }
    set { setCold(\.provenance, to: newValue, default: NodeDescriptorCold.defaultProvenance) }
  }

  package var text: (String, TextStyle)? {
    get { cold.value?.text }
    set {
      if cacheToken != 0 { cacheToken = 0 }
      if !cold.isAllocated && newValue == nil { return }
      cold.mutate(default: .empty) { $0.text = newValue }
    }
  }

  package var editingSelections: [EditingSelection] {
    get { cold.value?.editingSelections ?? [] }
    set { setCold(\.editingSelections, to: newValue, default: []) }
  }

  package var textSpans: [TextSpan] {
    get { cold.value?.textSpans ?? [] }
    set { setCold(\.textSpans, to: newValue, default: []) }
  }

  package var motionSpec: MotionAnimationSpec? {
    get { cold.value?.motionSpec }
    set { setCold(\.motionSpec, to: newValue, default: nil) }
  }

  package var motion: MotionCurve? {
    get { motionSpec?.curve }
    set { motionSpec = newValue.map { MotionAnimationSpec(curve: $0) } }
  }

  package var transition: Transition? {
    get { cold.value?.transition }
    set { setCold(\.transition, to: newValue, default: nil) }
  }

  package var loopSpecs: [LoopSpec] {
    get { cold.value?.loopSpecs ?? [] }
    set { setCold(\.loopSpecs, to: newValue, default: []) }
  }

  package var textContentTransition: TextContentTransitionMode {
    get { cold.value?.textContentTransition ?? .none }
    set { setCold(\.textContentTransition, to: newValue, default: .none) }
  }

  package var travelMode: MatchedGeometryTravelMode {
    get { cold.value?.travelMode ?? .local }
    set { setCold(\.travelMode, to: newValue, default: .local) }
  }

  package var scrollEnabled: Bool {
    get { cold.value?.scrollEnabled ?? false }
    set { setCold(\.scrollEnabled, to: newValue, default: false) }
  }

  package var scrollAxisLock: ScrollAxisLock {
    get { cold.value?.scrollAxisLock ?? .none }
    set { setCold(\.scrollAxisLock, to: newValue, default: .none) }
  }

  package var scrollShowsIndicators: Bool {
    get { cold.value?.scrollShowsIndicators ?? true }
    set { setCold(\.scrollShowsIndicators, to: newValue, default: true) }
  }

  package var scrollContentSizeOverride: SIMD2<Double>? {
    get { cold.value?.scrollContentSizeOverride }
    set {
      let safe = newValue.map {
        SIMD2($0.x.isFinite ? max($0.x, 0.0) : 0.0, $0.y.isFinite ? max($0.y, 0.0) : 0.0)
      }
      setCold(\.scrollContentSizeOverride, to: safe, default: nil)
    }
  }

  package var virtualScrollBaseOffset: Double {
    get { cold.value?.virtualScrollBaseOffset ?? 0.0 }
    set {
      let safe = newValue.isFinite ? max(newValue, 0.0) : 0.0
      setCold(\.virtualScrollBaseOffset, to: safe, default: 0.0)
    }
  }

  package var gridColumns: [GridTrack] {
    get { cold.value?.gridColumns ?? [] }
    set { setCold(\.gridColumns, to: newValue, default: []) }
  }

  package var gridRows: [GridTrack] {
    get { cold.value?.gridRows ?? [] }
    set { setCold(\.gridRows, to: newValue, default: []) }
  }

  package var customLayout: CustomLayoutBox? {
    get { cold.value?.customLayout }
    set {
      if cacheToken != 0 { cacheToken = 0 }
      if !cold.isAllocated && newValue == nil { return }
      cold.mutate(default: .empty) { $0.customLayout = newValue }
    }
  }

  package var maskDescriptor: [NodeDescriptor] {
    get { cold.value?.maskDescriptor ?? [] }
    set {
      if cacheToken != 0 { cacheToken = 0 }
      if !cold.isAllocated && newValue.isEmpty { return }
      cold.mutate(default: .empty) { $0.maskDescriptor = newValue }
    }
  }
}
