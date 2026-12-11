import SerenaRender

/// RFC 6386 VP8 transforms (4×4 WHT & 4×4 IDCT), intra prediction (16×16, 8×8, 4×4), and
/// BT.601 YUV420 -> RGBA8 conversion.
internal enum VP8TransformsAndPredict {
  private static let cospi8Sqrt2Minus1 = 20_091
  private static let sinpi8Sqrt2 = 35_468

  static func inverseWHT4x4(_ input: borrowing InlineArray<16, Int>) -> InlineArray<16, Int> {
    var temp = InlineArray<16, Int>(repeating: 0)
    for row in 0..<4 {
      let base = row * 4
      let a = input[base] &+ input[base + 3]
      let b = input[base + 1] &+ input[base + 2]
      let c = input[base + 1] &- input[base + 2]
      let d = input[base] &- input[base + 3]
      temp[base] = a &+ b
      temp[base + 1] = c &+ d
      temp[base + 2] = a &- b
      temp[base + 3] = d &- c
    }
    var out = InlineArray<16, Int>(repeating: 0)
    for col in 0..<4 {
      let a = temp[col] &+ temp[col + 12]
      let b = temp[col + 4] &+ temp[col + 8]
      let c = temp[col + 4] &- temp[col + 8]
      let d = temp[col] &- temp[col + 12]
      out[col] = (a &+ b &+ 3) >> 3
      out[col + 4] = (c &+ d &+ 3) >> 3
      out[col + 8] = (a &- b &+ 3) >> 3
      out[col + 12] = (d &- c &+ 3) >> 3
    }
    return out
  }

  static func addInverseDCT4x4(
    coeffs: borrowing InlineArray<16, Int>,
    into plane: inout [UInt8],
    stride: Int,
    originX: Int,
    originY: Int
  ) {
    var temp = InlineArray<16, Int>(repeating: 0)
    for row in 0..<4 {
      let i = row * 4
      let a = coeffs[i] &+ coeffs[i + 2]
      let b = coeffs[i] &- coeffs[i + 2]
      let t1 = (coeffs[i + 1] &* sinpi8Sqrt2) >> 16
      let t2 = coeffs[i + 3] &+ ((coeffs[i + 3] &* cospi8Sqrt2Minus1) >> 16)
      let c = t1 &- t2
      let t3 = coeffs[i + 1] &+ ((coeffs[i + 1] &* cospi8Sqrt2Minus1) >> 16)
      let t4 = (coeffs[i + 3] &* sinpi8Sqrt2) >> 16
      let d = t3 &+ t4
      temp[i] = a &+ d
      temp[i + 1] = b &+ c
      temp[i + 2] = b &- c
      temp[i + 3] = a &- d
    }
    for col in 0..<4 {
      let a = temp[col] &+ temp[col + 8]
      let b = temp[col] &- temp[col + 8]
      let t1 = (temp[col + 4] &* sinpi8Sqrt2) >> 16
      let t2 = temp[col + 12] &+ ((temp[col + 12] &* cospi8Sqrt2Minus1) >> 16)
      let c = t1 &- t2
      let t3 = temp[col + 4] &+ ((temp[col + 4] &* cospi8Sqrt2Minus1) >> 16)
      let t4 = (temp[col + 12] &* sinpi8Sqrt2) >> 16
      let d = t3 &+ t4
      let d0 = (a &+ d &+ 4) >> 3
      let d1 = (b &+ c &+ 4) >> 3
      let d2 = (b &- c &+ 4) >> 3
      let d3 = (a &- d &+ 4) >> 3
      let x = originX + col
      let r0 = originY * stride + x
      plane[r0] = clampU8(Int(plane[r0]) + d0)
      plane[r0 + stride] = clampU8(Int(plane[r0 + stride]) + d1)
      plane[r0 + 2 * stride] = clampU8(Int(plane[r0 + 2 * stride]) + d2)
      plane[r0 + 3 * stride] = clampU8(Int(plane[r0 + 3 * stride]) + d3)
    }
  }

  static func predictBlockNxN(
    mode: Int,
    size: Int,
    plane: inout [UInt8],
    stride: Int,
    x0: Int,
    y0: Int
  ) {
    let hasTop = y0 > 0
    let hasLeft = x0 > 0
    switch mode {
    case 0:  // DC_PRED
      let dc: UInt8
      if !hasTop && !hasLeft {
        dc = 128
      } else {
        var sum = 0
        var shift = size == 16 ? 4 : 3
        if hasTop {
          let topRow = (y0 - 1) * stride + x0
          for x in 0..<size { sum += Int(plane[topRow + x]) }
        }
        if hasLeft {
          for y in 0..<size { sum += Int(plane[(y0 + y) * stride + x0 - 1]) }
        }
        if hasTop && hasLeft { shift += 1 }
        dc = UInt8((sum + (1 << (shift - 1))) >> shift)
      }
      for y in 0..<size {
        let row = (y0 + y) * stride + x0
        for x in 0..<size { plane[row + x] = dc }
      }
    case 1:  // V_PRED
      for y in 0..<size {
        let dst = (y0 + y) * stride + x0
        if hasTop {
          let top = (y0 - 1) * stride + x0
          for x in 0..<size { plane[dst + x] = plane[top + x] }
        } else {
          for x in 0..<size { plane[dst + x] = 127 }
        }
      }
    case 2:  // H_PRED
      for y in 0..<size {
        let row = (y0 + y) * stride
        let val: UInt8 = hasLeft ? plane[row + x0 - 1] : 129
        for x in 0..<size { plane[row + x0 + x] = val }
      }
    default:  // TM_PRED
      let topLeft: Int =
        hasTop && hasLeft
        ? Int(plane[(y0 - 1) * stride + x0 - 1])
        : (hasTop ? 129 : 127)
      for y in 0..<size {
        let row = (y0 + y) * stride
        let leftVal = hasLeft ? Int(plane[row + x0 - 1]) : 129
        for x in 0..<size {
          let topVal = hasTop ? Int(plane[(y0 - 1) * stride + x0 + x]) : 127
          plane[row + x0 + x] = clampU8(leftVal + topVal - topLeft)
        }
      }
    }
  }

  static func predictSubblock4x4(
    mode: Int,
    plane: inout [UInt8],
    stride: Int,
    x0: Int,
    y0: Int,
    subX: Int,
    subY: Int
  ) {
    let px = x0 + subX * 4
    let py = y0 + subY * 4
    var a = InlineArray<8, Int>(repeating: 127)
    var l = InlineArray<4, Int>(repeating: 129)
    let p: Int
    if py > 0 {
      let topRow = (py - 1) * stride
      for i in 0..<4 { a[i] = Int(plane[topRow + px + i]) }
      let canUseTopRight = (subX < 3) || (subY == 0 && px + 4 < stride)
      if canUseTopRight && px + 4 < stride {
        for i in 0..<4 { a[4 + i] = Int(plane[topRow + min(px + 4 + i, stride - 1)]) }
      } else if subY > 0 && y0 > 0 {
        let mbTopRow = (y0 - 1) * stride
        for i in 0..<4 { a[4 + i] = Int(plane[mbTopRow + min(px + 4 + i, stride - 1)]) }
      } else if subY > 0 && y0 == 0 {
        for i in 4..<8 { a[i] = 127 }
      } else {
        for i in 4..<8 { a[i] = a[3] }
      }
    }
    if px > 0 {
      for i in 0..<4 { l[i] = Int(plane[(py + i) * stride + px - 1]) }
    }
    if py > 0 && px > 0 {
      p = Int(plane[(py - 1) * stride + px - 1])
    } else if py > 0 {
      p = 129
    } else {
      p = 127
    }
    writeSubblock4x4(mode: mode, a: a, l: l, p: p, plane: &plane, stride: stride, px: px, py: py)
  }

  @inline(__always)
  static func clampU8(_ v: Int) -> UInt8 {
    if v <= 0 { return 0 }
    if v >= 255 { return 255 }
    return UInt8(v)
  }

  static func yuv420ToRGBA8(
    yPlane: Span<UInt8>,
    uPlane: Span<UInt8>,
    vPlane: Span<UInt8>,
    yStride: Int,
    uvStride: Int,
    width: Int,
    height: Int
  ) -> RGBA8Framebuffer {
    var out = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
      let yRow = y * yStride
      let uvRow = (y >> 1) * uvStride
      let dstRow = y * width * 4
      for x in 0..<width {
        let yy = Double(yPlane[yRow + x]) - 16.0
        let uu = Double(uPlane[uvRow + (x >> 1)]) - 128.0
        let vv = Double(vPlane[uvRow + (x >> 1)]) - 128.0
        let o = dstRow + x * 4
        out[o] = clampDoubleByte(1.164383 * yy + 1.596027 * vv)
        out[o + 1] = clampDoubleByte(1.164383 * yy - 0.391762 * uu - 0.812968 * vv)
        out[o + 2] = clampDoubleByte(1.164383 * yy + 2.017232 * uu)
        out[o + 3] = 255
      }
    }
    return RGBA8Framebuffer(width: width, height: height, bytes: out)
  }

  @inline(__always)
  private static func clampDoubleByte(_ v: Double) -> UInt8 {
    guard v.isFinite else { return 0 }
    if v <= 0.0 { return 0 }
    if v >= 255.0 { return 255 }
    return UInt8(v.rounded(.toNearestOrEven))
  }
}

extension VP8TransformsAndPredict {
  @inline(__always)
  private static func avg2(_ u: Int, _ v: Int) -> Int { (u + v + 1) >> 1 }

  @inline(__always)
  private static func avg3(_ u: Int, _ v: Int, _ w: Int) -> Int { (u + 2 * v + w + 2) >> 2 }

  private static func writeBlock4x4(
    _ vals: borrowing InlineArray<16, Int>,
    plane: inout [UInt8],
    stride: Int,
    px: Int,
    py: Int
  ) {
    for y in 0..<4 {
      let dst = (py + y) * stride + px
      let src = y * 4
      for x in 0..<4 { plane[dst + x] = clampU8(vals[src + x]) }
    }
  }

  private static func writeSubblock4x4(
    mode: Int,
    a: borrowing InlineArray<8, Int>,
    l: borrowing InlineArray<4, Int>,
    p: Int,
    plane: inout [UInt8],
    stride: Int,
    px: Int,
    py: Int
  ) {
    switch mode {
    case 0:  // B_DC_PRED
      let dc = clampU8((a[0] + a[1] + a[2] + a[3] + l[0] + l[1] + l[2] + l[3] + 4) >> 3)
      for y in 0..<4 {
        let row = (py + y) * stride + px
        for x in 0..<4 { plane[row + x] = dc }
      }
    case 1:  // B_TM_PRED
      for y in 0..<4 {
        let row = (py + y) * stride + px
        for x in 0..<4 { plane[row + x] = clampU8(l[y] + a[x] - p) }
      }
    case 2:  // B_VE_PRED
      let t: InlineArray<4, Int> = [
        avg3(p, a[0], a[1]), avg3(a[0], a[1], a[2]),
        avg3(a[1], a[2], a[3]), avg3(a[2], a[3], a[4]),
      ]
      for y in 0..<4 {
        let row = (py + y) * stride + px
        for x in 0..<4 { plane[row + x] = clampU8(t[x]) }
      }
    case 3:  // B_HE_PRED
      let r: InlineArray<4, Int> = [
        avg3(p, l[0], l[1]), avg3(l[0], l[1], l[2]),
        avg3(l[1], l[2], l[3]), avg3(l[2], l[3], l[3]),
      ]
      for y in 0..<4 {
        let row = (py + y) * stride + px
        for x in 0..<4 { plane[row + x] = clampU8(r[y]) }
      }
    case 4:  // B_LD_PRED
      let d: InlineArray<7, Int> = [
        avg3(a[0], a[1], a[2]), avg3(a[1], a[2], a[3]), avg3(a[2], a[3], a[4]),
        avg3(a[3], a[4], a[5]), avg3(a[4], a[5], a[6]), avg3(a[5], a[6], a[7]),
        avg3(a[6], a[7], a[7]),
      ]
      for y in 0..<4 {
        let row = (py + y) * stride + px
        for x in 0..<4 { plane[row + x] = clampU8(d[x + y]) }
      }
    default:
      writeDirectionalSubblock4x4(
        mode: mode, a: a, l: l, p: p, plane: &plane, stride: stride, px: px, py: py
      )
    }
  }

  private static func writeDirectionalSubblock4x4(
    mode: Int,
    a: borrowing InlineArray<8, Int>,
    l: borrowing InlineArray<4, Int>,
    p: Int,
    plane: inout [UInt8],
    stride: Int,
    px: Int,
    py: Int
  ) {
    switch mode {
    case 5:  // B_RD_PRED
      let e: InlineArray<9, Int> = [l[3], l[2], l[1], l[0], p, a[0], a[1], a[2], a[3]]
      for y in 0..<4 {
        let row = (py + y) * stride + px
        for x in 0..<4 {
          let k = x - y + 4
          plane[row + x] = clampU8(avg3(e[k - 1], e[k], e[k + 1]))
        }
      }
    case 6:  // B_VR_PRED
      let vals: InlineArray<16, Int> = [
        avg2(p, a[0]), avg2(a[0], a[1]), avg2(a[1], a[2]), avg2(a[2], a[3]),
        avg3(l[0], p, a[0]), avg3(p, a[0], a[1]), avg3(a[0], a[1], a[2]), avg3(a[1], a[2], a[3]),
        avg3(l[1], l[0], p), avg2(p, a[0]), avg2(a[0], a[1]), avg2(a[1], a[2]),
        avg3(l[2], l[1], l[0]), avg3(l[0], p, a[0]), avg3(p, a[0], a[1]), avg3(a[0], a[1], a[2]),
      ]
      writeBlock4x4(vals, plane: &plane, stride: stride, px: px, py: py)
    case 7:  // B_VL_PRED
      for x in 0..<4 {
        plane[py * stride + px + x] = clampU8(avg2(a[x], a[x + 1]))
        plane[(py + 1) * stride + px + x] = clampU8(avg3(a[x], a[x + 1], a[x + 2]))
        plane[(py + 2) * stride + px + x] = clampU8(avg2(a[x + 1], a[x + 2]))
        plane[(py + 3) * stride + px + x] = clampU8(avg3(a[x + 1], a[x + 2], a[x + 3]))
      }
    case 8:  // B_HD_PRED
      let vals: InlineArray<16, Int> = [
        avg2(l[0], p), avg3(l[0], p, a[0]), avg3(p, a[0], a[1]), avg3(a[0], a[1], a[2]),
        avg2(l[1], l[0]), avg3(l[1], l[0], p), avg2(l[0], p), avg3(l[0], p, a[0]),
        avg2(l[2], l[1]), avg3(l[2], l[1], l[0]), avg2(l[1], l[0]), avg3(l[1], l[0], p),
        avg2(l[3], l[2]), avg3(l[3], l[2], l[1]), avg2(l[2], l[1]), avg3(l[2], l[1], l[0]),
      ]
      writeBlock4x4(vals, plane: &plane, stride: stride, px: px, py: py)
    default:  // B_HU_PRED (9)
      let vals: InlineArray<16, Int> = [
        avg2(l[0], l[1]), avg3(l[0], l[1], l[2]), avg2(l[1], l[2]), avg3(l[1], l[2], l[3]),
        avg2(l[1], l[2]), avg3(l[1], l[2], l[3]), avg2(l[2], l[3]), avg3(l[2], l[3], l[3]),
        avg2(l[2], l[3]), avg3(l[2], l[3], l[3]), l[3], l[3],
        l[3], l[3], l[3], l[3],
      ]
      writeBlock4x4(vals, plane: &plane, stride: stride, px: px, py: py)
    }
  }
}
