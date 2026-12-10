/// Internal `BitwiseCopyable` solve inputs/results, Taffy-style `mixed_cache_key` matching, and
/// 9-slot Second-Chance Clock Cache (`MeasureCache`) for `LayoutStore`.

internal enum RunMode: UInt8, BitwiseCopyable, Sendable, Equatable {
  case computeSize = 0
  case performLayout = 1
}

/// Precomputed per-slot style flags avoiding redundant cache-key comparisons on non-percentage
/// and fixed-dimension nodes.
internal struct StyleCacheFlags: OptionSet, BitwiseCopyable, Sendable, Equatable {
  internal let rawValue: UInt8

  internal static let hasPercentWidth = StyleCacheFlags(rawValue: 1 << 0)
  internal static let hasPercentHeight = StyleCacheFlags(rawValue: 1 << 1)
  internal static let fixedPointsWidth = StyleCacheFlags(rawValue: 1 << 2)
  internal static let fixedPointsHeight = StyleCacheFlags(rawValue: 1 << 3)

  internal static func compute(for style: CompactStyle) -> StyleCacheFlags {
    var flags: StyleCacheFlags = []
    if style.width.isPercent || style.minWidth.isPercent || style.maxWidth.isPercent {
      flags.insert(.hasPercentWidth)
    }
    if style.height.isPercent || style.minHeight.isPercent || style.maxHeight.isPercent {
      flags.insert(.hasPercentHeight)
    }
    if style.display != .custom && style.width.isFinitePoints {
      flags.insert(.fixedPointsWidth)
    }
    if style.display != .custom && style.height.isFinitePoints {
      flags.insert(.fixedPointsHeight)
    }
    return flags
  }
}

internal struct SolveInput: BitwiseCopyable, Sendable {
  internal var knownWidth: Float?
  internal var knownHeight: Float?
  internal var availableWidth: AvailableSpace
  internal var availableHeight: AvailableSpace
  internal var parentInnerWidth: Float?
  internal var parentInnerHeight: Float?
  internal var runMode: RunMode
  internal var isRoot: Bool
}

/// 4-byte aligned solve outcome (`28` bytes) avoiding 8-byte SIMD padding overhead inside caches.
internal struct SolveResult: BitwiseCopyable, Sendable {
  private static let flagClamped: UInt8 = 1 << 0
  private static let flagAspectRatio: UInt8 = 1 << 1
  private static let flagLeafMeasured: UInt8 = 1 << 2

  internal var sizeX: Float
  internal var sizeY: Float
  internal var intrinsicWidth: Float
  internal var intrinsicHeight: Float
  internal var rawFirstBaseline: Float
  internal var rawLastBaseline: Float
  internal var flags: UInt8

  internal init(
    size: SIMD2<Float>,
    intrinsicSize: SIMD2<Float>,
    clampedByMinMax: Bool,
    aspectRatioApplied: Bool,
    leafMeasured: Bool,
    firstBaseline: Float? = nil,
    lastBaseline: Float? = nil
  ) {
    self.sizeX = size.x
    self.sizeY = size.y
    self.intrinsicWidth = intrinsicSize.x
    self.intrinsicHeight = intrinsicSize.y
    self.rawFirstBaseline = (firstBaseline?.isFinite == true) ? (firstBaseline ?? .nan) : .nan
    self.rawLastBaseline = (lastBaseline?.isFinite == true) ? (lastBaseline ?? .nan) : .nan
    var bits: UInt8 = 0
    if clampedByMinMax { bits |= Self.flagClamped }
    if aspectRatioApplied { bits |= Self.flagAspectRatio }
    if leafMeasured { bits |= Self.flagLeafMeasured }
    self.flags = bits
  }

  internal init(
    sizeX: Float,
    sizeY: Float,
    intrinsicWidth: Float,
    intrinsicHeight: Float,
    rawFirstBaseline: Float,
    rawLastBaseline: Float,
    flags: UInt8
  ) {
    self.sizeX = sizeX
    self.sizeY = sizeY
    self.intrinsicWidth = intrinsicWidth
    self.intrinsicHeight = intrinsicHeight
    self.rawFirstBaseline = rawFirstBaseline
    self.rawLastBaseline = rawLastBaseline
    self.flags = flags
  }

  internal var size: SIMD2<Float> {
    get { SIMD2(sizeX, sizeY) }
    set {
      sizeX = newValue.x
      sizeY = newValue.y
    }
  }

  internal var intrinsicSize: SIMD2<Float> {
    get { SIMD2(intrinsicWidth, intrinsicHeight) }
    set {
      intrinsicWidth = newValue.x
      intrinsicHeight = newValue.y
    }
  }

  internal var clampedByMinMax: Bool {
    (flags & Self.flagClamped) != 0
  }

  internal var aspectRatioApplied: Bool {
    (flags & Self.flagAspectRatio) != 0
  }

  internal var leafMeasured: Bool {
    (flags & Self.flagLeafMeasured) != 0
  }

  internal var firstBaseline: Float? {
    rawFirstBaseline.isFinite ? rawFirstBaseline : nil
  }

  internal var lastBaseline: Float? {
    rawLastBaseline.isFinite ? rawLastBaseline : nil
  }

  internal static var zero: SolveResult {
    SolveResult(
      size: .zero,
      intrinsicSize: .zero,
      clampedByMinMax: false,
      aspectRatioApplied: false,
      leafMeasured: false
    )
  }
}

/// Compact 52-byte (`align == 4`) cached solve entry packing `meta` and `resultFlags` together.
internal struct CacheEntry: BitwiseCopyable, Sendable {
  private static let bitValid: UInt8 = 1 << 0
  private static let bitIsRoot: UInt8 = 1 << 1
  private static let availWShift: UInt8 = 2
  private static let availHShift: UInt8 = 4
  private static let tagMask: UInt8 = 0b11
  private static let tagDefinite: UInt8 = 0
  private static let tagMinContent: UInt8 = 1
  private static let tagMaxContent: UInt8 = 2

  internal var knownWidth: Float
  internal var knownHeight: Float
  internal var availableWidth: Float
  internal var availableHeight: Float
  internal var parentInnerWidth: Float
  internal var parentInnerHeight: Float
  internal var resultSizeX: Float
  internal var resultSizeY: Float
  internal var resultIntrinsicW: Float
  internal var resultIntrinsicH: Float
  internal var resultFirstBaseline: Float
  internal var resultLastBaseline: Float
  internal var meta: UInt8
  internal var resultFlags: UInt8

  internal var valid: Bool {
    get { (meta & Self.bitValid) != 0 }
    set {
      if newValue {
        meta |= Self.bitValid
      } else {
        meta &= ~Self.bitValid
      }
    }
  }

  internal var result: SolveResult {
    SolveResult(
      sizeX: resultSizeX,
      sizeY: resultSizeY,
      intrinsicWidth: resultIntrinsicW,
      intrinsicHeight: resultIntrinsicH,
      rawFirstBaseline: resultFirstBaseline,
      rawLastBaseline: resultLastBaseline,
      flags: resultFlags
    )
  }

  internal static var empty: CacheEntry {
    CacheEntry(
      knownWidth: .nan,
      knownHeight: .nan,
      availableWidth: .nan,
      availableHeight: .nan,
      parentInnerWidth: .nan,
      parentInnerHeight: .nan,
      resultSizeX: 0,
      resultSizeY: 0,
      resultIntrinsicW: 0,
      resultIntrinsicH: 0,
      resultFirstBaseline: .nan,
      resultLastBaseline: .nan,
      meta: 0,
      resultFlags: 0
    )
  }

  internal func reconstructedInput(runMode: RunMode) -> SolveInput {
    let wTag = (meta >> Self.availWShift) & Self.tagMask
    let hTag = (meta >> Self.availHShift) & Self.tagMask
    return SolveInput(
      knownWidth: knownWidth.isNaN ? nil : knownWidth,
      knownHeight: knownHeight.isNaN ? nil : knownHeight,
      availableWidth: Self.decodeAvailable(tag: wTag, value: availableWidth),
      availableHeight: Self.decodeAvailable(tag: hTag, value: availableHeight),
      parentInnerWidth: parentInnerWidth.isNaN ? nil : parentInnerWidth,
      parentInnerHeight: parentInnerHeight.isNaN ? nil : parentInnerHeight,
      runMode: runMode,
      isRoot: (meta & Self.bitIsRoot) != 0
    )
  }

  /// Taffy-style `mixed_cache_key` match:
  /// - When `knownWidth != nil` (or fixed `.points` width), ignores `availableWidth`.
  /// - When `knownHeight != nil` (or fixed `.points` height), ignores `availableHeight`.
  /// - Ignores `parentInnerWidth`/`parentInnerHeight` unless the slot uses percentage sizing on
  ///   that axis.
  internal func matches(_ input: borrowing SolveInput, styleFlags: StyleCacheFlags) -> Bool {
    let isValid = (meta & Self.bitValid) != 0
    let cachedRoot = (meta & Self.bitIsRoot) != 0
    guard isValid, cachedRoot == input.isRoot else {
      return false
    }
    guard Self.matchOptional(knownWidth, input.knownWidth),
      Self.matchOptional(knownHeight, input.knownHeight)
    else {
      return false
    }
    let ignoreAvailW = (input.knownWidth != nil) || styleFlags.contains(.fixedPointsWidth)
    if !ignoreAvailW {
      let tag = (meta >> Self.availWShift) & Self.tagMask
      guard
        Self.matchAvailable(tag: tag, cachedValue: availableWidth, incoming: input.availableWidth)
      else {
        return false
      }
    }
    let ignoreAvailH = (input.knownHeight != nil) || styleFlags.contains(.fixedPointsHeight)
    if !ignoreAvailH {
      let tag = (meta >> Self.availHShift) & Self.tagMask
      guard
        Self.matchAvailable(tag: tag, cachedValue: availableHeight, incoming: input.availableHeight)
      else {
        return false
      }
    }
    if styleFlags.contains(.hasPercentWidth),
      !Self.matchOptional(parentInnerWidth, input.parentInnerWidth)
    {
      return false
    }
    if styleFlags.contains(.hasPercentHeight),
      !Self.matchOptional(parentInnerHeight, input.parentInnerHeight)
    {
      return false
    }
    return true
  }

  internal mutating func store(input: borrowing SolveInput, result: SolveResult) {
    guard Self.areInputsCacheable(input) else {
      meta = 0
      return
    }
    let (wTag, wVal) = Self.encodeAvailable(input.availableWidth)
    let (hTag, hVal) = Self.encodeAvailable(input.availableHeight)
    knownWidth = input.knownWidth ?? .nan
    knownHeight = input.knownHeight ?? .nan
    availableWidth = wVal
    availableHeight = hVal
    parentInnerWidth = input.parentInnerWidth ?? .nan
    parentInnerHeight = input.parentInnerHeight ?? .nan
    resultSizeX = result.sizeX
    resultSizeY = result.sizeY
    resultIntrinsicW = result.intrinsicWidth
    resultIntrinsicH = result.intrinsicHeight
    resultFirstBaseline = result.rawFirstBaseline
    resultLastBaseline = result.rawLastBaseline
    resultFlags = result.flags
    meta =
      Self.bitValid
      | (input.isRoot ? Self.bitIsRoot : 0)
      | (wTag << Self.availWShift)
      | (hTag << Self.availHShift)
  }

  private static func encodeAvailable(_ space: AvailableSpace) -> (UInt8, Float) {
    switch space {
    case .definite(let v):
      return (tagDefinite, max(0, v))
    case .minContent:
      return (tagMinContent, .nan)
    case .maxContent:
      return (tagMaxContent, .nan)
    }
  }

  private static func decodeAvailable(tag: UInt8, value: Float) -> AvailableSpace {
    switch tag {
    case tagMinContent:
      return .minContent
    case tagMaxContent:
      return .maxContent
    default:
      return value.isFinite ? .definite(max(0, value)) : .maxContent
    }
  }

  private static func matchAvailable(
    tag: UInt8,
    cachedValue: Float,
    incoming: AvailableSpace
  ) -> Bool {
    switch incoming {
    case .definite(let value):
      return tag == tagDefinite && value.isFinite && cachedValue == max(0, value)
    case .minContent:
      return tag == tagMinContent
    case .maxContent:
      return tag == tagMaxContent
    }
  }

  internal static func areInputsCacheable(_ input: borrowing SolveInput) -> Bool {
    guard isOptionalFinite(input.knownWidth),
      isOptionalFinite(input.knownHeight),
      isAvailableValid(input.availableWidth),
      isAvailableValid(input.availableHeight),
      isOptionalFinite(input.parentInnerWidth),
      isOptionalFinite(input.parentInnerHeight)
    else {
      return false
    }
    return true
  }

  private static func isAvailableValid(_ space: AvailableSpace) -> Bool {
    if case .definite(let value) = space {
      return value.isFinite
    }
    return true
  }

  private static func isOptionalFinite(_ value: Float?) -> Bool {
    guard let value else { return true }
    return value.isFinite
  }

  private static func matchOptional(_ cached: Float, _ incoming: Float?) -> Bool {
    switch incoming {
    case .none:
      return cached.isNaN
    case .some(let value):
      return value.isFinite && !cached.isNaN && cached == value
    }
  }
}

/// Overflow storage holding slots `2..<9` of a node's 9-slot Second-Chance Clock Cache, allocated
/// lazily only when a node receives more than 2 distinct `computeSize` probes.
internal struct MeasureCacheOverflow: BitwiseCopyable, Sendable {
  internal static let slotCount = 7

  internal var entries: InlineArray<7, CacheEntry>

  internal static var empty: Self {
    Self(entries: InlineArray(repeating: .empty))
  }
}

/// Compact 2-tier 9-slot Second-Chance Clock Cache storing the first 2 probe slots inline
/// (`112` bytes) and spilling slots `2..<9` into a lazy `MeasureCacheOverflow` arena only when
/// needed.
internal struct MeasureCache: BitwiseCopyable, Sendable {
  internal static let inlineCapacity = 2
  internal static let capacity = 9
  private static let fullMask: UInt16 = (UInt16(1) << 9) &- 1

  internal var inlineEntries: InlineArray<2, CacheEntry>
  internal var overflowIndex: UInt32
  internal var validMask: UInt16
  internal var referencedMask: UInt16
  internal var clockHand: UInt8

  internal static var empty: Self {
    Self(
      inlineEntries: InlineArray(repeating: .empty),
      overflowIndex: LayoutStore.noIndex,
      validMask: 0,
      referencedMask: 0,
      clockHand: 0
    )
  }

  internal mutating func lookup(
    _ input: borrowing SolveInput,
    styleFlags: StyleCacheFlags,
    overflows: borrowing UniqueArray<MeasureCacheOverflow>
  ) -> SolveResult? {
    var mask = validMask
    guard mask != 0 else { return nil }
    while mask != 0 {
      let i = mask.trailingZeroBitCount
      mask &= mask &- 1
      let matched: Bool
      let result: SolveResult
      if i < Self.inlineCapacity {
        matched = inlineEntries[i].matches(input, styleFlags: styleFlags)
        result = inlineEntries[i].result
      } else if overflowIndex != LayoutStore.noIndex {
        let entry = overflows[Int(overflowIndex)].entries[i - Self.inlineCapacity]
        matched = entry.matches(input, styleFlags: styleFlags)
        result = entry.result
      } else {
        matched = false
        result = .zero
      }
      if matched {
        referencedMask |= UInt16(1) << i
        return result
      }
    }
    return nil
  }

  internal mutating func store(
    input: borrowing SolveInput,
    styleFlags: StyleCacheFlags,
    result: SolveResult,
    overflows: inout UniqueArray<MeasureCacheOverflow>,
    freeOverflows: inout UniqueArray<UInt32>
  ) {
    guard CacheEntry.areInputsCacheable(input) else {
      return
    }
    var mask = validMask
    while mask != 0 {
      let i = mask.trailingZeroBitCount
      mask &= mask &- 1
      if matchesEntry(at: i, input: input, styleFlags: styleFlags, overflows: overflows) {
        writeEntry(
          at: i, input: input, result: result,
          overflows: &overflows, freeOverflows: &freeOverflows
        )
        referencedMask |= UInt16(1) << i
        return
      }
    }
    if validMask != Self.fullMask {
      let slot = (~validMask & Self.fullMask).trailingZeroBitCount
      let bit = UInt16(1) << slot
      writeEntry(
        at: slot, input: input, result: result,
        overflows: &overflows, freeOverflows: &freeOverflows
      )
      validMask |= bit
      referencedMask &= ~bit
      return
    }
    var hand = Int(clockHand) % Self.capacity
    for _ in 0..<(Self.capacity * 2) {
      let bit = UInt16(1) << hand
      if (referencedMask & bit) == 0 {
        writeEntry(
          at: hand, input: input, result: result,
          overflows: &overflows, freeOverflows: &freeOverflows
        )
        clockHand = UInt8((hand + 1) % Self.capacity)
        return
      }
      referencedMask &= ~bit
      hand = (hand + 1) % Self.capacity
    }
    let bit = UInt16(1) << hand
    writeEntry(
      at: hand, input: input, result: result,
      overflows: &overflows, freeOverflows: &freeOverflows
    )
    referencedMask &= ~bit
    clockHand = UInt8((hand + 1) % Self.capacity)
  }

  internal mutating func invalidate() {
    validMask = 0
    referencedMask = 0
    clockHand = 0
  }

  private func matchesEntry(
    at index: Int,
    input: borrowing SolveInput,
    styleFlags: StyleCacheFlags,
    overflows: borrowing UniqueArray<MeasureCacheOverflow>
  ) -> Bool {
    if index < Self.inlineCapacity {
      return inlineEntries[index].matches(input, styleFlags: styleFlags)
    }
    guard overflowIndex != LayoutStore.noIndex else { return false }
    return overflows[Int(overflowIndex)].entries[index - Self.inlineCapacity].matches(
      input, styleFlags: styleFlags
    )
  }

  private mutating func writeEntry(
    at index: Int,
    input: borrowing SolveInput,
    result: SolveResult,
    overflows: inout UniqueArray<MeasureCacheOverflow>,
    freeOverflows: inout UniqueArray<UInt32>
  ) {
    if index < Self.inlineCapacity {
      inlineEntries[index].store(input: input, result: result)
      return
    }
    let ovIdx: Int
    if overflowIndex != LayoutStore.noIndex {
      ovIdx = Int(overflowIndex)
    } else if let reused = freeOverflows.popLast() {
      overflowIndex = reused
      ovIdx = Int(reused)
      overflows[ovIdx] = .empty
    } else {
      let next = UInt32(overflows.count)
      overflows.append(.empty)
      overflowIndex = next
      ovIdx = Int(next)
    }
    overflows[ovIdx].entries[index - Self.inlineCapacity].store(input: input, result: result)
  }
}
