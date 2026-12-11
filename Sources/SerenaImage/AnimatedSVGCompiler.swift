import SerenaCore

/// Errors thrown by `SMILIconCompiler` when a monochrome animated SVG exceeds safety bounds or is
/// structurally invalid.
public enum AnimatedSVGError: Error, Sendable, Equatable {
  case emptyInput
  case exceedsByteLimit(Int)
  case exceedsAnimationLimit(Int)
  case exceedsKeyframeLimit(Int)
  case invalidSVG(String)
}

/// Playback progression state of an `AnimatedSVGIcon` at a sampled timestamp.
public enum AnimatedIconFrameState: Sendable, Equatable {
  /// At least one continuous SMIL animation is actively interpolating at `timestamp`.
  case moving
  /// No continuous animation is active right now, but a scheduled `begin` or `.discrete` step
  /// transition occurs at the returned timestamp (in seconds).
  case waitingUntil(Double)
  /// All finite animations have completed (holding frozen final values if `fill="freeze"`).
  case finished
}

/// SMIL interpolation mode (`calcMode` attribute).
@frozen
package enum SMILCalcMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case linear = 0
  case discrete = 1
  case spline = 2
  case paced = 3
}

/// SMIL end-of-active-duration fill behavior (`fill` attribute).
@frozen
package enum SMILFillMode: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case remove = 0
  case freeze = 1
}

/// Supported `<animateTransform type="...">` transform kinds.
@frozen
package enum SMILTransformKind: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case translate = 0
  case scale = 1
  case rotate = 2
  case skewX = 3
  case skewY = 4

  internal var svgFunctionName: String {
    switch self {
    case .translate: return "translate"
    case .scale: return "scale"
    case .rotate: return "rotate"
    case .skewX: return "skewX"
    case .skewY: return "skewY"
    }
  }
}

/// Supported `<animate attributeName="...">` attributes.
@frozen
package enum SMILAttributeKind: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case opacity = 0
  case strokeDashoffset = 1
  case strokeDasharray = 2
}

/// Target channel animated by a `SMILAnimation`.
package enum SMILTargetKind: Sendable, Equatable, Hashable {
  case transform(SMILTransformKind, additive: Bool)
  case attribute(SMILAttributeKind)
}

/// Repeat count specification (`repeatCount="indefinite"` or a finite positive count).
package enum SMILRepeatCount: Sendable, Equatable, Hashable {
  case indefinite
  case finite(Double)
}

/// Cubic Bézier control points `(x1, y1, x2, y2)` parsed from `keySplines`.
@frozen
package struct SMILCubicSpline: BitwiseCopyable, Sendable, Equatable, Hashable {
  package let x1: Double
  package let y1: Double
  package let x2: Double
  package let y2: Double

  package init(x1: Double, y1: Double, x2: Double, y2: Double) {
    self.x1 = min(max(x1.isFinite ? x1 : 0.0, 0.0), 1.0)
    self.y1 = y1.isFinite ? y1 : 0.0
    self.x2 = min(max(x2.isFinite ? x2 : 1.0, 0.0), 1.0)
    self.y2 = y2.isFinite ? y2 : 1.0
  }

  package static let linear = Self(x1: 0.0, y1: 0.0, x2: 1.0, y2: 1.0)
}

/// Single compiled SMIL animation attached to a specific SVG element tag index.
package struct SMILAnimation: Sendable, Equatable {
  package let targetTagIndex: Int
  package let target: SMILTargetKind
  package let begin: Double
  package let duration: Double
  package let repeatCount: SMILRepeatCount
  package let calcMode: SMILCalcMode
  package let fill: SMILFillMode
  package let values: [[Float]]
  package let keyTimes: [Double]
  package let keySplines: [SMILCubicSpline]

  package init(
    targetTagIndex: Int,
    target: SMILTargetKind,
    begin: Double,
    duration: Double,
    repeatCount: SMILRepeatCount,
    calcMode: SMILCalcMode,
    fill: SMILFillMode,
    values: [[Float]],
    keyTimes: [Double],
    keySplines: [SMILCubicSpline]
  ) {
    self.targetTagIndex = targetTagIndex
    self.target = target
    self.begin = (begin.isFinite && begin >= 0.0) ? begin : 0.0
    self.duration = (duration.isFinite && duration > 1e-4) ? duration : 1.0
    self.repeatCount = repeatCount
    self.calcMode = calcMode
    self.fill = fill
    self.values = values
    if keyTimes.count == values.count && SMILIconCompiler.isMonotoneNonDecreasing(keyTimes) {
      self.keyTimes = keyTimes
    } else if values.count <= 1 {
      self.keyTimes = values.isEmpty ? [] : [0.0]
    } else {
      let denom = Double(calcMode == .discrete ? values.count : (values.count - 1))
      self.keyTimes = (0..<values.count).map { Double($0) / max(denom, 1.0) }
    }
    self.keySplines = keySplines
  }

  /// Active end timestamp (`.infinity` for `.indefinite` repeat).
  package var activeEnd: Double {
    switch repeatCount {
    case .indefinite:
      return .infinity
    case .finite(let count):
      return begin + duration * count
    }
  }
}

/// Bounded SMIL SVG icon compiler enforcing `maxSVGBytes = 32_768`, `maxAnimations = 16`, and
/// `maxKeyframeValues = 32`.
public enum SMILIconCompiler {
  package static let maxSVGBytes = 32_768
  package static let maxAnimations = 16
  package static let maxKeyframeValues = 32

  /// Compiles UTF-8 SVG markup into a bounded `AnimatedSVGIcon`.
  public static func compile(_ svgMarkup: String) throws(AnimatedSVGError) -> AnimatedSVGIcon {
    try compile(Array(svgMarkup.utf8))
  }

  /// Compiles raw UTF-8 SVG bytes into a bounded `AnimatedSVGIcon`.
  public static func compile(_ bytes: [UInt8]) throws(AnimatedSVGError) -> AnimatedSVGIcon {
    guard !bytes.isEmpty else { throw .emptyInput }
    guard bytes.count <= maxSVGBytes else { throw .exceedsByteLimit(bytes.count) }

    let rawTags: [SVGRasterizer.XMLTag]
    do {
      rawTags = try SVGRasterizer.scanTags(bytes)
    } catch {
      throw .invalidSVG("Malformed SVG XML structure")
    }
    guard rawTags.contains(where: { !$0.isClosing && $0.name == "svg" }) else {
      throw .invalidSVG("Missing <svg> root element")
    }

    var baseTags: [SVGRasterizer.XMLTag] = []
    baseTags.reserveCapacity(rawTags.count)
    var openBaseTagStack: [Int] = []
    var openSMILDepth = 0
    var animations: [SMILAnimation] = []

    for tag in rawTags {
      if tag.name == "animate" || tag.name == "animatetransform" {
        if tag.isClosing {
          if openSMILDepth > 0 { openSMILDepth -= 1 }
          continue
        }
        if !tag.isSelfClosing { openSMILDepth += 1 }
        if let parentTagIdx = openBaseTagStack.last {
          if let compiled = try compileSMILTag(tag, parentTagIndex: parentTagIdx) {
            animations.append(compiled)
            if animations.count > maxAnimations {
              throw .exceedsAnimationLimit(animations.count)
            }
          }
        }
        continue
      }
      if openSMILDepth > 0 { continue }

      if tag.isClosing {
        if !openBaseTagStack.isEmpty { openBaseTagStack.removeLast() }
        baseTags.append(tag)
      } else {
        let baseIdx = baseTags.count
        baseTags.append(tag)
        if !tag.isSelfClosing {
          openBaseTagStack.append(baseIdx)
        }
      }
    }

    return AnimatedSVGIcon(
      sourceHash: fnv1a64(bytes),
      baseTags: baseTags,
      animations: animations
    )
  }

  private static func compileSMILTag(
    _ tag: SVGRasterizer.XMLTag,
    parentTagIndex: Int
  ) throws(AnimatedSVGError) -> SMILAnimation? {
    let attrs = tag.attributes
    guard let target = parseTargetKind(tagName: tag.name, attributes: attrs) else {
      return nil
    }
    guard let dur = attrs["dur"].flatMap(parseClockSeconds), dur > 1e-4 && dur.isFinite else {
      return nil
    }
    let begin = max(attrs["begin"].flatMap(parseClockSeconds) ?? 0.0, 0.0)
    let repeatCount = parseRepeatCount(attrs["repeatcount"])
    let calcMode = parseCalcMode(attrs["calcmode"])
    let fill = parseFillMode(attrs["fill"])
    let values = try parseKeyframeValues(attributes: attrs, target: target)
    guard !values.isEmpty else { return nil }

    let keyTimes = resolveKeyTimes(
      raw: attrs["keytimes"], count: values.count, calcMode: calcMode
    )
    let keySplines = resolveKeySplines(
      raw: attrs["keysplines"], segmentCount: max(values.count - 1, 0))
    return SMILAnimation(
      targetTagIndex: parentTagIndex,
      target: target,
      begin: begin,
      duration: dur,
      repeatCount: repeatCount,
      calcMode: calcMode,
      fill: fill,
      values: values,
      keyTimes: keyTimes,
      keySplines: keySplines
    )
  }

  private static func parseTargetKind(
    tagName: String,
    attributes attrs: [String: String]
  ) -> SMILTargetKind? {
    if tagName == "animatetransform" {
      let typeRaw = (attrs["type"] ?? "translate").trimmingASCIIWhitespace().lowercased()
      let additive =
        (attrs["additive"] ?? "replace").trimmingASCIIWhitespace().lowercased() == "sum"
      switch typeRaw {
      case "translate": return .transform(.translate, additive: additive)
      case "scale": return .transform(.scale, additive: additive)
      case "rotate": return .transform(.rotate, additive: additive)
      case "skewx": return .transform(.skewX, additive: additive)
      case "skewy": return .transform(.skewY, additive: additive)
      default: return nil
      }
    }
    let attrName = (attrs["attributename"] ?? "").trimmingASCIIWhitespace().lowercased()
    switch attrName {
    case "opacity": return .attribute(.opacity)
    case "stroke-dashoffset": return .attribute(.strokeDashoffset)
    case "stroke-dasharray": return .attribute(.strokeDasharray)
    default: return nil
    }
  }

  private static func parseKeyframeValues(
    attributes attrs: [String: String],
    target: SMILTargetKind
  ) throws(AnimatedSVGError) -> [[Float]] {
    var frames: [[Float]] = []
    if let rawValues = attrs["values"] {
      let parts = rawValues.split(separator: ";", omittingEmptySubsequences: true)
      if parts.count > maxKeyframeValues {
        throw .exceedsKeyframeLimit(parts.count)
      }
      for part in parts {
        let nums = SVGRasterizer.parseNumberList(String(part))
        if !nums.isEmpty {
          frames.append(normalizeFrameNumbers(nums, for: target))
        }
      }
    } else if let fromRaw = attrs["from"], let toRaw = attrs["to"] {
      let a = SVGRasterizer.parseNumberList(fromRaw)
      let b = SVGRasterizer.parseNumberList(toRaw)
      if !a.isEmpty && !b.isEmpty {
        frames.append(normalizeFrameNumbers(a, for: target))
        frames.append(normalizeFrameNumbers(b, for: target))
      }
    } else if let toRaw = attrs["to"] {
      let b = SVGRasterizer.parseNumberList(toRaw)
      if !b.isEmpty {
        let start = defaultStartValue(for: target, matching: b)
        frames.append(start)
        frames.append(normalizeFrameNumbers(b, for: target))
      }
    }
    guard frames.count <= maxKeyframeValues else {
      throw .exceedsKeyframeLimit(frames.count)
    }
    return padKeyframeTuples(frames, for: target)
  }

  private static func normalizeFrameNumbers(
    _ nums: [Float],
    for target: SMILTargetKind
  ) -> [Float] {
    let finite = nums.map { $0.isFinite ? $0 : 0.0 }
    switch target {
    case .transform(.translate, _):
      return [finite[0], finite.count >= 2 ? finite[1] : 0.0]
    case .transform(.scale, _):
      return [finite[0], finite.count >= 2 ? finite[1] : finite[0]]
    case .transform(.rotate, _):
      if finite.count >= 3 {
        return [finite[0], finite[1], finite[2]]
      }
      return [finite[0]]
    case .transform(.skewX, _), .transform(.skewY, _),
      .attribute(.opacity), .attribute(.strokeDashoffset):
      return [finite[0]]
    case .attribute(.strokeDasharray):
      return finite.map { max($0, 0.0) }
    }
  }

  private static func defaultStartValue(
    for target: SMILTargetKind,
    matching targetFrame: [Float]
  ) -> [Float] {
    switch target {
    case .transform(.scale, _): return [1.0, 1.0]
    case .attribute(.opacity): return [1.0]
    default: return [Float](repeating: 0.0, count: max(targetFrame.count, 1))
    }
  }

  private static func padKeyframeTuples(
    _ frames: [[Float]],
    for target: SMILTargetKind
  ) -> [[Float]] {
    guard !frames.isEmpty else { return [] }
    let maxLen = frames.map(\.count).max() ?? 1
    return frames.map { frame in
      if frame.count == maxLen { return frame }
      var padded = frame
      while padded.count < maxLen {
        switch target {
        case .transform(.scale, _):
          padded.append(frame.first ?? 1.0)
        default:
          padded.append(0.0)
        }
      }
      return padded
    }
  }

  internal static func parseClockSeconds(_ raw: String) -> Double? {
    let trimmed = raw.trimmingASCIIWhitespace().lowercased()
    guard !trimmed.isEmpty else { return nil }
    if trimmed.hasSuffix("ms") {
      guard let ms = Double(trimmed.dropLast(2)), ms.isFinite else { return nil }
      return ms * 0.001
    }
    if trimmed.hasSuffix("s") {
      guard let sec = Double(trimmed.dropLast(1)), sec.isFinite else { return nil }
      return sec
    }
    if trimmed.hasSuffix("min") {
      guard let mins = Double(trimmed.dropLast(3)), mins.isFinite else { return nil }
      return mins * 60.0
    }
    guard let sec = Double(trimmed), sec.isFinite else { return nil }
    return sec
  }

  private static func parseRepeatCount(_ raw: String?) -> SMILRepeatCount {
    guard let raw else { return .finite(1.0) }
    let trimmed = raw.trimmingASCIIWhitespace().lowercased()
    if trimmed == "indefinite" { return .indefinite }
    if let n = Double(trimmed), n.isFinite && n > 0.0 {
      return .finite(n)
    }
    return .finite(1.0)
  }

  private static func parseCalcMode(_ raw: String?) -> SMILCalcMode {
    switch (raw ?? "linear").trimmingASCIIWhitespace().lowercased() {
    case "discrete": return .discrete
    case "spline": return .spline
    case "paced": return .paced
    default: return .linear
    }
  }

  private static func parseFillMode(_ raw: String?) -> SMILFillMode {
    let trimmed = (raw ?? "remove").trimmingASCIIWhitespace().lowercased()
    return trimmed == "freeze" ? .freeze : .remove
  }

  private static func resolveKeyTimes(
    raw: String?,
    count: Int,
    calcMode: SMILCalcMode
  ) -> [Double] {
    guard count > 1 else { return [0.0] }
    if let raw {
      let parsed = raw.split(separator: ";").compactMap {
        Double(String($0).trimmingASCIIWhitespace())
      }.filter { $0.isFinite && $0 >= 0.0 && $0 <= 1.0 }
      if parsed.count == count && isMonotoneNonDecreasing(parsed) {
        return parsed
      }
    }
    let denom = Double(calcMode == .discrete ? count : (count - 1))
    return (0..<count).map { Double($0) / max(denom, 1.0) }
  }

  private static func resolveKeySplines(raw: String?, segmentCount: Int) -> [SMILCubicSpline] {
    guard segmentCount > 0 else { return [] }
    if let raw {
      let parts = raw.split(separator: ";", omittingEmptySubsequences: true)
      if parts.count == segmentCount {
        var splines: [SMILCubicSpline] = []
        splines.reserveCapacity(segmentCount)
        var valid = true
        for part in parts {
          let nums = SVGRasterizer.parseNumberList(String(part))
          if nums.count >= 4 {
            splines.append(
              SMILCubicSpline(
                x1: Double(nums[0]), y1: Double(nums[1]),
                x2: Double(nums[2]), y2: Double(nums[3])
              )
            )
          } else {
            valid = false
            break
          }
        }
        if valid { return splines }
      }
    }
    return [SMILCubicSpline](repeating: .linear, count: segmentCount)
  }

  internal static func isMonotoneNonDecreasing(_ values: [Double]) -> Bool {
    guard values.count >= 2 else { return true }
    for idx in 1..<values.count where values[idx] < values[idx - 1] {
      return false
    }
    return true
  }

  internal static func fnv1a64(_ bytes: [UInt8]) -> UInt64 {
    var hash: UInt64 = 14_695_981_039_346_656_037
    for byte in bytes {
      hash ^= UInt64(byte)
      hash &*= 1_099_511_628_211
    }
    return hash
  }
}
