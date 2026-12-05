public import SerenaRef

/// Banded xy-monotone Windfoil outline compiled from a `GlyphOutline`.
///
/// Carries both the flat xy-monotone `QuadraticOutlinePiece` array (for direct registration into
/// `SerenaRef.WindfoilOutlineStore`) and the GPU-ready `texture_2d<u32>` banded texel record
/// with horizontal bands sorted by descending right-edge `maxX`.
public struct CompiledOutline: Sendable, Equatable {
  public let recordIndex: Int
  public let pieces: [QuadraticOutlinePiece]
  public let bounds: OutlineBounds
  public let bandCount: Int
  public let texels: [SIMD4<UInt32>]

  public init(
    recordIndex: Int,
    pieces: [QuadraticOutlinePiece],
    bounds: OutlineBounds,
    bandCount: Int,
    texels: [SIMD4<UInt32>]
  ) {
    self.recordIndex = recordIndex
    self.pieces = pieces
    self.bounds = bounds
    self.bandCount = bandCount
    self.texels = texels
  }

  @inlinable
  public var isEmpty: Bool {
    pieces.isEmpty
  }
}

/// Compiles `GlyphOutline` quadratic contours into xy-monotone banded Windfoil outline records.
public enum OutlineCompiler {
  public static let targetPiecesPerBand = 10
  public static let maxBands = 64

  /// Compiles `outline` into xy-monotone pieces and a banded `texture_2d<u32>` texel stream.
  public static func compile(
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
  public static func compileAndRegister(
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
  public static func splitMonotone(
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

/// GPU-ready `texture_2d<u32>` banded Windfoil outline texture store (1024 texels per row) with
/// band-accelerated CPU coverage matching `SerenaRef.WindfoilOutlineStore.coverage`.
public struct WindfoilPackedStore: Sendable, Equatable {
  public static let rowWidth = 1_024

  public private(set) var texels: [SIMD4<UInt32>]
  public private(set) var usedTexels: Int
  public private(set) var dirtyRows: Range<Int>?

  public init() {
    self.texels = [SIMD4<UInt32>](repeating: .zero, count: Self.rowWidth)
    self.usedTexels = 1  // Texel 0 reserved as null record sentinel.
    self.dirtyRows = nil
  }

  /// Appends a compiled outline's banded texels, relocating offsets to absolute texel coordinates.
  public mutating func append(_ compiled: CompiledOutline) -> UInt32 {
    guard !compiled.texels.isEmpty else { return 0 }
    let bandCount = Int(compiled.texels[0].y)
    guard bandCount > 0 && 1 + bandCount <= compiled.texels.count else { return 0 }
    let base = usedTexels
    guard let baseU32 = UInt32(exactly: base) else { return 0 }
    let end = base + compiled.texels.count
    if end > texels.count {
      let rows = (end + Self.rowWidth - 1) / Self.rowWidth
      texels.append(contentsOf: repeatElement(.zero, count: rows * Self.rowWidth - texels.count))
    }
    for i in 0..<compiled.texels.count {
      texels[base + i] = compiled.texels[i]
    }
    for i in 0..<(1 + bandCount) {
      texels[base + i].x &+= baseU32
    }
    usedTexels = end
    let row0 = base / Self.rowWidth
    let row1 = (end + Self.rowWidth - 1) / Self.rowWidth
    if let existing = dirtyRows {
      dirtyRows = min(existing.lowerBound, row0)..<max(existing.upperBound, row1)
    } else {
      dirtyRows = row0..<row1
    }
    return baseU32
  }

  public mutating func consumeDirtyRows() -> Range<Int>? {
    let current = dirtyRows
    dirtyRows = nil
    return current
  }

  /// Band-accelerated closed-form Windfoil box coverage matching `WindfoilOutlineStore.coverage`.
  public func coverage(
    recordOffset: UInt32,
    local: SIMD2<Float>,
    scale: Float,
    hw: Float,
    hx: Float
  ) -> Float {
    guard local.x.isFinite && local.y.isFinite && scale.isFinite && scale > 0.0,
      hw.isFinite && hw > 0.0 && hx.isFinite && hx > 0.0
    else {
      return 0.0
    }
    let base = Int(recordOffset)
    guard base > 0 && base < usedTexels && base < texels.count else { return 0.0 }
    let header = texels[base]
    let bandBase = Int(header.x)
    let bandCount = Int(header.y)
    let y0 = Float(bitPattern: header.z)
    let invH = Float(bitPattern: header.w)
    let (bandsEnd, bandsOv) = bandBase.addingReportingOverflow(bandCount)
    guard bandCount > 0 && bandBase >= 0 && !bandsOv && bandsEnd <= texels.count else {
      return 0.0
    }

    let (b0, b1) = Self.bandRange(
      bandCount: bandCount, y0: y0, invH: invH, localY: local.y, hw: hw, scale: scale
    )
    var acc: Float = 0.0
    for b in b0...b1 {
      acc += evaluateBand(
        bandIndex: b, bandBase: bandBase, bandCount: bandCount,
        y0: y0, invH: invH, local: local, scale: scale, hw: hw, hx: hx
      )
    }
    guard acc.isFinite else { return 0.0 }
    return min(abs(acc) / max(4.0 * hx * hw, 1e-6), 1.0)
  }

  private static func bandRange(
    bandCount: Int,
    y0: Float,
    invH: Float,
    localY: Float,
    hw: Float,
    scale: Float
  ) -> (Int, Int) {
    guard bandCount > 1 && y0.isFinite && invH.isFinite && invH > 0.0 else { return (0, 0) }
    let loRaw = (((localY - hw) / scale - y0) * invH).rounded(.down)
    let hiRaw = (((localY + hw) / scale - y0) * invH).rounded(.down)
    guard loRaw.isFinite && hiRaw.isFinite else { return (0, bandCount - 1) }
    let maxIdx = Float(bandCount - 1)
    let b0 = Int(min(max(loRaw, 0.0), maxIdx))
    let b1 = Int(min(max(hiRaw, 0.0), maxIdx))
    return (min(b0, b1), max(b0, b1))
  }

  private func evaluateBand(
    bandIndex b: Int,
    bandBase: Int,
    bandCount: Int,
    y0: Float,
    invH: Float,
    local: SIMD2<Float>,
    scale: Float,
    hw: Float,
    hx: Float
  ) -> Float {
    let entry = texels[bandBase + b]
    let firstPiece = Int(entry.x)
    let count = Int(entry.y)
    let (pieceTexels, mulOv) = count.multipliedReportingOverflow(by: 2)
    let (pieceEnd, addOv) = firstPiece.addingReportingOverflow(pieceTexels)
    guard firstPiece >= 0 && count > 0 && !mulOv && !addOv && pieceEnd <= texels.count else {
      return 0.0
    }
    let useBounds = bandCount > 1 && y0.isFinite && invH.isFinite && invH > 0.0
    let bandLo = useBounds ? ((y0 + Float(b) / invH) * scale - local.y) : -hw
    let bandHi = useBounds ? ((y0 + Float(b + 1) / invH) * scale - local.y) : hw
    let wlo = bandLo.isFinite ? max(-hw, bandLo) : -hw
    let whi = bandHi.isFinite ? min(hw, bandHi) : hw
    guard whi > wlo else { return 0.0 }

    var acc: Float = 0.0
    for k in 0..<count {
      let t0 = texels[firstPiece + k * 2]
      let t1 = texels[firstPiece + k * 2 + 1]
      let maxX = Float(bitPattern: t1.w)
      if maxX.isFinite && maxX * scale - local.x <= -hx { break }
      let q1 = SIMD2(Float(bitPattern: t0.x), Float(bitPattern: t0.y)) * scale - local
      let q2 = SIMD2(Float(bitPattern: t0.z), Float(bitPattern: t0.w)) * scale - local
      let q3 = SIMD2(Float(bitPattern: t1.x), Float(bitPattern: t1.y)) * scale - local
      guard
        q1.x.isFinite && q1.y.isFinite && q2.x.isFinite && q2.y.isFinite
          && q3.x.isFinite && q3.y.isFinite
      else {
        continue
      }
      let lo = max(wlo, min(q1.y, q3.y))
      let hi = min(whi, max(q1.y, q3.y))
      if hi <= lo || max(q1.x, q3.x) <= -hx { continue }
      if min(q1.x, q3.x) >= hx {
        acc += 2.0 * hx * (min(max(q3.y, wlo), whi) - min(max(q1.y, wlo), whi))
        continue
      }
      acc += Self.integratePiece(q1: q1, q2: q2, q3: q3, lo: lo, hi: hi, hx: hx)
    }
    return acc
  }

  private static func solveMonotoneRoot(
    a2: Float,
    a1: Float,
    p0: Float,
    p2: Float,
    target: Float,
    rising: Bool
  ) -> Float {
    let sg: Float = rising ? 1.0 : -1.0
    let c = p0 - target
    if c * sg >= 0.0 { return 0.0 }
    if (p2 - target) * sg <= 0.0 { return 1.0 }
    let sq = max(a1 * a1 - 4.0 * a2 * c, 0.0).squareRoot()
    let qq = -0.5 * (a1 + (a1 >= 0.0 ? sq : -sq))
    let useR1 = (a1 < 0.0) == rising
    let num = useR1 ? qq : c
    let den = useR1 ? a2 : qq
    return den == 0.0 ? 0.0 : min(max(num / den, 0.0), 1.0)
  }

  private static func integratePiece(
    q1: SIMD2<Float>,
    q2: SIMD2<Float>,
    q3: SIMD2<Float>,
    lo: Float,
    hi: Float,
    hx: Float
  ) -> Float {
    let a2 = q1 - 2.0 * q2 + q3
    let a1 = 2.0 * (q2 - q1)
    let yRising = q3.y >= q1.y
    let xRising = q3.x >= q1.x
    let ty0 = solveMonotoneRoot(
      a2: a2.y, a1: a1.y, p0: q1.y, p2: q3.y, target: yRising ? lo : hi, rising: yRising
    )
    let ty1 = solveMonotoneRoot(
      a2: a2.y, a1: a1.y, p0: q1.y, p2: q3.y, target: yRising ? hi : lo, rising: yRising
    )
    if ty1 <= ty0 { return 0.0 }
    let txLo = solveMonotoneRoot(
      a2: a2.x, a1: a1.x, p0: q1.x, p2: q3.x, target: -hx, rising: xRising
    )
    let txHi = solveMonotoneRoot(
      a2: a2.x, a1: a1.x, p0: q1.x, p2: q3.x, target: hx, rising: xRising
    )
    let tc0 = min(max(txLo, ty0), ty1)
    let tc1 = min(max(txHi, ty0), ty1)
    let t1 = xRising ? tc0 : tc1
    let t2 = max(xRising ? tc1 : tc0, t1)

    var acc: Float = 0.0
    if t2 > t1 {
      let tm = 0.5 * (t1 + t2)
      let d = 0.5 * (t2 - t1)
      let xMid = (a2.x * tm + a1.x) * tm + q1.x + hx
      let dMid = 2.0 * a2 * tm + a1
      acc +=
        2.0 * d * xMid * dMid.y
        + (2.0 * d * d * d / 3.0) * (a2.x * dMid.y + 2.0 * a2.y * dMid.x)
    }
    let rab0 = xRising ? t2 : ty0
    let rab1 = xRising ? ty1 : t1
    let d = max(rab1 - rab0, 0.0)
    let tm = 0.5 * (rab0 + rab1)
    acc += d * (2.0 * a2.y * tm + a1.y) * (2.0 * hx)
    return acc
  }
}
