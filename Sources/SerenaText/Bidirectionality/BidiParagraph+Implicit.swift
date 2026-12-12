extension BidiParagraph {
  mutating func resolveWeak(_ sequence: [Int], sos: BidiClass) {
    // W1–W3. Track the pre-W3 strong type for W2.
    var previous = sos
    var strong = sos
    for i in sequence {
      var type = types[i]
      if type == .nsm { type = previous.isIsolate || previous == .pdi ? .on : previous }
      previous = type
      if type == .en && strong == .al { type = .an }
      if type.strong != nil { strong = type }
      types[i] = type == .al ? .r : type
    }
    // W4: only a single separator between like numbers qualifies.
    if sequence.count >= 3 {
      for j in 1..<(sequence.count - 1) {
        let i = sequence[j]
        guard types[i] == .es || types[i] == .cs else { continue }
        let neighbor = types[sequence[j - 1]]
        if neighbor == types[sequence[j + 1]],
          neighbor == .en || (neighbor == .an && types[i] == .cs)
        {
          types[i] = neighbor
        }
      }
    }
    // W5: entire ET sequences adjacent to an EN become EN.
    var j = 0
    while j < sequence.count {
      guard types[sequence[j]] == .et else {
        j += 1
        continue
      }
      let start = j
      while j < sequence.count && types[sequence[j]] == .et { j += 1 }
      if (start > 0 && types[sequence[start - 1]] == .en)
        || (j < sequence.count && types[sequence[j]] == .en)
      {
        for i in sequence[start..<j] { types[i] = .en }
      }
    }
    // W6–W7.
    strong = sos
    for i in sequence {
      switch types[i] {
      case .et, .es, .cs: types[i] = .on
      case .l, .r: strong = types[i]
      case .en where strong == .l: types[i] = .l
      default: break
      }
    }
  }

  /// BD16: only ON brackets participate. Stop pairing at the specified stack limit.
  private func bracketPairs(_ sequence: [Int]) -> [(open: Int, close: Int)] {
    var pending: [(index: Int, close: UInt32)] = []
    var pairs: [(open: Int, close: Int)] = []
    for (index, i) in sequence.enumerated() where types[i] == .on {
      let value = scalars[i].value
      guard let mate = BidiData.brackets[value] else { continue }
      if mate > 0 {
        guard pending.count < 63 else { break }
        pending.append((index, UInt32(mate)))
      } else {
        // U+232A and U+3009 are canonically equivalent.
        let close = value == 0x232A ? 0x3009 : value
        if let match = pending.lastIndex(where: {
          ($0.close == 0x232A ? 0x3009 : $0.close) == close
        }) {
          pairs.append((pending[match].index, index))
          pending.removeSubrange(match...)
        }
      }
    }
    pairs.sort { $0.open < $1.open }
    return pairs
  }

  /// N0: process pairs in opening order, including any following sequence of original NSMs.
  mutating func resolveBrackets(_ sequence: [Int], sos: BidiClass, level: UInt8) {
    let embedding = BidiClass.direction(level)
    for (open, close) in bracketPairs(sequence) {
      var enclosed: BidiClass?
      for i in sequence[(open + 1)..<close] {
        if let direction = types[i].neutralContext {
          enclosed = direction
          if direction == embedding { break }
        }
      }
      guard var resolved = enclosed else { continue }
      if resolved != embedding {
        resolved = sos
        for i in sequence[..<open].reversed() {
          if let direction = types[i].neutralContext {
            resolved = direction
            break
          }
        }
      }
      for bracket in [open, close] {
        types[sequence[bracket]] = resolved
        for i in sequence[(bracket + 1)...] {
          guard original[i] == .nsm else { break }
          types[i] = resolved
        }
      }
    }
  }

  mutating func resolveNeutrals(_ sequence: [Int], sos: BidiClass, eos: BidiClass, level: UInt8) {
    // N1–N2. Resolve neutral runs including isolate boundaries as a unit.
    var before = sos
    var start = 0
    for j in 0...sequence.count {
      let next = j == sequence.count ? eos : types[sequence[j]].neutralContext
      guard let after = next else { continue }
      if j > start {
        let direction = before == after ? before : BidiClass.direction(level)
        for i in sequence[start..<j] { types[i] = direction }
      }
      before = after
      start = j + 1
    }
    // I1–I2. Maximum explicit level is 125, maximum resolved level is 126.
    for i in sequence {
      if level.isMultiple(of: 2) {
        if types[i] == .r { levels[i] += 1 }
        if types[i] == .an || types[i] == .en { levels[i] += 2 }
      } else if types[i] != .r {
        levels[i] += 1
      }
    }
  }
}

extension BidiClass {
  fileprivate var neutralContext: Self? {
    switch self {
    case .l: .l
    case .r, .en, .an: .r
    default: nil
    }
  }
}
