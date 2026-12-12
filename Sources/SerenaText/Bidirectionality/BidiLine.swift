/// Metadata carried from paragraph resolution through logical shaping to each wrapped line.
@usableFromInline
struct BidiUnit: BitwiseCopyable, Sendable, Hashable {
  @usableFromInline static let plain = BidiUnit(level: 0, base: 0, original: .l)
  var level: UInt8

  // Five class bits and three flags leave a two-byte unit in ShapedGlyph's alignment gap.
  private var properties: UInt8

  init(level: UInt8, base: UInt8, original: BidiClass) {
    self.level = level
    properties = original.rawValue | (base << 5)
  }

  var original: BidiClass {
    get { BidiClass(rawValue: properties & 31) ?? .l }
    set { properties = properties & ~31 | newValue.rawValue }
  }
  var base: UInt8 { (properties >> 5) & 1 }
  var hidden: Bool {
    get { properties & 64 != 0 }
    set { properties = newValue ? properties | 64 : properties & ~64 }
  }
  var visualCluster: Bool {
    get { properties & 128 != 0 }
    set { properties = newValue ? properties | 128 : properties & ~128 }
  }
  var direction: TextDirection { level.isMultiple(of: 2) ? .ltr : .rtl }
  var paragraphDirection: TextDirection { base == 0 ? .ltr : .rtl }

  /// L1 applies to the original types, not the types resolved during W1–N2.
  static func resetLine(_ units: inout [BidiUnit]) {
    var trailing = true
    for i in units.indices.reversed() {
      let type = units[i].original
      if type == .b || type == .s {
        trailing = true
      } else if type != .ws && !type.isIsolate && type != .pdi && !type.removed {
        trailing = false
      }
      if trailing { units[i].level = units[i].base }
    }
  }

  /// L2: reverse each maximal sequence at or above a threshold, down to the lowest odd level.
  static func visualOrder(_ units: [BidiUnit]) -> [Int] {
    var order = Array(units.indices)
    var lowestOdd = UInt8.max
    var highest: UInt8 = 0
    for unit in units {
      highest = max(highest, unit.level)
      if unit.level & 1 == 1 { lowestOdd = min(lowestOdd, unit.level) }
    }
    for threshold in stride(from: highest, through: lowestOdd, by: -1) {
      var i = 0
      while i < order.count {
        if units[order[i]].level < threshold {
          i += 1
          continue
        }
        let start = i
        repeat { i += 1 } while i < order.count && units[order[i]].level >= threshold
        order[start..<i].reverse()
      }
    }
    return order
  }
}

extension BidiParagraph {
  subscript(index: Int) -> BidiUnit {
    BidiUnit(level: levels[index], base: base, original: original[index])
  }
}
