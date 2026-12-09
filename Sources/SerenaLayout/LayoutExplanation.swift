/// Structured diagnostic describing *why* a node received its computed `LayoutRect`.
///
/// Produced on demand from compact `BitwiseCopyable` records written during `computeLayout` so
/// agent inspection incurs zero `String` allocations or ARC traffic on the hot solver path.
public struct LayoutExplanation: Sendable, Equatable {
  public let nodeID: LayoutNodeID
  public let display: DisplayMode
  public let availableWidth: Float?
  public let availableHeight: Float?
  public let intrinsicSize: SIMD2<Float>
  public let clampedByMinMax: Bool
  public let flexDelta: Float
  public let finalRect: LayoutRect
  public let reason: String

  public init(
    nodeID: LayoutNodeID,
    display: DisplayMode,
    availableWidth: Float?,
    availableHeight: Float?,
    intrinsicSize: SIMD2<Float>,
    clampedByMinMax: Bool,
    flexDelta: Float,
    finalRect: LayoutRect,
    reason: String
  ) {
    self.nodeID = nodeID
    self.display = display
    self.availableWidth = availableWidth
    self.availableHeight = availableHeight
    self.intrinsicSize = intrinsicSize
    self.clampedByMinMax = clampedByMinMax
    self.flexDelta = flexDelta
    self.finalRect = finalRect
    self.reason = reason
  }
}

/// Compact bitflags recording why a node was sized and positioned as it was.
internal struct ExplanationFlags: OptionSet, BitwiseCopyable, Sendable, Equatable {
  internal let rawValue: UInt32

  internal static let displayNone = ExplanationFlags(rawValue: 1 << 0)
  internal static let absolutePositioned = ExplanationFlags(rawValue: 1 << 1)
  internal static let flexItem = ExplanationFlags(rawValue: 1 << 2)
  internal static let flexRowItem = ExplanationFlags(rawValue: 1 << 3)
  internal static let gridItem = ExplanationFlags(rawValue: 1 << 4)
  internal static let blockItem = ExplanationFlags(rawValue: 1 << 5)
  internal static let leafMeasured = ExplanationFlags(rawValue: 1 << 6)
  internal static let stretchedCrossAxis = ExplanationFlags(rawValue: 1 << 7)
  internal static let aspectRatioApplied = ExplanationFlags(rawValue: 1 << 8)
  internal static let wrappedFlexLine = ExplanationFlags(rawValue: 1 << 9)
  internal static let insetTop = ExplanationFlags(rawValue: 1 << 10)
  internal static let insetRight = ExplanationFlags(rawValue: 1 << 11)
  internal static let insetBottom = ExplanationFlags(rawValue: 1 << 12)
  internal static let insetLeft = ExplanationFlags(rawValue: 1 << 13)
  internal static let isRoot = ExplanationFlags(rawValue: 1 << 14)

  internal static let parentOwnedMask: ExplanationFlags = [
    .absolutePositioned,
    .flexItem,
    .flexRowItem,
    .gridItem,
    .blockItem,
    .stretchedCrossAxis,
    .wrappedFlexLine,
    .insetTop,
    .insetRight,
    .insetBottom,
    .insetLeft,
    .isRoot,
  ]
}

/// Zero-ARC POD record stored in `LayoutStore.explanations` during `computeLayout`.
internal struct ExplanationRecord: BitwiseCopyable, Sendable, Equatable {
  internal var valid: Bool
  internal var display: DisplayMode
  internal var availableWidth: Float
  internal var availableHeight: Float
  internal var intrinsicWidth: Float
  internal var intrinsicHeight: Float
  internal var clampedByMinMax: Bool
  internal var flexDelta: Float
  internal var finalRect: LayoutRect
  internal var flags: ExplanationFlags
  internal var gridColStart: UInt16
  internal var gridColSpan: UInt16
  internal var gridRowStart: UInt16
  internal var gridRowSpan: UInt16
  internal var flexLineIndex: UInt16

  internal static var empty: ExplanationRecord {
    ExplanationRecord(
      valid: false,
      display: .flex,
      availableWidth: .nan,
      availableHeight: .nan,
      intrinsicWidth: 0,
      intrinsicHeight: 0,
      clampedByMinMax: false,
      flexDelta: 0,
      finalRect: .zero,
      flags: [],
      gridColStart: 0,
      gridColSpan: 0,
      gridRowStart: 0,
      gridRowSpan: 0,
      flexLineIndex: 0
    )
  }

  internal func materialize(nodeID: LayoutNodeID) -> LayoutExplanation {
    LayoutExplanation(
      nodeID: nodeID,
      display: display,
      availableWidth: availableWidth.isNaN ? nil : availableWidth,
      availableHeight: availableHeight.isNaN ? nil : availableHeight,
      intrinsicSize: SIMD2(intrinsicWidth, intrinsicHeight),
      clampedByMinMax: clampedByMinMax,
      flexDelta: flexDelta,
      finalRect: finalRect,
      reason: buildReason()
    )
  }

  private func buildReason() -> String {
    if flags.contains(.displayNone) {
      return "display: none collapsed to zero"
    }

    var parts: [String] = []
    if flags.contains(.absolutePositioned) {
      parts.append(describeAbsolute())
    } else if flags.contains(.gridItem) {
      let colEnd = UInt32(gridColStart) + UInt32(gridColSpan)
      let rowEnd = UInt32(gridRowStart) + UInt32(gridRowSpan)
      parts.append("grid item (col \(gridColStart)..<\(colEnd), row \(gridRowStart)..<\(rowEnd))")
    } else if flags.contains(.flexItem) {
      let axis = flags.contains(.flexRowItem) ? "row" : "column"
      parts.append("flex \(axis) item")
    } else if flags.contains(.blockItem) {
      parts.append("block item")
    } else {
      parts.append(describeContainerRole())
    }

    if flexDelta.isFinite && abs(flexDelta) > 1e-4 {
      let verb = flexDelta > 0 ? "grew" : "shrank"
      let sign = flexDelta > 0 ? "+" : ""
      parts.append("\(verb) \(sign)\(formatTenths(flexDelta))pt")
    }
    if flags.contains(.wrappedFlexLine) {
      parts.append("wrapped line \(flexLineIndex)")
    }
    if flags.contains(.stretchedCrossAxis) {
      parts.append("stretched cross-axis")
    }
    if flags.contains(.leafMeasured) {
      parts.append("measured leaf")
    }
    if flags.contains(.aspectRatioApplied) {
      parts.append("aspectRatio applied")
    }
    if clampedByMinMax {
      parts.append("clamped by min/max")
    }
    return parts.joined(separator: "; ")
  }

  private func describeAbsolute() -> String {
    var edges: [String] = []
    if flags.contains(.insetTop) {
      edges.append("top")
    }
    if flags.contains(.insetRight) {
      edges.append("right")
    }
    if flags.contains(.insetBottom) {
      edges.append("bottom")
    }
    if flags.contains(.insetLeft) {
      edges.append("left")
    }
    if edges.isEmpty {
      return "absolute positioned (static fallback)"
    }
    return "absolute positioned via insets (\(edges.joined(separator: ", ")))"
  }

  private func describeContainerRole() -> String {
    let prefix = flags.contains(.isRoot) ? "root " : ""
    switch display {
    case .flex:
      return "\(prefix)flex container"
    case .grid:
      return "\(prefix)grid container"
    case .block:
      return "\(prefix)block container"
    case .custom:
      return "\(prefix)custom container"
    case .none:
      return "display: none collapsed to zero"
    }
  }

  private func formatTenths(_ value: Float) -> String {
    guard value.isFinite else {
      return "0"
    }
    let scaledFloat = (Double(value) * 10.0).rounded()
    let safeLimit = Double(Int64.max / 2)
    if !scaledFloat.isFinite || abs(scaledFloat) >= safeLimit {
      return "\(value)"
    }
    let scaled = Int64(scaledFloat)
    let sign = scaled < 0 ? "-" : ""
    let magnitude = scaled.magnitude
    let whole = magnitude / 10
    let tenths = magnitude % 10
    if tenths == 0 {
      return "\(sign)\(whole)"
    }
    return "\(sign)\(whole).\(tenths)"
  }
}
