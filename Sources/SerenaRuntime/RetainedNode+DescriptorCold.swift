public import SerenaCore
public import SerenaLayout
public import SerenaMotion
public import SerenaText

/// Cold text content payload allocated only for `NodeDescriptor`s that carry text or text spans.
internal struct NodeDescriptorText: Sendable {
  internal var text: (String, TextStyle)? = nil
  internal var textSpans: [TextSpan] = []

  internal static let empty = NodeDescriptorText()
}

/// Cold animation, scroll, grid, custom-layout, and mask payload allocated only for nodes using
/// those features.
internal struct NodeDescriptorExtras: Sendable {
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

  internal static let empty = NodeDescriptorExtras()
}

/// Compact cold metadata box referenced via `Cold<NodeDescriptorCold>` (`8` bytes inline on
/// `NodeDescriptor`), keeping `MemoryLayout<NodeDescriptor>.size <= 240` bytes while avoiding
/// allocating text or scroll/motion/grid buffers on plain container/box nodes.
internal struct NodeDescriptorCold: Sendable {
  internal static let defaultRole = "view"
  internal static let defaultProvenance = SourceProvenance(fileID: "", line: 0, column: 0)

  internal var key: String? = nil
  internal var role: String = defaultRole
  internal var label: String? = nil
  internal var provenance: SourceProvenance = defaultProvenance
  internal var textBox: Cold<NodeDescriptorText> = Cold()
  internal var extrasBox: Cold<NodeDescriptorExtras> = Cold()

  internal static let empty = NodeDescriptorCold()
}

extension NodeDescriptor {
  public var key: String? {
    get { cold.value?.key }
    set {
      if cacheToken != 0 { cacheToken = 0 }
      if !cold.isAllocated && newValue == nil { return }
      cold.mutate(default: .empty) { $0.key = newValue }
    }
  }

  public var role: String {
    get { cold.value?.role ?? NodeDescriptorCold.defaultRole }
    set {
      if cacheToken != 0 { cacheToken = 0 }
      if !cold.isAllocated && newValue == NodeDescriptorCold.defaultRole { return }
      cold.mutate(default: .empty) { $0.role = newValue }
    }
  }

  public var label: String? {
    get { cold.value?.label }
    set {
      if cacheToken != 0 { cacheToken = 0 }
      if !cold.isAllocated && newValue == nil { return }
      cold.mutate(default: .empty) { $0.label = newValue }
    }
  }

  public var provenance: SourceProvenance {
    get { cold.value?.provenance ?? NodeDescriptorCold.defaultProvenance }
    set {
      if cacheToken != 0 { cacheToken = 0 }
      if !cold.isAllocated && newValue == NodeDescriptorCold.defaultProvenance { return }
      cold.mutate(default: .empty) { $0.provenance = newValue }
    }
  }

  public var text: (String, TextStyle)? {
    get { cold.value?.textBox.value?.text }
    set {
      if cacheToken != 0 { cacheToken = 0 }
      if newValue == nil && cold.value?.textBox.isAllocated != true { return }
      cold.mutate(default: .empty) { box in
        box.textBox.mutate(default: .empty) { $0.text = newValue }
      }
    }
  }

  public var textSpans: [TextSpan] {
    get { cold.value?.textBox.value?.textSpans ?? [] }
    set {
      if cacheToken != 0 { cacheToken = 0 }
      if newValue.isEmpty && cold.value?.textBox.isAllocated != true { return }
      cold.mutate(default: .empty) { box in
        box.textBox.mutate(default: .empty) { $0.textSpans = newValue }
      }
    }
  }

  public var motionSpec: MotionAnimationSpec? {
    get { cold.value?.extrasBox.value?.motionSpec }
    set {
      if cacheToken != 0 { cacheToken = 0 }
      if newValue == nil && cold.value?.extrasBox.isAllocated != true { return }
      cold.mutate(default: .empty) { box in
        box.extrasBox.mutate(default: .empty) { $0.motionSpec = newValue }
      }
    }
  }

  public var motion: MotionCurve? {
    get { motionSpec?.curve }
    set { motionSpec = newValue.map { MotionAnimationSpec(curve: $0) } }
  }

  public var transition: Transition? {
    get { cold.value?.extrasBox.value?.transition }
    set {
      if cacheToken != 0 { cacheToken = 0 }
      if newValue == nil && cold.value?.extrasBox.isAllocated != true { return }
      cold.mutate(default: .empty) { box in
        box.extrasBox.mutate(default: .empty) { $0.transition = newValue }
      }
    }
  }

  public var loopSpecs: [LoopSpec] {
    get { cold.value?.extrasBox.value?.loopSpecs ?? [] }
    set {
      if cacheToken != 0 { cacheToken = 0 }
      if newValue.isEmpty && cold.value?.extrasBox.isAllocated != true { return }
      cold.mutate(default: .empty) { box in
        box.extrasBox.mutate(default: .empty) { $0.loopSpecs = newValue }
      }
    }
  }

  public var textContentTransition: TextContentTransitionMode {
    get { cold.value?.extrasBox.value?.textContentTransition ?? .none }
    set {
      if cacheToken != 0 { cacheToken = 0 }
      if newValue == .none && cold.value?.extrasBox.isAllocated != true { return }
      cold.mutate(default: .empty) { box in
        box.extrasBox.mutate(default: .empty) { $0.textContentTransition = newValue }
      }
    }
  }

  public var travelMode: MatchedGeometryTravelMode {
    get { cold.value?.extrasBox.value?.travelMode ?? .local }
    set {
      if cacheToken != 0 { cacheToken = 0 }
      if newValue == .local && cold.value?.extrasBox.isAllocated != true { return }
      cold.mutate(default: .empty) { box in
        box.extrasBox.mutate(default: .empty) { $0.travelMode = newValue }
      }
    }
  }

  public var scrollEnabled: Bool {
    get { cold.value?.extrasBox.value?.scrollEnabled ?? false }
    set {
      if cacheToken != 0 { cacheToken = 0 }
      if !newValue && cold.value?.extrasBox.isAllocated != true { return }
      cold.mutate(default: .empty) { box in
        box.extrasBox.mutate(default: .empty) { $0.scrollEnabled = newValue }
      }
    }
  }

  public var scrollAxisLock: ScrollAxisLock {
    get { cold.value?.extrasBox.value?.scrollAxisLock ?? .none }
    set {
      if cacheToken != 0 { cacheToken = 0 }
      if newValue == .none && cold.value?.extrasBox.isAllocated != true { return }
      cold.mutate(default: .empty) { box in
        box.extrasBox.mutate(default: .empty) { $0.scrollAxisLock = newValue }
      }
    }
  }

  public var scrollShowsIndicators: Bool {
    get { cold.value?.extrasBox.value?.scrollShowsIndicators ?? true }
    set {
      if cacheToken != 0 { cacheToken = 0 }
      if newValue && cold.value?.extrasBox.isAllocated != true { return }
      cold.mutate(default: .empty) { box in
        box.extrasBox.mutate(default: .empty) { $0.scrollShowsIndicators = newValue }
      }
    }
  }

  public var scrollContentSizeOverride: SIMD2<Double>? {
    get { cold.value?.extrasBox.value?.scrollContentSizeOverride }
    set {
      if cacheToken != 0 { cacheToken = 0 }
      let safe = newValue.map {
        SIMD2($0.x.isFinite ? max($0.x, 0.0) : 0.0, $0.y.isFinite ? max($0.y, 0.0) : 0.0)
      }
      if safe == nil && cold.value?.extrasBox.isAllocated != true { return }
      cold.mutate(default: .empty) { box in
        box.extrasBox.mutate(default: .empty) { $0.scrollContentSizeOverride = safe }
      }
    }
  }

  public var virtualScrollBaseOffset: Double {
    get { cold.value?.extrasBox.value?.virtualScrollBaseOffset ?? 0.0 }
    set {
      if cacheToken != 0 { cacheToken = 0 }
      let safe = newValue.isFinite ? max(newValue, 0.0) : 0.0
      if safe == 0.0 && cold.value?.extrasBox.isAllocated != true { return }
      cold.mutate(default: .empty) { box in
        box.extrasBox.mutate(default: .empty) { $0.virtualScrollBaseOffset = safe }
      }
    }
  }

  public var gridColumns: [GridTrack] {
    get { cold.value?.extrasBox.value?.gridColumns ?? [] }
    set {
      if cacheToken != 0 { cacheToken = 0 }
      if newValue.isEmpty && cold.value?.extrasBox.isAllocated != true { return }
      cold.mutate(default: .empty) { box in
        box.extrasBox.mutate(default: .empty) { $0.gridColumns = newValue }
      }
    }
  }

  public var gridRows: [GridTrack] {
    get { cold.value?.extrasBox.value?.gridRows ?? [] }
    set {
      if cacheToken != 0 { cacheToken = 0 }
      if newValue.isEmpty && cold.value?.extrasBox.isAllocated != true { return }
      cold.mutate(default: .empty) { box in
        box.extrasBox.mutate(default: .empty) { $0.gridRows = newValue }
      }
    }
  }

  public var customLayout: CustomLayoutBox? {
    get { cold.value?.extrasBox.value?.customLayout }
    set {
      if cacheToken != 0 { cacheToken = 0 }
      if newValue == nil && cold.value?.extrasBox.isAllocated != true { return }
      cold.mutate(default: .empty) { box in
        box.extrasBox.mutate(default: .empty) { $0.customLayout = newValue }
      }
    }
  }

  public var maskDescriptor: [NodeDescriptor] {
    get { cold.value?.extrasBox.value?.maskDescriptor ?? [] }
    set {
      if cacheToken != 0 { cacheToken = 0 }
      if newValue.isEmpty && cold.value?.extrasBox.isAllocated != true { return }
      cold.mutate(default: .empty) { box in
        box.extrasBox.mutate(default: .empty) { $0.maskDescriptor = newValue }
      }
    }
  }
}
