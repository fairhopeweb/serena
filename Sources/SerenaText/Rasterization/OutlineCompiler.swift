package import SerenaRender

/// Compiles `GlyphOutline` quadratic contours into xy-monotone banded Windfoil outline records.
package enum OutlineCompiler {
  package static let targetPiecesPerBand = 10
  package static let maxBands = 64

  /// Compiles `outline` into xy-monotone pieces and a banded `texture_2d<u32>` texel stream.
  package static func compile(
    _ outline: GlyphOutline,
    skew: Float = 0.0
  ) -> CompiledOutline {
    let empty = CompiledOutline(
      recordIndex: -1, pieces: [], bounds: .zero, bandCount: 0, texels: []
    )
    guard skew.isFinite else { return empty }
    let finiteContours = outline.contours.compactMap { contour -> [QuadraticSegment]? in
      let clean = contour.filter(isFiniteSegment)
      return clean.isEmpty ? nil : clean
    }
    guard !finiteContours.isEmpty else { return empty }

    var contours = applySkew(finiteContours, skew: skew)
    let area = signedArea(of: contours)
    guard area.isFinite else { return empty }
    if area < 0.0 {
      contours = reverseContours(contours)
    }
    var pieces: [QuadraticOutlinePiece] = []
    for contour in contours {
      for seg in contour {
        splitMonotone(seg, into: &pieces)
      }
    }
    guard !pieces.isEmpty else { return empty }
    let bounds = computePieceBounds(pieces)
    guard isFiniteBounds(bounds) else { return empty }
    let (bandCount, texels) = packBandedTexels(pieces: pieces, bounds: bounds)
    return CompiledOutline(
      recordIndex: -1, pieces: pieces, bounds: bounds, bandCount: bandCount, texels: texels
    )
  }

  /// Compiles `outline` and registers its xy-monotone pieces directly into `store`.
  package static func compileAndRegister(
    _ outline: GlyphOutline,
    into store: inout WindfoilOutlineStore,
    skew: Float = 0.0
  ) -> CompiledOutline {
    let compiled = compile(outline, skew: skew)
    guard !compiled.isEmpty else { return compiled }
    let recordIndex = store.register(compiled.pieces)
    return CompiledOutline(
      recordIndex: recordIndex,
      pieces: compiled.pieces,
      bounds: compiled.bounds,
      bandCount: compiled.bandCount,
      texels: compiled.texels
    )
  }

  /// Splits a quadratic Bezier at horizontal and vertical extrema into 1-3 xy-monotone pieces.
  package static func splitMonotone(
    _ seg: QuadraticSegment,
    into out: inout [QuadraticOutlinePiece]
  ) {
    guard isFiniteSegment(seg) else { return }
    let tx = extremumT(p0: seg.p0.x, p1: seg.p1.x, p2: seg.p2.x)
    let ty = extremumT(p0: seg.p0.y, p1: seg.p1.y, p2: seg.p2.y)

    let first: Float?
    let second: Float?
    switch (tx, ty) {
    case (let a?, let b?):
      first = min(a, b)
      second = max(a, b)
    case (let a?, nil):
      first = a
      second = nil
    case (nil, let b?):
      first = b
      second = nil
    case (nil, nil):
      first = nil
      second = nil
    }

    var rest = seg
    var consumed: Float = 0.0
    for splitT in [first, second] {
      guard let t = splitT else { continue }
      let denom = 1.0 - consumed
      guard denom > 1e-6 else { continue }
      let local = (t - consumed) / denom
      guard local > 1e-5 && local < 1.0 - 1e-5 else { continue }
      let (left, right) = subdivide(rest, at: local)
      appendNonHorizontal(left, into: &out)
      rest = right
      consumed = t
    }
    appendNonHorizontal(rest, into: &out)
  }

  private static func appendNonHorizontal(
    _ seg: QuadraticSegment,
    into out: inout [QuadraticOutlinePiece]
  ) {
    guard isFiniteSegment(seg) else { return }
    let clampedP1 = SIMD2(
      min(max(seg.p1.x, min(seg.p0.x, seg.p2.x)), max(seg.p0.x, seg.p2.x)),
      min(max(seg.p1.y, min(seg.p0.y, seg.p2.y)), max(seg.p0.y, seg.p2.y))
    )
    if seg.p0.y == clampedP1.y && clampedP1.y == seg.p2.y {
      return
    }
    out.append(QuadraticOutlinePiece(p0: seg.p0, p1: clampedP1, p2: seg.p2))
  }

  private static func isFiniteSegment(_ seg: QuadraticSegment) -> Bool {
    seg.p0.x.isFinite && seg.p0.y.isFinite && seg.p1.x.isFinite && seg.p1.y.isFinite
      && seg.p2.x.isFinite && seg.p2.y.isFinite
  }

  private static func isFiniteBounds(_ b: OutlineBounds) -> Bool {
    b.minX.isFinite && b.minY.isFinite && b.maxX.isFinite && b.maxY.isFinite
  }

  private static func extremumT(p0: Float, p1: Float, p2: Float) -> Float? {
    let denom = p0 - 2.0 * p1 + p2
    guard abs(denom) > 1e-7 else { return nil }
    let t = (p0 - p1) / denom
    return (t > 1e-5 && t < 1.0 - 1e-5) ? t : nil
  }

  private static func subdivide(
    _ seg: QuadraticSegment,
    at t: Float
  ) -> (QuadraticSegment, QuadraticSegment) {
    let p01 = seg.p0 + (seg.p1 - seg.p0) * t
    let p12 = seg.p1 + (seg.p2 - seg.p1) * t
    let mid = p01 + (p12 - p01) * t
    return (
      QuadraticSegment(p0: seg.p0, p1: p01, p2: mid),
      QuadraticSegment(p0: mid, p1: p12, p2: seg.p2)
    )
  }

  private static func applySkew(
    _ contours: [[QuadraticSegment]],
    skew: Float
  ) -> [[QuadraticSegment]] {
    guard abs(skew) > 1e-6 else { return contours }
    return contours.map { contour in
      contour.map { s in
        QuadraticSegment(
          p0: SIMD2(s.p0.x + s.p0.y * skew, s.p0.y),
          p1: SIMD2(s.p1.x + s.p1.y * skew, s.p1.y),
          p2: SIMD2(s.p2.x + s.p2.y * skew, s.p2.y)
        )
      }
    }
  }

  /// Exact Green's-theorem signed area for quadratic Bezier contours (positive for CCW in y-up).
  private static func signedArea(of contours: [[QuadraticSegment]]) -> Double {
    func cross(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Double {
      Double(a.x) * Double(b.y) - Double(a.y) * Double(b.x)
    }
    var sum = 0.0
    for contour in contours {
      for s in contour {
        sum += 2.0 * cross(s.p0, s.p1) + cross(s.p0, s.p2) + 2.0 * cross(s.p1, s.p2)
      }
    }
    return sum / 6.0
  }

  private static func reverseContours(
    _ contours: [[QuadraticSegment]]
  ) -> [[QuadraticSegment]] {
    contours.map { contour in
      contour.reversed().map { s in
        QuadraticSegment(p0: s.p2, p1: s.p1, p2: s.p0)
      }
    }
  }

  private static func computePieceBounds(_ pieces: [QuadraticOutlinePiece]) -> OutlineBounds {
    var minX = Float.greatestFiniteMagnitude
    var minY = Float.greatestFiniteMagnitude
    var maxX = -Float.greatestFiniteMagnitude
    var maxY = -Float.greatestFiniteMagnitude
    for p in pieces {
      minX = min(minX, min(p.p0.x, min(p.p1.x, p.p2.x)))
      minY = min(minY, min(p.p0.y, min(p.p1.y, p.p2.y)))
      maxX = max(maxX, max(p.p0.x, max(p.p1.x, p.p2.x)))
      maxY = max(maxY, max(p.p0.y, max(p.p1.y, p.p2.y)))
    }
    return OutlineBounds(minX: minX, minY: minY, maxX: maxX, maxY: maxY)
  }

  /// Packs pieces into horizontal bands sorted by descending right-edge `maxX`.
  ///
  /// Texel format (relative to record base 0):
  /// - Texel `0`: `[bandBase = 1, bandCount, y0Bits, invBandHeightBits]`
  /// - Texels `1...bandCount`: `[firstPieceTexelOffset, pieceCount, 0, 0]`
  /// - Each piece (2 texels): `[p0.x, p0.y, p1.x, p1.y]` and `[p2.x, p2.y, 0, maxX]`
  private static func packBandedTexels(
    pieces: [QuadraticOutlinePiece],
    bounds: OutlineBounds
  ) -> (Int, [SIMD4<UInt32>]) {
    let rawBands =
      pieces.count <= targetPiecesPerBand
      ? 1
      : min((pieces.count + targetPiecesPerBand - 1) / targetPiecesPerBand, maxBands)
    let spanY = bounds.maxY - bounds.minY
    let candidateInv: Float =
      (rawBands > 1 && spanY.isFinite && spanY > 1e-4) ? (Float(rawBands) / spanY) : 0.0
    let bandCount = (candidateInv.isFinite && candidateInv > 0.0) ? rawBands : 1
    let invBandHeight: Float = bandCount > 1 ? candidateInv : 0.0

    func bandIndex(for y: Float) -> Int {
      guard bandCount > 1 && y.isFinite else { return 0 }
      let scaled = ((y - bounds.minY) * invBandHeight).rounded(.down)
      guard scaled.isFinite else { return 0 }
      return Int(min(max(scaled, 0.0), Float(bandCount - 1)))
    }

    var buckets = [[Int]](repeating: [], count: bandCount)
    for (idx, piece) in pieces.enumerated() {
      let lo = bandIndex(for: min(piece.p0.y, piece.p2.y))
      let hi = bandIndex(for: max(piece.p0.y, piece.p2.y))
      for b in lo...hi {
        buckets[b].append(idx)
      }
    }

    var texels: [SIMD4<UInt32>] = []
    texels.append(
      SIMD4(1, UInt32(bandCount), bounds.minY.bitPattern, invBandHeight.bitPattern)
    )
    for _ in 0..<bandCount {
      texels.append(.zero)
    }

    for b in 0..<bandCount {
      var bucket = buckets[b]
      bucket.sort { lhs, rhs in
        let maxL = max(pieces[lhs].p0.x, max(pieces[lhs].p1.x, pieces[lhs].p2.x))
        let maxR = max(pieces[rhs].p0.x, max(pieces[rhs].p1.x, pieces[rhs].p2.x))
        return maxL > maxR
      }
      texels[1 + b] = SIMD4(UInt32(texels.count), UInt32(bucket.count), 0, 0)
      for idx in bucket {
        let p = pieces[idx]
        let rightEdge = max(p.p0.x, max(p.p1.x, p.p2.x))
        texels.append(
          SIMD4(p.p0.x.bitPattern, p.p0.y.bitPattern, p.p1.x.bitPattern, p.p1.y.bitPattern)
        )
        texels.append(SIMD4(p.p2.x.bitPattern, p.p2.y.bitPattern, 0, rightEdge.bitPattern))
      }
    }
    return (bandCount, texels)
  }
}
