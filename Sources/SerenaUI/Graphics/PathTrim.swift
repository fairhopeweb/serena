extension Path {
  /// Keeps an interval of the cumulative length across subpaths. The length table
  /// selects the cut parameters. The result retains Bézier curves for later transforms.
  public func trimmedPath(from start: Double, to end: Double) -> Path {
    guard start.isFinite, end.isFinite, end > start, start < 1, end > 0 else { return Path() }
    if start <= 0 && end >= 1 { return self }
    var measure = PathMeasure()
    guard measure.read(elements) else { return Path() }
    return measure.trim(from: max(0, start), to: min(1, end))
  }
}

private struct PathMeasure {
  typealias Point = SIMD2<Double>
  struct Segment {
    let start: Point
    let end: Point
    let control: Point?
    let second: Point?
    let closes: Bool
    let begins: Bool

    func point(at t: Double) -> Point {
      let s = 1 - t
      guard let control else { return start * s + end * t }
      let left = start * s + control * t
      guard let second else { return left * s + (control * s + end * t) * t }
      let middle = control * s + second * t
      let right = second * s + end * t
      return (left * s + middle * t) * s + (middle * s + right * t) * t
    }

    /// The degree-scaled tangent gives the exact control points of a restricted curve.
    func tangent(at t: Double) -> Point {
      guard let control else { return end - start }
      let s = 1 - t
      guard let second else { return (control - start) * s + (end - control) * t }
      let left = (control - start) * s + (second - control) * t
      let right = (second - control) * s + (end - second) * t
      return left * s + right * t
    }

    func append(from a: Double, to b: Double, close: Bool, into path: inout Path) {
      let p = point(at: a)
      let q = point(at: b)
      if begins || path.isEmpty { path.move(to: SIMD2<Float>(p)) }
      if close {
        path.closeSubpath()
      } else if second != nil {
        path.addCurve(
          to: SIMD2<Float>(q),
          control1: SIMD2<Float>(p + tangent(at: a) * (b - a)),
          control2: SIMD2<Float>(q - tangent(at: b) * (b - a)))
      } else if control != nil {
        path.addQuadCurve(
          to: SIMD2<Float>(q), control: SIMD2<Float>(p + tangent(at: a) * (b - a)))
      } else {
        path.addLine(to: SIMD2<Float>(q))
      }
    }
  }

  struct Sample {
    let t: Double
    let offset: Double
  }

  var length = 0.0
  var samples: [Sample] = []
  var segments: [(Segment, Range<Int>)] = []

  mutating func read(_ elements: [Path.Element]) -> Bool {
    guard elements.count <= 2 * PathTessellator.maxFillPoints else { return false }
    var start = Point.zero
    var current = Point.zero
    var begins = true
    for element in elements {
      let to: Point
      var a: Point?
      var b: Point?
      var closes = false
      switch element {
      case .move(let p):
        start = Point(p)
        current = start
        begins = true
        continue
      case .line(let p): to = Point(p)
      case .closeSubpath:
        to = start
        closes = true
      case .quadCurve(let p, let c):
        to = Point(p)
        a = Point(c)
      case .curve(let p, let c, let d):
        to = Point(p)
        a = Point(c)
        b = Point(d)
      }
      let piece = Segment(
        start: current, end: to, control: a, second: b, closes: closes, begins: begins)
      let index = samples.count
      samples.append(Sample(t: 0, offset: length))
      guard measure(piece, a: 0, b: 1, depth: 0) else { return false }
      segments.append((piece, index..<samples.count))
      current = to
      begins = closes
    }
    return length > 0
  }

  mutating func measure(_ piece: Segment, a: Double, b: Double, depth: Int) -> Bool {
    guard samples.count < 131_072 else { return false }
    let chord = piece.point(at: b) - piece.point(at: a)
    if piece.control != nil && depth < 12 {
      let degree: Double = piece.second == nil ? 2 : 3
      let expected = chord / degree
      let u = piece.tangent(at: a) * (b - a) - expected
      let v = piece.tangent(at: b) * (b - a) - expected
      if max((u * u).sum(), (v * v).sum()) > 0.0001 {
        let mid = (a + b) / 2
        return measure(piece, a: a, b: mid, depth: depth + 1)
          && measure(piece, a: mid, b: b, depth: depth + 1)
      }
    }
    length += (chord * chord).sum().squareRoot()
    samples.append(Sample(t: b, offset: length))
    return true
  }

  func parameter(_ x: Double, in range: Range<Int>) -> Double {
    guard x > samples[range.lowerBound].offset else { return 0 }
    for i in range.dropFirst() where samples[i].offset >= x {
      let a = samples[i - 1]
      let b = samples[i]
      guard b.offset > a.offset else { return a.t }
      return a.t + (b.t - a.t) * ((x - a.offset) / (b.offset - a.offset))
    }
    return 1
  }

  func trim(from start: Double, to end: Double) -> Path {
    let lower = start * length
    let upper = end * length
    var result = Path()
    var complete = false
    for (piece, range) in segments {
      let first = samples[range.lowerBound].offset
      let last = samples[range.upperBound - 1].offset
      if piece.begins { complete = first >= lower }
      if first >= upper && !piece.closes { break }
      let close = piece.closes && complete && last <= upper
      guard close || (last > lower && first < upper) else { continue }
      piece.append(
        from: parameter(lower, in: range), to: parameter(upper, in: range),
        close: close, into: &result)
    }
    return result
  }
}
