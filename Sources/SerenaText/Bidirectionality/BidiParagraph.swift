/// Bidi_Class values in the encoding used by `BidiData.ranges`.
enum BidiClass: UInt8, BitwiseCopyable, Sendable {
  case l, r, al, en, es, et, an, cs, nsm, bn, b, s, ws, on
  case lre, lro, rle, rlo, pdf, lri, rli, fsi, pdi

  init(_ scalar: Unicode.Scalar) {
    let table = BidiData.ranges
    var low = 0
    var high = table.count
    while high - low > 1 {
      let mid = (high + low) / 2
      if table[mid] >> 5 <= scalar.value {
        low = mid
      } else {
        high = mid
      }
    }
    self = BidiClass(rawValue: UInt8(table[low] & 31)) ?? .l
  }

  static func direction(_ level: UInt8) -> Self { level.isMultiple(of: 2) ? .l : .r }

  var isIsolate: Bool { self == .lri || self == .rli || self == .fsi }
  var removed: Bool {
    self == .bn || (BidiClass.lre.rawValue...BidiClass.pdf.rawValue).contains(rawValue)
  }

  var strong: TextDirection? {
    switch self {
    case .l: .ltr
    case .r, .al: .rtl
    default: nil
    }
  }
}

/// UAX #9, revision 51. One paragraph, indexed by scalar, in logical order.
struct BidiParagraph {
  let scalars: [Unicode.Scalar]
  let original: [BidiClass]
  let base: UInt8
  var types: [BidiClass]
  var levels: [UInt8]

  init(_ scalars: [Unicode.Scalar], requested: BaseDirection) {
    self.scalars = scalars
    original = scalars.map(BidiClass.init)
    types = original
    switch requested {
    case .auto: base = Self.firstStrong(original) == .rtl ? 1 : 0
    case .ltr: base = 0
    case .rtl: base = 1
    }
    levels = Array(repeating: base, count: scalars.count)
    if base == 0, original.allSatisfy({ $0.rawValue <= BidiClass.on.rawValue && !$0.needsRTL }) {
      return
    }
    let matches = matchIsolates()
    resolveExplicit()
    resolveSequences(matches: matches)
    // X9 characters are not reordered independently. Keep joining controls with their base.
    for i in original.indices where original[i].removed {
      levels[i] = i == 0 ? base : levels[i - 1]
    }
  }

  /// P2–P3: isolates never contribute to the surrounding paragraph's direction.
  static func firstStrong(_ classes: some Sequence<BidiClass>) -> TextDirection? {
    var depth = 0
    for type in classes {
      if type == .b { break }
      if type.isIsolate { depth += 1 }
      if type == .pdi { depth = max(0, depth - 1) }
      if depth == 0, let strong = type.strong { return strong }
    }
    return nil
  }

  /// BD9, X5c. Determine each FSI's first strong character in one pass, even under deep nesting.
  private mutating func matchIsolates() -> [Int: Int] {
    var stack: [Int] = []
    var matches: [Int: Int] = [:]
    for i in original.indices {
      let type = original[i]
      if type.isIsolate {
        stack.append(i)
      } else if type == .pdi, let start = stack.popLast() {
        matches[start] = i
      } else if let strong = type.strong, let start = stack.last, types[start] == .fsi {
        types[start] = strong == .rtl ? .rli : .lri
      }
    }
    return matches
  }

  private struct Status {
    var level: UInt8
    var override: BidiClass?
    var isolate: Bool
  }

  /// X1–X8. Overflow embeddings and isolates have different termination rules.
  private mutating func resolveExplicit() {
    var stack = [Status(level: base, override: nil, isolate: false)]
    var overflowIsolates = 0
    var overflowEmbeddings = 0
    var validIsolates = 0
    for i in types.indices {
      let current = stack[stack.count - 1]
      let type = types[i]
      levels[i] = current.level
      switch type {
      case .lre, .rle, .lro, .rlo, .lri, .rli, .fsi:
        if type.isIsolate, let override = current.override { types[i] = override }
        let right = type == .rle || type == .rlo || type == .rli
        let next = right ? (current.level + 1) | 1 : (current.level + 2) & ~1
        if next <= 125 && overflowIsolates == 0 && overflowEmbeddings == 0 {
          var override: BidiClass?
          if type == .rlo { override = .r }
          if type == .lro { override = .l }
          if type.isIsolate { validIsolates += 1 }
          stack.append(Status(level: next, override: override, isolate: type.isIsolate))
        } else if type.isIsolate {
          overflowIsolates += 1
        } else if overflowIsolates == 0 {
          overflowEmbeddings += 1
        }
      case .pdi:
        if overflowIsolates > 0 {
          overflowIsolates -= 1
        } else if validIsolates > 0 {
          overflowEmbeddings = 0
          while !stack.removeLast().isolate {}
          validIsolates -= 1
        }
        let resumed = stack[stack.count - 1]
        levels[i] = resumed.level
        types[i] = resumed.override ?? type
      case .pdf:
        if overflowIsolates == 0 {
          if overflowEmbeddings > 0 {
            overflowEmbeddings -= 1
          } else if stack.count > 1 && !current.isolate {
            stack.removeLast()
          }
        }
      case .b: levels[i] = base
      case .bn: break
      default: types[i] = current.override ?? type
      }
    }
  }

  /// X9–X10, BD13. Link level runs across isolates; compute sos/eos from explicit levels only.
  private mutating func resolveSequences(matches: [Int: Int]) {
    let kept = original.indices.filter { !original[$0].removed }
    let explicit = levels
    var runs: [Range<Int>] = []
    var resumes: [Int: Int] = [:]
    var start = 0
    while start < kept.count {
      var end = start + 1
      while end < kept.count && explicit[kept[end]] == explicit[kept[start]] { end += 1 }
      if original[kept[start]] == .pdi { resumes[kept[start]] = runs.count }
      runs.append(start..<end)
      start = end
    }
    var visited = [Bool](repeating: false, count: runs.count)
    var sequence: [Int] = []
    for first in runs.indices where !visited[first] {
      sequence.removeAll(keepingCapacity: true)
      var cursor = first
      while true {
        visited[cursor] = true
        sequence.append(contentsOf: kept[runs[cursor]])
        let tail = kept[runs[cursor].upperBound - 1]
        guard let pdi = matches[tail], let resume = resumes[pdi], !visited[resume] else { break }
        cursor = resume
      }
      let lower = runs[first].lowerBound
      let upper = runs[cursor].upperBound
      let level = explicit[kept[lower]]
      let before = lower == 0 ? base : explicit[kept[lower - 1]]
      let isolatedEnd = original[kept[upper - 1]].isIsolate
      let after = upper == kept.count || isolatedEnd ? base : explicit[kept[upper]]
      let sos = BidiClass.direction(max(level, before))
      let eos = BidiClass.direction(max(level, after))
      resolveWeak(sequence, sos: sos)
      resolveBrackets(sequence, sos: sos, level: level)
      resolveNeutrals(sequence, sos: sos, eos: eos, level: level)
    }
  }
}

extension BidiClass {
  fileprivate var needsRTL: Bool { self == .r || self == .al || self == .an }
}
