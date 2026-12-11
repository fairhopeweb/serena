/// Single xy-monotone quadratic Bezier contour piece for Windfoil closed-form box coverage.
@frozen
package struct QuadraticOutlinePiece: BitwiseCopyable, Sendable, Equatable {
  package var p0: SIMD2<Float>
  package var p1: SIMD2<Float>
  package var p2: SIMD2<Float>

  @inlinable
  package init(p0: SIMD2<Float>, p1: SIMD2<Float>, p2: SIMD2<Float>) {
    self.p0 = p0
    self.p1 = p1
    self.p2 = p2
  }
}

/// Axis-aligned bounding box of a glyph outline in y-up font units.
@frozen
package struct OutlineBounds: BitwiseCopyable, Sendable, Equatable, Hashable {
  package var minX: Float
  package var minY: Float
  package var maxX: Float
  package var maxY: Float

  @inlinable
  package init(minX: Float, minY: Float, maxX: Float, maxY: Float) {
    self.minX = minX
    self.minY = minY
    self.maxX = maxX
    self.maxY = maxY
  }

  @inlinable package static var zero: Self { Self(minX: 0, minY: 0, maxX: 0, maxY: 0) }
  @inlinable package var width: Float { max(maxX - minX, 0) }
  @inlinable package var height: Float { max(maxY - minY, 0) }
  @inlinable package var isEmpty: Bool { maxX <= minX || maxY <= minY }
}

/// Banded xy-monotone Windfoil outline compiled from a glyph contour.
///
/// Carries both the flat xy-monotone `QuadraticOutlinePiece` array (for `WindfoilOutlineStore`)
/// and the GPU-ready `texture_2d<u32>` banded texel record with horizontal bands sorted by
/// descending right-edge `maxX`.
package struct CompiledOutline: Sendable, Equatable {
  package let recordIndex: Int
  package let pieces: [QuadraticOutlinePiece]
  package let bounds: OutlineBounds
  package let bandCount: Int
  package let texels: [SIMD4<UInt32>]

  package init(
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
  package var isEmpty: Bool {
    pieces.isEmpty
  }
}

/// Pure-Swift Windfoil quadratic outline glyph store mirroring `outline.wgsl` closed-form
/// box-filtered winding integral (`DesLauriers 2026`).
package struct WindfoilOutlineStore: Sendable, Equatable {
  package var records: [[QuadraticOutlinePiece]]

  package init(records: [[QuadraticOutlinePiece]] = []) {
    self.records = records
  }

  package mutating func register(_ pieces: [QuadraticOutlinePiece]) -> Int {
    let id = records.count
    records.append(pieces)
    return id
  }

  /// Evaluates exact Windfoil box-filtered coverage of record `recordIndex` over pixel box
  /// `[-hx, hx] × [-hw, hw]` around `local` (rest px from pen, y-up) at font `scale`.
  package func coverage(
    recordIndex: Int,
    local: SIMD2<Float>,
    scale: Float,
    hw: Float,
    hx: Float
  ) -> Float {
    guard recordIndex >= 0 && recordIndex < records.count else { return 0.0 }
    var acc: Float = 0.0
    for piece in records[recordIndex] {
      let q1 = piece.p0 * scale - local
      let q2 = piece.p1 * scale - local
      let q3 = piece.p2 * scale - local
      let lo = max(-hw, min(q1.y, q3.y))
      let hi = min(hw, max(q1.y, q3.y))
      if hi <= lo || max(q1.x, q3.x) <= -hx {
        continue
      }
      if min(q1.x, q3.x) >= hx {
        acc += 2.0 * hx * (min(max(q3.y, -hw), hw) - min(max(q1.y, -hw), hw))
        continue
      }
      acc += Self.integratePiece(q1: q1, q2: q2, q3: q3, lo: lo, hi: hi, hx: hx)
    }
    return min(abs(acc) / max(4.0 * hx * hw, 1e-6), 1.0)
  }

  internal static func solveMonotoneRoot(
    a2: Float,
    a1: Float,
    p0: Float,
    p2: Float,
    target: Float,
    rising: Bool
  ) -> Float {
    let sg: Float = rising ? 1.0 : -1.0
    let c = p0 - target
    if c * sg >= 0.0 {
      return 0.0
    }
    if (p2 - target) * sg <= 0.0 {
      return 1.0
    }
    let sq = max(a1 * a1 - 4.0 * a2 * c, 0.0).squareRoot()
    let qq = -0.5 * (a1 + (a1 >= 0.0 ? sq : -sq))
    let useR1 = (a1 < 0.0) == rising
    let num = useR1 ? qq : c
    let den = useR1 ? a2 : qq
    return den == 0.0 ? 0.0 : min(max(num / den, 0.0), 1.0)
  }

  internal static func integratePiece(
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
    if ty1 <= ty0 {
      return 0.0
    }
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

/// GPU-ready `texture_2d<u32>` banded Windfoil outline texture store (1024 texels per row) with
/// band-accelerated CPU coverage matching `WindfoilOutlineStore.coverage`.
package struct WindfoilPackedStore: Sendable, Equatable {
  package static let rowWidth = 1_024

  package private(set) var texels: [SIMD4<UInt32>]
  package private(set) var usedTexels: Int
  package private(set) var dirtyRows: Range<Int>?

  package init() {
    self.texels = [SIMD4<UInt32>](repeating: .zero, count: Self.rowWidth)
    self.usedTexels = 1  // Texel 0 reserved as null record sentinel.
    self.dirtyRows = nil
  }

  /// Appends a compiled outline's banded texels, relocating offsets to absolute texel coordinates.
  package mutating func append(_ compiled: CompiledOutline) -> UInt32 {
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

  package mutating func consumeDirtyRows() -> Range<Int>? {
    let current = dirtyRows
    dirtyRows = nil
    return current
  }

  /// Band-accelerated closed-form Windfoil box coverage matching `WindfoilOutlineStore.coverage`.
  package func coverage(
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
      acc += WindfoilOutlineStore.integratePiece(q1: q1, q2: q2, q3: q3, lo: lo, hi: hi, hx: hx)
    }
    return acc
  }
}
