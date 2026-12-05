#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#elseif canImport(ucrt)
  private import ucrt
#endif

/// Built-in pure-Swift geometric vector font covering printable ASCII (`U+0020...U+007E`) plus
/// `.notdef` (glyph ID `0`) with closed quadratic Bezier contours.
///
/// Guarantees deterministic, legible rendering in both R8 atlas and Windfoil GPU outline modes
/// on bare headless Linux containers with zero installed system fonts.
public struct EmbeddedVectorFont: FontFace, Sendable {
  public let familyName: String
  public let styleName: String
  public let faceID: UInt64
  public let weight: FontWeight
  public let fontStyle: FontStyle
  public let metrics: FontMetrics
  public let glyphCount: Int = 96

  private let strokeWidth: Float
  private let monospaceAdvance: Float = 600.0
  private let kerningPairs: [UInt32: Float]

  public static let sansRegular = EmbeddedVectorFont(
    familyName: "SerenaSans", weight: .regular, fontStyle: .normal, isMonospace: false
  )
  public static let sansBold = EmbeddedVectorFont(
    familyName: "SerenaSans", weight: .bold, fontStyle: .normal, isMonospace: false
  )
  public static let monoRegular = EmbeddedVectorFont(
    familyName: "SerenaMono", weight: .regular, fontStyle: .normal, isMonospace: true
  )
  public static let monoBold = EmbeddedVectorFont(
    familyName: "SerenaMono", weight: .bold, fontStyle: .normal, isMonospace: true
  )

  public init(
    familyName: String = "SerenaSans",
    weight: FontWeight = .regular,
    fontStyle: FontStyle = .normal,
    isMonospace: Bool = false
  ) {
    self.familyName = familyName
    let wName = weight >= .bold ? "Bold" : (weight <= .light ? "Light" : "Regular")
    self.styleName = fontStyle == .normal ? wName : "\(wName) Italic"
    self.weight = weight
    self.fontStyle = fontStyle
    self.metrics = FontMetrics(
      unitsPerEm: 1_000,
      ascender: 800,
      descender: -200,
      lineGap: 0,
      xHeight: 500,
      capHeight: 700,
      underlinePosition: -100,
      underlineThickness: 58,
      isMonospace: isMonospace
    )
    let weightFactor = Float(weight.rawValue - 100) / 800.0
    self.strokeWidth = 56.0 + weightFactor * 74.0
    self.kerningPairs = isMonospace ? [:] : Self.defaultKerningTable()
    var id: UInt64 = isMonospace ? 0x5345_524D_4F4E_4F00 : 0x5345_5253_414E_5300
    id ^= UInt64(weight.rawValue) << 8
    id ^= UInt64(fontStyle.rawValue)
    self.faceID = id
  }

  public func glyphID(for scalar: Unicode.Scalar) -> UInt32 {
    let v = scalar.value
    if v >= 0x20 && v <= 0x7E {
      return v - 0x20 + 1
    }
    return 0
  }

  public func advanceWidth(for glyphID: UInt32) -> Float {
    if metrics.isMonospace {
      return monospaceAdvance
    }
    guard glyphID >= 1 && glyphID <= 95 else { return 600.0 }
    let ascii = UInt8(glyphID - 1 + 0x20)
    return Self.proportionalAdvance(for: ascii)
  }

  public func leftSideBearing(for glyphID: UInt32) -> Float {
    guard let outline = outline(for: glyphID), !outline.isEmpty else { return 0 }
    return outline.bounds.minX
  }

  public func kerning(left: UInt32, right: UInt32) -> Float {
    kerningPairs[(left << 16) | right] ?? 0.0
  }

  public func outline(for glyphID: UInt32) -> GlyphOutline? {
    guard glyphID < UInt32(glyphCount) else { return nil }
    let naturalAdv =
      glyphID == 0 ? 600.0 : Self.proportionalAdvance(for: UInt8(glyphID - 1 + 0x20))
    let targetAdv = metrics.isMonospace ? monospaceAdvance : naturalAdv
    let xShift = metrics.isMonospace ? (monospaceAdvance - naturalAdv) * 0.5 : 0.0

    var canvas = VectorGlyphCanvas(stroke: strokeWidth, xShift: xShift)
    if glyphID == 0 {
      EmbeddedVectorGlyphs.drawNotdef(into: &canvas, advance: naturalAdv)
    } else {
      let ascii = UInt8(glyphID - 1 + 0x20)
      EmbeddedVectorGlyphs.drawASCII(ascii, advance: naturalAdv, into: &canvas)
    }
    let contours = canvas.finish()
    let bounds = GlyphOutline.computeBounds(of: contours)
    return GlyphOutline(
      glyphID: glyphID,
      contours: contours,
      advanceWidth: targetAdv,
      leftSideBearing: bounds.isEmpty ? 0 : bounds.minX,
      bounds: bounds
    )
  }

  static func proportionalAdvance(for ascii: UInt8) -> Float {
    switch ascii {
    case 0x20: return 290
    case 0x21, 0x27, 0x2C, 0x2E, 0x3A, 0x3B, 0x69, 0x6C, 0x7C: return 280
    case 0x22, 0x28, 0x29, 0x5B, 0x5D, 0x66, 0x6A, 0x72, 0x74, 0x60: return 360
    case 0x49, 0x2F, 0x5C, 0x7B, 0x7D, 0x2D: return 380
    case 0x4A, 0x31, 0x63, 0x73, 0x76, 0x78, 0x79, 0x7A, 0x3F: return 500
    case 0x4D, 0x57, 0x6D, 0x77, 0x40, 0x25: return 760
    case 0x4F, 0x51, 0x47, 0x43, 0x44, 0x26: return 660
    default: return 580
    }
  }

  private static func defaultKerningTable() -> [UInt32: Float] {
    let pairs: [(UInt8, UInt8, Float)] = [
      (0x41, 0x56, -55), (0x41, 0x57, -45), (0x41, 0x54, -45), (0x41, 0x59, -55),
      (0x56, 0x41, -55), (0x57, 0x41, -45), (0x54, 0x41, -45), (0x59, 0x41, -55),
      (0x54, 0x6F, -45), (0x54, 0x65, -45), (0x54, 0x72, -35), (0x54, 0x79, -35),
      (0x4C, 0x54, -50), (0x4C, 0x56, -50), (0x4C, 0x57, -40), (0x4C, 0x59, -55),
      (0x50, 0x41, -45), (0x46, 0x41, -45), (0x57, 0x65, -30), (0x57, 0x6F, -30),
      (0x59, 0x6F, -45), (0x59, 0x65, -45), (0x56, 0x61, -35), (0x56, 0x65, -35),
      (0x56, 0x6F, -35), (0x41, 0x76, -30), (0x41, 0x77, -25), (0x41, 0x79, -30),
    ]
    var table: [UInt32: Float] = [:]
    table.reserveCapacity(pairs.count)
    for (l, r, val) in pairs {
      let lg = UInt32(l - 0x20 + 1)
      let rg = UInt32(r - 0x20 + 1)
      table[(lg << 16) | rg] = val
    }
    return table
  }
}

/// Closed quadratic contour builder for geometric vector glyphs (CCW solids, CW holes).
struct VectorGlyphCanvas {
  let stroke: Float
  let xShift: Float
  private var contours: [[QuadraticSegment]] = []

  init(stroke: Float, xShift: Float = 0) {
    self.stroke = stroke
    self.xShift = xShift
  }

  func finish() -> [[QuadraticSegment]] {
    contours
  }

  private func pt(_ x: Float, _ y: Float) -> SIMD2<Float> {
    SIMD2(x + xShift, y)
  }

  mutating func rect(x: Float, y: Float, w: Float, h: Float) {
    guard w > 0.5 && h > 0.5 else { return }
    let a = pt(x, y)
    let b = pt(x + w, y)
    let c = pt(x + w, y + h)
    let d = pt(x, y + h)
    contours.append([
      .line(from: a, to: b),
      .line(from: b, to: c),
      .line(from: c, to: d),
      .line(from: d, to: a),
    ])
  }

  mutating func rectHole(x: Float, y: Float, w: Float, h: Float) {
    guard w > 0.5 && h > 0.5 else { return }
    let a = pt(x, y)
    let b = pt(x, y + h)
    let c = pt(x + w, y + h)
    let d = pt(x + w, y)
    contours.append([
      .line(from: a, to: b),
      .line(from: b, to: c),
      .line(from: c, to: d),
      .line(from: d, to: a),
    ])
  }

  mutating func bar(
    x0: Float,
    y0: Float,
    x1: Float,
    y1: Float,
    thickness: Float? = nil
  ) {
    let t = thickness ?? stroke
    let dx = x1 - x0
    let dy = y1 - y0
    let len = (dx * dx + dy * dy).squareRoot()
    guard len > 0.5 else { return }
    let nx = -dy / len * (t * 0.5)
    let ny = dx / len * (t * 0.5)
    let a = pt(x0 - nx, y0 - ny)
    let b = pt(x1 - nx, y1 - ny)
    let c = pt(x1 + nx, y1 + ny)
    let d = pt(x0 + nx, y0 + ny)
    contours.append([
      .line(from: a, to: b),
      .line(from: b, to: c),
      .line(from: c, to: d),
      .line(from: d, to: a),
    ])
  }

  mutating func disc(cx: Float, cy: Float, rx: Float, ry: Float? = nil) {
    let rY = ry ?? rx
    guard rx > 0.5 && rY > 0.5 else { return }
    contours.append(ellipseContour(cx: cx, cy: cy, rx: rx, ry: rY, ccw: true))
  }

  mutating func ring(
    cx: Float,
    cy: Float,
    rx: Float,
    ry: Float,
    thickness: Float? = nil
  ) {
    let t = thickness ?? stroke
    guard rx > 1 && ry > 1 else { return }
    contours.append(ellipseContour(cx: cx, cy: cy, rx: rx, ry: ry, ccw: true))
    let irx = rx - t
    let iry = ry - t
    if irx > 2 && iry > 2 {
      contours.append(ellipseContour(cx: cx, cy: cy, rx: irx, ry: iry, ccw: false))
    }
  }

  /// Closed CCW elliptical arc band from `startDeg` to `endDeg` (`endDeg > startDeg`).
  mutating func arc(
    cx: Float,
    cy: Float,
    rx: Float,
    ry: Float,
    startDeg: Float,
    endDeg: Float,
    thickness: Float? = nil
  ) {
    let t = thickness ?? stroke
    let sweep = endDeg - startDeg
    guard sweep > 1.0 && rx > 1.0 && ry > 1.0 else { return }
    let steps = max(Int((sweep / 45.0).rounded(.up)), 1)
    let irx = max(rx - t, 1.0)
    let iry = max(ry - t, 1.0)
    var segs: [QuadraticSegment] = []
    segs.reserveCapacity(steps * 2 + 2)

    let outerSegs = arcSegments(
      cx: cx, cy: cy, rx: rx, ry: ry, startDeg: startDeg, endDeg: endDeg, steps: steps
    )
    let innerSegs = arcSegments(
      cx: cx, cy: cy, rx: irx, ry: iry, startDeg: endDeg, endDeg: startDeg, steps: steps
    )
    segs.append(contentsOf: outerSegs)
    if let outerEnd = outerSegs.last?.p2, let innerStart = innerSegs.first?.p0 {
      segs.append(.line(from: outerEnd, to: innerStart))
    }
    segs.append(contentsOf: innerSegs)
    if let innerEnd = innerSegs.last?.p2, let outerStart = outerSegs.first?.p0 {
      segs.append(.line(from: innerEnd, to: outerStart))
    }
    contours.append(segs)
  }

  private func ellipseContour(
    cx: Float,
    cy: Float,
    rx: Float,
    ry: Float,
    ccw: Bool
  ) -> [QuadraticSegment] {
    let start: Float = ccw ? 0.0 : 360.0
    let end: Float = ccw ? 360.0 : 0.0
    return arcSegments(cx: cx, cy: cy, rx: rx, ry: ry, startDeg: start, endDeg: end, steps: 8)
  }

  private func arcSegments(
    cx: Float,
    cy: Float,
    rx: Float,
    ry: Float,
    startDeg: Float,
    endDeg: Float,
    steps: Int
  ) -> [QuadraticSegment] {
    let degToRad: Float = 0.017453292519943295
    let delta = (endDeg - startDeg) / Float(steps)
    let halfRad = abs(delta) * 0.5 * degToRad
    let invCos = 1.0 / max(cosf(halfRad), 0.1)
    var out: [QuadraticSegment] = []
    out.reserveCapacity(steps)
    for s in 0..<steps {
      let a0 = (startDeg + delta * Float(s)) * degToRad
      let a1 = (startDeg + delta * Float(s + 1)) * degToRad
      let am = (a0 + a1) * 0.5
      let p0 = pt(cx + cosf(a0) * rx, cy + sinf(a0) * ry)
      let p1 = pt(cx + cosf(am) * rx * invCos, cy + sinf(am) * ry * invCos)
      let p2 = pt(cx + cosf(a1) * rx, cy + sinf(a1) * ry)
      out.append(QuadraticSegment(p0: p0, p1: p1, p2: p2))
    }
    return out
  }
}
