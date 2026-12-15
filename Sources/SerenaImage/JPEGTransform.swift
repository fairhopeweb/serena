/// Shared coefficient ordering and orthonormal basis for baseline and progressive JPEG.
enum JPEGTransform {
  /// Zig-zag scan index -> natural 8×8 row-major coefficient index (`row * 8 + col`).
  internal static let zigZagToNatural: InlineArray<64, Int> = [
    0, 1, 8, 16, 9, 2, 3, 10,
    17, 24, 32, 25, 18, 11, 4, 5,
    12, 19, 26, 33, 40, 48, 41, 34,
    27, 20, 13, 6, 7, 14, 21, 28,
    35, 42, 49, 56, 57, 50, 43, 36,
    29, 22, 15, 23, 30, 37, 44, 51,
    58, 59, 52, 45, 38, 31, 39, 46,
    53, 60, 61, 54, 47, 55, 62, 63,
  ]

  /// Exact orthonormal 8×8 1D DCT basis `0.5 * C(u) * cos((2x + 1) * u * pi / 16)`.
  static let basis: InlineArray<64, Double> = {
    let halfCos: InlineArray<8, Double> = [
      0.35355339059327376,
      0.49039264020161522,
      0.46193976625564337,
      0.41573480615127262,
      0.35355339059327376,
      0.27778511650980111,
      0.19134171618254492,
      0.09754516100806417,
    ]
    var matrix = InlineArray<64, Double>(repeating: 0.0)
    for x in 0..<8 {
      matrix[x * 8] = halfCos[0]
      for u in 1..<8 {
        let k = ((2 * x + 1) * u) & 31
        let val: Double
        if k < 8 {
          val = halfCos[k]
        } else if k < 16 {
          val = -halfCos[16 - k]
        } else if k < 24 {
          val = -halfCos[k - 16]
        } else {
          val = halfCos[32 - k]
        }
        matrix[x * 8 + u] = val
      }
    }
    return matrix
  }()

  /// Transform both axes by transposing the result of each pass. Symmetric samples share
  /// products for the even frequencies and have opposite signs for the odd frequencies.
  static func forward(
    _ block: inout InlineArray<64, Double>, scratch: inout InlineArray<64, Double>
  ) {
    pass(block, into: &scratch)
    pass(scratch, into: &block)
  }

  private static func pass(
    _ input: borrowing InlineArray<64, Double>, into output: inout InlineArray<64, Double>
  ) {
    let c1 = basis[1]
    let c2 = basis[2]
    let c3 = basis[3]
    let c4 = basis[4]
    let c5 = basis[5]
    let c6 = basis[6]
    let c7 = basis[7]
    for row in 0..<8 {
      let i = row * 8
      let s0 = input[i] + input[i + 7]
      let s1 = input[i + 1] + input[i + 6]
      let s2 = input[i + 2] + input[i + 5]
      let s3 = input[i + 3] + input[i + 4]
      let d0 = input[i] - input[i + 7]
      let d1 = input[i + 1] - input[i + 6]
      let d2 = input[i + 2] - input[i + 5]
      let d3 = input[i + 3] - input[i + 4]
      output[row] = c4 * (s0 + s1 + s2 + s3)
      output[8 + row] = c1 * d0 + c3 * d1 + c5 * d2 + c7 * d3
      output[16 + row] = c2 * (s0 - s3) + c6 * (s1 - s2)
      output[24 + row] = c3 * d0 - c7 * d1 - c1 * d2 - c5 * d3
      output[32 + row] = c4 * (s0 - s1 - s2 + s3)
      output[40 + row] = c5 * d0 - c1 * d1 + c7 * d2 + c3 * d3
      output[48 + row] = c6 * (s0 - s3) - c2 * (s1 - s2)
      output[56 + row] = c7 * d0 - c5 * d1 + c3 * d2 - c1 * d3
    }
  }
}

/// ITU-T T.81 Tables K.1 and K.2 with the IJG quality scale and 8-bit baseline divisors.
struct JPEGQuantization {
  let luma: [UInt8]
  let chroma: [UInt8]

  init(quality: Double) {
    let percent = max(1, Int((quality * 100).rounded()))
    let scale = percent < 50 ? 5_000 / percent : 200 - percent * 2
    luma = Self.scaled(Self.lumaBase, scale)
    chroma = Self.scaled(Self.chromaBase, scale)
  }

  private static func scaled(_ table: [Int], _ scale: Int) -> [UInt8] {
    (0..<64).map { index in
      let divisor = (table[JPEGTransform.zigZagToNatural[index]] * scale + 50) / 100
      return UInt8(clamping: max(divisor, 1))
    }
  }

  private static let lumaBase = [
    16, 11, 10, 16, 24, 40, 51, 61,
    12, 12, 14, 19, 26, 58, 60, 55,
    14, 13, 16, 24, 40, 57, 69, 56,
    14, 17, 22, 29, 51, 87, 80, 62,
    18, 22, 37, 56, 68, 109, 103, 77,
    24, 35, 55, 64, 81, 104, 113, 92,
    49, 64, 78, 87, 103, 121, 120, 101,
    72, 92, 95, 98, 112, 100, 103, 99,
  ]

  private static let chromaBase = [
    17, 18, 24, 47, 99, 99, 99, 99,
    18, 21, 26, 66, 99, 99, 99, 99,
    24, 26, 56, 99, 99, 99, 99, 99,
    47, 66, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
    99, 99, 99, 99, 99, 99, 99, 99,
  ]
}
