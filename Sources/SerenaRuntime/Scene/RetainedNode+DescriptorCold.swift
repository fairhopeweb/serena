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
  internal var inlineImages: [Range<Int>: NodeImage] = [:]
  internal var inlineSelections: [InlineSelectionRule] = []
  internal var editingHead: EditingHead?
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
  internal var virtualScrollOffsetDelta: Double = 0.0
  internal var scrollAdjustmentGeneration: UInt64 = 0
  internal var scrollJumpGeneration: UInt64 = 0
  internal var scrollContentInsets: EdgeInsets = .zero
  internal var scrollIndicatorStyle: ScrollIndicatorStyle = ScrollIndicatorStyle()
  internal var scrollInitialAnchor: SIMD2<Float>? = nil
  internal var scrollSizeAnchor: SIMD2<Float>? = nil
  internal var scrollAlignmentAnchor: SIMD2<Float>? = nil
  internal var scrollDisabled: Bool = false
  internal var observesScrollPhase: Bool = false
  internal var observesScrollGeometry: Bool = false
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
    get { cold[or: .empty].key }
    set { setCold(\.key, to: newValue, default: nil) }
  }

  package var role: String {
    get { cold[or: .empty].role }
    set { setCold(\.role, to: newValue, default: NodeDescriptorCold.defaultRole) }
  }

  package var label: String? {
    get { cold[or: .empty].label }
    set { setCold(\.label, to: newValue, default: nil) }
  }

  package var provenance: SourceProvenance {
    get { cold[or: .empty].provenance }
    set { setCold(\.provenance, to: newValue, default: NodeDescriptorCold.defaultProvenance) }
  }

  package var text: (String, TextStyle)? {
    get { cold[or: .empty].text }
    set {
      if cacheToken != 0 { cacheToken = 0 }
      if !cold.isAllocated && newValue == nil { return }
      cold.mutate(default: .empty) { $0.text = newValue }
    }
  }

  package var editingHead: EditingHead? {
    get { cold[or: .empty].editingHead }
    set { setCold(\.editingHead, to: newValue, default: nil) }
  }

  package var editingSelections: [EditingSelection] {
    get { cold[or: .empty].editingSelections }
    set { setCold(\.editingSelections, to: newValue, default: []) }
  }

  package var textSpans: [TextSpan] {
    get { cold[or: .empty].textSpans }
    set { setCold(\.textSpans, to: newValue, default: []) }
  }

  package var inlineImages: [Range<Int>: NodeImage] {
    get { cold[or: .empty].inlineImages }
    set { setCold(\.inlineImages, to: newValue, default: [:]) }
  }

  package var inlineSelections: [InlineSelectionRule] {
    get { cold[or: .empty].inlineSelections }
    set { setCold(\.inlineSelections, to: newValue, default: []) }
  }

  package var motionSpec: MotionAnimationSpec? {
    get { cold[or: .empty].motionSpec }
    set { setCold(\.motionSpec, to: newValue, default: nil) }
  }

  package var motion: MotionCurve? {
    get { motionSpec?.curve }
    set { motionSpec = newValue.map { MotionAnimationSpec(curve: $0) } }
  }

  package var transition: Transition? {
    get { cold[or: .empty].transition }
    set { setCold(\.transition, to: newValue, default: nil) }
  }

  package var loopSpecs: [LoopSpec] {
    get { cold[or: .empty].loopSpecs }
    set { setCold(\.loopSpecs, to: newValue, default: []) }
  }

  package var textContentTransition: TextContentTransitionMode {
    get { cold[or: .empty].textContentTransition }
    set { setCold(\.textContentTransition, to: newValue, default: .none) }
  }

  package var travelMode: MatchedGeometryTravelMode {
    get { cold[or: .empty].travelMode }
    set { setCold(\.travelMode, to: newValue, default: .local) }
  }

  package var scrollEnabled: Bool {
    get { cold[or: .empty].scrollEnabled }
    set { setCold(\.scrollEnabled, to: newValue, default: false) }
  }

  package var scrollAxisLock: ScrollAxisLock {
    get { cold[or: .empty].scrollAxisLock }
    set { setCold(\.scrollAxisLock, to: newValue, default: .none) }
  }

  package var scrollShowsIndicators: Bool {
    get { cold[or: .empty].scrollShowsIndicators }
    set { setCold(\.scrollShowsIndicators, to: newValue, default: true) }
  }

  package var scrollContentSizeOverride: SIMD2<Double>? {
    get { cold[or: .empty].scrollContentSizeOverride }
    set {
      let safe = newValue.map {
        SIMD2($0.x.isFinite ? max($0.x, 0.0) : 0.0, $0.y.isFinite ? max($0.y, 0.0) : 0.0)
      }
      setCold(\.scrollContentSizeOverride, to: safe, default: nil)
    }
  }

  package var virtualScrollBaseOffset: Double {
    get { cold[or: .empty].virtualScrollBaseOffset }
    set {
      let safe = newValue.isFinite ? max(newValue, 0.0) : 0.0
      setCold(\.virtualScrollBaseOffset, to: safe, default: 0.0)
    }
  }

  private static func sanitizedAnchor(_ point: SIMD2<Float>?) -> SIMD2<Float>? {
    guard let point, point.x.isFinite, point.y.isFinite else { return nil }
    return SIMD2(min(max(point.x, 0), 1), min(max(point.y, 0), 1))
  }

  package var virtualScrollOffsetDelta: Double {
    get { cold[or: .empty].virtualScrollOffsetDelta }
    set {
      setCold(\.virtualScrollOffsetDelta, to: newValue.isFinite ? newValue : 0.0, default: 0.0)
    }
  }

  package var scrollAdjustmentGeneration: UInt64 {
    get { cold[or: .empty].scrollAdjustmentGeneration }
    set { setCold(\.scrollAdjustmentGeneration, to: newValue, default: 0) }
  }

  package var scrollJumpGeneration: UInt64 {
    get { cold[or: .empty].scrollJumpGeneration }
    set { setCold(\.scrollJumpGeneration, to: newValue, default: 0) }
  }

  package var scrollContentInsets: EdgeInsets {
    get { cold[or: .empty].scrollContentInsets }
    set {
      setCold(\.scrollContentInsets, to: ScrollIndicatorStyle.sanitized(newValue), default: .zero)
    }
  }

  package var scrollIndicatorStyle: ScrollIndicatorStyle {
    get { cold[or: .empty].scrollIndicatorStyle }
    set { setCold(\.scrollIndicatorStyle, to: newValue, default: ScrollIndicatorStyle()) }
  }

  package var scrollInitialAnchor: SIMD2<Float>? {
    get { cold[or: .empty].scrollInitialAnchor }
    set { setCold(\.scrollInitialAnchor, to: Self.sanitizedAnchor(newValue), default: nil) }
  }

  package var scrollSizeAnchor: SIMD2<Float>? {
    get { cold[or: .empty].scrollSizeAnchor }
    set { setCold(\.scrollSizeAnchor, to: Self.sanitizedAnchor(newValue), default: nil) }
  }

  package var scrollAlignmentAnchor: SIMD2<Float>? {
    get { cold[or: .empty].scrollAlignmentAnchor }
    set { setCold(\.scrollAlignmentAnchor, to: Self.sanitizedAnchor(newValue), default: nil) }
  }

  package var scrollDisabled: Bool {
    get { cold[or: .empty].scrollDisabled }
    set { setCold(\.scrollDisabled, to: newValue, default: false) }
  }

  package var observesScrollPhase: Bool {
    get { cold[or: .empty].observesScrollPhase }
    set { setCold(\.observesScrollPhase, to: newValue, default: false) }
  }

  package var observesScrollGeometry: Bool {
    get { cold[or: .empty].observesScrollGeometry }
    set { setCold(\.observesScrollGeometry, to: newValue, default: false) }
  }

  package var gridColumns: [GridTrack] {
    get { cold[or: .empty].gridColumns }
    set { setCold(\.gridColumns, to: newValue, default: []) }
  }

  package var gridRows: [GridTrack] {
    get { cold[or: .empty].gridRows }
    set { setCold(\.gridRows, to: newValue, default: []) }
  }

  package var customLayout: CustomLayoutBox? {
    get { cold[or: .empty].customLayout }
    set {
      if cacheToken != 0 { cacheToken = 0 }
      if !cold.isAllocated && newValue == nil { return }
      cold.mutate(default: .empty) { $0.customLayout = newValue }
    }
  }

  package var maskDescriptor: [NodeDescriptor] {
    get { cold[or: .empty].maskDescriptor }
    set {
      if cacheToken != 0 { cacheToken = 0 }
      if !cold.isAllocated && newValue.isEmpty { return }
      cold.mutate(default: .empty) { $0.maskDescriptor = newValue }
    }
  }
}
