internal import SerenaCore

/// Axis-aligned integer pixel rectangle `[x0, y0, x1, y1)`.
@frozen
package struct PixelRect: BitwiseCopyable, Sendable, Equatable, Hashable {
  package var x0: Int
  package var y0: Int
  package var x1: Int
  package var y1: Int

  @inlinable
  package init(x0: Int, y0: Int, x1: Int, y1: Int) {
    self.x0 = x0
    self.y0 = y0
    self.x1 = x1
    self.y1 = y1
  }

  @inlinable package var isEmpty: Bool { x1 <= x0 || y1 <= y0 }
  @inlinable package var width: Int { max(x1 - x0, 0) }
  @inlinable package var height: Int { max(y1 - y0, 0) }

  @inlinable
  package func intersected(with other: Self) -> Self {
    Self(x0: max(x0, other.x0), y0: max(y0, other.y0), x1: min(x1, other.x1), y1: min(y1, other.y1))
  }
}

/// Exact pixel-diff oracle comparing two `RGBA8Framebuffer` images for GPU/CPU parity testing.
public struct PixelDiff: Sendable, Equatable {
  public let width: Int
  public let height: Int
  public let maxChannelDelta: UInt8
  public let mismatchedPixels: Int
  public let totalPixels: Int
  public let meanAbsError: Double
  public let psnr: Double
  private let absDeltas: [UInt8]

  public static func compare(
    _ lhs: RGBA8Framebuffer,
    _ rhs: RGBA8Framebuffer,
    channelTolerance: UInt8 = 0
  ) -> Self {
    precondition(
      lhs.width == rhs.width && lhs.height == rhs.height,
      "PixelDiff requires framebuffers with matching dimensions"
    )
    let count = lhs.bytes.count
    var maxDelta: UInt8 = 0
    var mismatched = 0
    var absSum: UInt64 = 0
    var sqSum: UInt64 = 0
    var deltas = [UInt8](repeating: 0, count: count)

    var o = 0
    while o < count {
      let dr = absDiff(lhs.bytes[o], rhs.bytes[o])
      let dg = absDiff(lhs.bytes[o + 1], rhs.bytes[o + 1])
      let db = absDiff(lhs.bytes[o + 2], rhs.bytes[o + 2])
      let da = absDiff(lhs.bytes[o + 3], rhs.bytes[o + 3])
      deltas[o] = dr
      deltas[o + 1] = dg
      deltas[o + 2] = db
      deltas[o + 3] = da

      let pixelMax = max(max(dr, dg), max(db, da))
      if pixelMax > maxDelta {
        maxDelta = pixelMax
      }
      if pixelMax > channelTolerance {
        mismatched += 1
      }
      let idr = UInt64(dr)
      let idg = UInt64(dg)
      let idb = UInt64(db)
      let ida = UInt64(da)
      absSum += idr + idg + idb + ida
      sqSum += idr * idr + idg * idg + idb * idb + ida * ida
      o += 4
    }

    let channels = max(Double(count), 1.0)
    let mse = Double(sqSum) / channels
    let psnrValue: Double = mse == 0.0 ? .infinity : 10.0 * SerenaMath.log10((255.0 * 255.0) / mse)
    return Self(
      width: lhs.width,
      height: lhs.height,
      maxChannelDelta: maxDelta,
      mismatchedPixels: mismatched,
      totalPixels: lhs.width * lhs.height,
      meanAbsError: Double(absSum) / channels,
      psnr: psnrValue,
      absDeltas: deltas
    )
  }

  /// Generates a visual diff image: exact matches are black, mismatches scaled by `amplification`.
  public func diffImage(amplification: Int = 4) -> RGBA8Framebuffer {
    let scale = max(amplification, 1)
    var out = RGBA8Framebuffer(width: width, height: height, clear: .black)
    var o = 0
    while o < absDeltas.count {
      let dr = Int(absDeltas[o])
      let dg = Int(absDeltas[o + 1])
      let db = Int(absDeltas[o + 2])
      let da = Int(absDeltas[o + 3])
      if dr != 0 || dg != 0 || db != 0 || da != 0 {
        out.bytes[o] = UInt8(min(max(dr, da) * scale, 255))
        out.bytes[o + 1] = UInt8(min(dg * scale, 255))
        out.bytes[o + 2] = UInt8(min(max(db, da) * scale, 255))
        out.bytes[o + 3] = 255
      }
      o += 4
    }
    return out
  }

  private static func absDiff(_ a: UInt8, _ b: UInt8) -> UInt8 {
    a >= b ? (a - b) : (b - a)
  }
}
