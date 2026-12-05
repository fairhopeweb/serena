/// Printable ASCII (`U+0020...U+007E`) and `.notdef` vector glyph recipes for `EmbeddedVectorFont`.
enum EmbeddedVectorGlyphs {
  static func drawNotdef(into c: inout VectorGlyphCanvas, advance: Float) {
    let s = c.stroke
    let x0: Float = 70
    let w = advance - 140
    c.rect(x: x0, y: 0, w: w, h: 700)
    c.rectHole(x: x0 + s, y: s, w: w - 2 * s, h: 700 - 2 * s)
  }

  static func drawASCII(_ code: UInt8, advance adv: Float, into c: inout VectorGlyphCanvas) {
    if code == 0x20 { return }
    if code >= 0x41 && code <= 0x5A {
      drawUppercase(code, adv: adv, into: &c)
    } else if code >= 0x61 && code <= 0x7A {
      drawLowercase(code, adv: adv, into: &c)
    } else if code >= 0x30 && code <= 0x39 {
      drawDigit(code, adv: adv, into: &c)
    } else {
      drawPunctuation(code, adv: adv, into: &c)
    }
  }

  private static func drawUppercase(_ code: UInt8, adv: Float, into c: inout VectorGlyphCanvas) {
    let s = c.stroke
    let l: Float = 60
    let r = adv - 60
    let mx = adv * 0.5
    let cap: Float = 700
    let mid: Float = 350

    switch code {
    case 0x41:  // A
      c.bar(x0: l + s * 0.5, y0: 0, x1: mx, y1: cap)
      c.bar(x0: mx, y0: cap, x1: r - s * 0.5, y1: 0)
      c.rect(x: l + (r - l) * 0.22, y: 220, w: (r - l) * 0.56, h: s)
    case 0x42:  // B
      let bR: Float = 175
      let cx = max(r - bR, l + s)
      c.rect(x: l, y: 0, w: s, h: cap)
      c.rect(x: l, y: cap - s, w: cx - l, h: s)
      c.rect(x: l, y: mid - s * 0.5, w: cx - l, h: s)
      c.rect(x: l, y: 0, w: cx - l, h: s)
      c.arc(cx: cx, cy: 525, rx: bR, ry: 175, startDeg: -90, endDeg: 90)
      c.arc(cx: cx, cy: 175, rx: bR, ry: 175, startDeg: -90, endDeg: 90)
    case 0x43:  // C
      c.arc(cx: mx + 20, cy: mid, rx: (r - l) * 0.52, ry: 350, startDeg: 38, endDeg: 322)
    case 0x44:  // D
      let rx = min((r - l) * 0.55, 290)
      let cx = r - rx
      c.rect(x: l, y: 0, w: s, h: cap)
      c.rect(x: l, y: cap - s, w: cx - l, h: s)
      c.rect(x: l, y: 0, w: cx - l, h: s)
      c.arc(cx: cx, cy: mid, rx: rx, ry: 350, startDeg: -90, endDeg: 90)
    case 0x45:  // E
      c.rect(x: l, y: 0, w: s, h: cap)
      c.rect(x: l, y: cap - s, w: r - l, h: s)
      c.rect(x: l, y: mid - s * 0.5, w: (r - l) * 0.82, h: s)
      c.rect(x: l, y: 0, w: r - l, h: s)
    case 0x46:  // F
      c.rect(x: l, y: 0, w: s, h: cap)
      c.rect(x: l, y: cap - s, w: r - l, h: s)
      c.rect(x: l, y: mid - s * 0.5, w: (r - l) * 0.80, h: s)
    case 0x47:  // G
      c.arc(cx: mx + 10, cy: mid, rx: (r - l) * 0.5, ry: 350, startDeg: 35, endDeg: 355)
      c.rect(x: mx + 10, y: mid - s * 0.5, w: r - (mx + 10), h: s)
      c.rect(x: r - s, y: 40, w: s, h: mid - 40)
    case 0x48:  // H
      c.rect(x: l, y: 0, w: s, h: cap)
      c.rect(x: r - s, y: 0, w: s, h: cap)
      c.rect(x: l, y: mid - s * 0.5, w: r - l, h: s)
    case 0x49:  // I
      c.rect(x: mx - s * 0.5, y: 0, w: s, h: cap)
      c.rect(x: l, y: cap - s, w: r - l, h: s)
      c.rect(x: l, y: 0, w: r - l, h: s)
    case 0x4A:  // J
      let rx = (r - l) * 0.5
      c.rect(x: r - s, y: 180, w: s, h: cap - 180)
      c.arc(cx: r - rx, cy: 180, rx: rx, ry: 180, startDeg: 180, endDeg: 360)
    case 0x4B:  // K
      c.rect(x: l, y: 0, w: s, h: cap)
      c.bar(x0: l + s * 0.6, y0: mid - 20, x1: r - s * 0.4, y1: cap)
      c.bar(x0: l + s * 1.4, y0: mid + 40, x1: r - s * 0.4, y1: 0)
    case 0x4C:  // L
      c.rect(x: l, y: 0, w: s, h: cap)
      c.rect(x: l, y: 0, w: r - l, h: s)
    case 0x4D:  // M
      c.rect(x: l, y: 0, w: s, h: cap)
      c.rect(x: r - s, y: 0, w: s, h: cap)
      c.bar(x0: l + s * 0.5, y0: cap - 10, x1: mx, y1: 180)
      c.bar(x0: mx, y0: 180, x1: r - s * 0.5, y1: cap - 10)
    default:
      drawUppercaseSecondHalf(code, adv: adv, into: &c)
    }
  }

  private static func drawUppercaseSecondHalf(
    _ code: UInt8,
    adv: Float,
    into c: inout VectorGlyphCanvas
  ) {
    let s = c.stroke
    let l: Float = 60
    let r = adv - 60
    let mx = adv * 0.5
    let cap: Float = 700
    let mid: Float = 350

    switch code {
    case 0x4E:  // N
      c.rect(x: l, y: 0, w: s, h: cap)
      c.rect(x: r - s, y: 0, w: s, h: cap)
      c.bar(x0: l + s * 0.5, y0: cap - 15, x1: r - s * 0.5, y1: 15)
    case 0x4F:  // O
      c.ring(cx: mx, cy: mid, rx: (r - l) * 0.5, ry: 350)
    case 0x50:  // P
      let bR: Float = 185
      let cx = max(r - bR, l + s)
      c.rect(x: l, y: 0, w: s, h: cap)
      c.rect(x: l, y: cap - s, w: cx - l, h: s)
      c.rect(x: l, y: 330, w: cx - l, h: s)
      c.arc(cx: cx, cy: 515, rx: bR, ry: 185, startDeg: -90, endDeg: 90)
    case 0x51:  // Q
      c.ring(cx: mx, cy: mid, rx: (r - l) * 0.5, ry: 350)
      c.bar(x0: mx + 40, y0: 170, x1: r, y1: -50)
    case 0x52:  // R
      let bR: Float = 185
      let cx = max(r - bR, l + s)
      c.rect(x: l, y: 0, w: s, h: cap)
      c.rect(x: l, y: cap - s, w: cx - l, h: s)
      c.rect(x: l, y: 330, w: cx - l, h: s)
      c.arc(cx: cx, cy: 515, rx: bR, ry: 185, startDeg: -90, endDeg: 90)
      c.bar(x0: cx - 20, y0: 345, x1: r - s * 0.3, y1: 0)
    case 0x53:  // S
      let rx = (r - l) * 0.5
      c.arc(cx: mx, cy: 525, rx: rx, ry: 175, startDeg: 25, endDeg: 270)
      c.arc(cx: mx, cy: 175, rx: rx, ry: 175, startDeg: -155, endDeg: 90)
    case 0x54:  // T
      c.rect(x: l, y: cap - s, w: r - l, h: s)
      c.rect(x: mx - s * 0.5, y: 0, w: s, h: cap)
    case 0x55:  // U
      let rx = (r - l) * 0.5
      c.rect(x: l, y: 210, w: s, h: cap - 210)
      c.rect(x: r - s, y: 210, w: s, h: cap - 210)
      c.arc(cx: mx, cy: 210, rx: rx, ry: 210, startDeg: 180, endDeg: 360)
    case 0x56:  // V
      c.bar(x0: l + s * 0.4, y0: cap, x1: mx, y1: 0)
      c.bar(x0: mx, y0: 0, x1: r - s * 0.4, y1: cap)
    case 0x57:  // W
      let q1 = l + (r - l) * 0.25
      let q3 = l + (r - l) * 0.75
      c.bar(x0: l + s * 0.4, y0: cap, x1: q1, y1: 0)
      c.bar(x0: q1, y0: 0, x1: mx, y1: 480)
      c.bar(x0: mx, y0: 480, x1: q3, y1: 0)
      c.bar(x0: q3, y0: 0, x1: r - s * 0.4, y1: cap)
    case 0x58:  // X
      c.bar(x0: l + s * 0.4, y0: cap, x1: r - s * 0.4, y1: 0)
      c.bar(x0: r - s * 0.4, y0: cap, x1: l + s * 0.4, y1: 0)
    case 0x59:  // Y
      c.bar(x0: l + s * 0.4, y0: cap, x1: mx, y1: 330)
      c.bar(x0: r - s * 0.4, y0: cap, x1: mx, y1: 330)
      c.rect(x: mx - s * 0.5, y: 0, w: s, h: 350)
    case 0x5A:  // Z
      c.rect(x: l, y: cap - s, w: r - l, h: s)
      c.rect(x: l, y: 0, w: r - l, h: s)
      c.bar(x0: r - s * 0.4, y0: cap - s * 0.4, x1: l + s * 0.4, y1: s * 0.4)
    default:
      break
    }
  }

  private static func drawLowercase(_ code: UInt8, adv: Float, into c: inout VectorGlyphCanvas) {
    let s = c.stroke
    let l: Float = 65
    let r = adv - 65
    let mx = adv * 0.5
    let xh: Float = 500
    let rx = (r - l) * 0.5

    switch code {
    case 0x61:  // a
      c.arc(cx: mx, cy: 345, rx: rx, ry: 155, startDeg: 0, endDeg: 155)
      c.rect(x: r - s, y: 0, w: s, h: 350)
      c.arc(cx: mx - 10, cy: 145, rx: rx, ry: 145, startDeg: 65, endDeg: 325)
      c.rect(x: mx - 10, y: 210, w: r - mx, h: s * 0.9)
    case 0x62:  // b
      c.rect(x: l, y: 0, w: s, h: 720)
      c.arc(cx: l + rx, cy: 250, rx: rx, ry: 250, startDeg: -110, endDeg: 110)
    case 0x63:  // c
      c.arc(cx: mx + 15, cy: 250, rx: rx, ry: 250, startDeg: 40, endDeg: 320)
    case 0x64:  // d
      c.rect(x: r - s, y: 0, w: s, h: 720)
      c.arc(cx: r - rx, cy: 250, rx: rx, ry: 250, startDeg: 70, endDeg: 290)
    case 0x65:  // e
      c.arc(cx: mx, cy: 250, rx: rx, ry: 250, startDeg: 0, endDeg: 325)
      c.rect(x: l + s * 0.3, y: 235, w: r - l - s * 0.6, h: s * 0.85)
    case 0x66:  // f
      c.rect(x: mx - s * 0.5, y: 0, w: s, h: 580)
      c.arc(cx: mx + 85, cy: 580, rx: 125, ry: 130, startDeg: 75, endDeg: 180)
      c.rect(x: l, y: xh - s, w: r - l, h: s)
    case 0x67:  // g
      c.rect(x: r - s, y: -40, w: s, h: 540)
      c.arc(cx: r - rx, cy: 250, rx: rx, ry: 250, startDeg: 70, endDeg: 290)
      c.arc(cx: mx, cy: -40, rx: rx, ry: 150, startDeg: 205, endDeg: 360)
    case 0x68:  // h
      c.rect(x: l, y: 0, w: s, h: 720)
      c.rect(x: r - s, y: 0, w: s, h: 320)
      c.arc(cx: mx, cy: 320, rx: rx, ry: 180, startDeg: 0, endDeg: 170)
    case 0x69:  // i
      c.rect(x: mx - s * 0.5, y: 0, w: s, h: xh)
      c.disc(cx: mx, cy: 640, rx: s * 0.62)
    case 0x6A:  // j
      c.rect(x: mx, y: -40, w: s, h: xh + 40)
      c.arc(cx: mx - 60, cy: -40, rx: 110, ry: 140, startDeg: 220, endDeg: 360)
      c.disc(cx: mx + s * 0.5, cy: 640, rx: s * 0.62)
    case 0x6B:  // k
      c.rect(x: l, y: 0, w: s, h: 720)
      c.bar(x0: l + s * 0.7, y0: 210, x1: r - s * 0.3, y1: xh)
      c.bar(x0: l + s * 1.3, y0: 270, x1: r - s * 0.3, y1: 0)
    case 0x6C:  // l
      c.rect(x: mx - s * 0.5, y: 0, w: s, h: 720)
    case 0x6D:  // m
      let half = (r - l) * 0.5
      let aR = half * 0.55
      c.rect(x: l, y: 0, w: s, h: xh)
      c.rect(x: mx - s * 0.5, y: 0, w: s, h: 340)
      c.rect(x: r - s, y: 0, w: s, h: 340)
      c.arc(cx: l + half * 0.5, cy: 340, rx: aR, ry: 160, startDeg: 0, endDeg: 165)
      c.arc(cx: mx + half * 0.5, cy: 340, rx: aR, ry: 160, startDeg: 0, endDeg: 165)
    default:
      drawLowercaseSecondHalf(code, adv: adv, into: &c)
    }
  }

  private static func drawLowercaseSecondHalf(
    _ code: UInt8,
    adv: Float,
    into c: inout VectorGlyphCanvas
  ) {
    let s = c.stroke
    let l: Float = 65
    let r = adv - 65
    let mx = adv * 0.5
    let xh: Float = 500
    let rx = (r - l) * 0.5

    switch code {
    case 0x6E:  // n
      c.rect(x: l, y: 0, w: s, h: xh)
      c.rect(x: r - s, y: 0, w: s, h: 320)
      c.arc(cx: mx, cy: 320, rx: rx, ry: 180, startDeg: 0, endDeg: 170)
    case 0x6F:  // o
      c.ring(cx: mx, cy: 250, rx: rx, ry: 250)
    case 0x70:  // p
      c.rect(x: l, y: -190, w: s, h: 690)
      c.arc(cx: l + rx, cy: 250, rx: rx, ry: 250, startDeg: -110, endDeg: 110)
    case 0x71:  // q
      c.rect(x: r - s, y: -190, w: s, h: 690)
      c.arc(cx: r - rx, cy: 250, rx: rx, ry: 250, startDeg: 70, endDeg: 290)
    case 0x72:  // r
      c.rect(x: l + 10, y: 0, w: s, h: xh)
      c.arc(cx: r - 20, cy: 340, rx: max(r - l - 30, s + 40), ry: 160, startDeg: 75, endDeg: 180)
    case 0x73:  // s
      c.arc(cx: mx, cy: 375, rx: rx, ry: 125, startDeg: 25, endDeg: 270)
      c.arc(cx: mx, cy: 125, rx: rx, ry: 125, startDeg: -155, endDeg: 90)
    case 0x74:  // t
      c.rect(x: mx - s * 0.5, y: 90, w: s, h: 590)
      c.arc(cx: mx + 65, cy: 110, rx: 105, ry: 110, startDeg: 180, endDeg: 290)
      c.rect(x: l, y: xh - s, w: r - l, h: s)
    case 0x75:  // u
      c.rect(x: l, y: 180, w: s, h: xh - 180)
      c.rect(x: r - s, y: 0, w: s, h: xh)
      c.arc(cx: mx, cy: 180, rx: rx, ry: 180, startDeg: 180, endDeg: 350)
    case 0x76:  // v
      c.bar(x0: l + s * 0.4, y0: xh, x1: mx, y1: 0)
      c.bar(x0: mx, y0: 0, x1: r - s * 0.4, y1: xh)
    case 0x77:  // w
      let q1 = l + (r - l) * 0.25
      let q3 = l + (r - l) * 0.75
      c.bar(x0: l + s * 0.4, y0: xh, x1: q1, y1: 0)
      c.bar(x0: q1, y0: 0, x1: mx, y1: 370)
      c.bar(x0: mx, y0: 370, x1: q3, y1: 0)
      c.bar(x0: q3, y0: 0, x1: r - s * 0.4, y1: xh)
    case 0x78:  // x
      c.bar(x0: l + s * 0.4, y0: xh, x1: r - s * 0.4, y1: 0)
      c.bar(x0: r - s * 0.4, y0: xh, x1: l + s * 0.4, y1: 0)
    case 0x79:  // y
      c.bar(x0: l + s * 0.4, y0: xh, x1: mx, y1: 30)
      c.bar(x0: r - s * 0.4, y0: xh, x1: mx - 90, y1: -190)
    case 0x7A:  // z
      c.rect(x: l, y: xh - s, w: r - l, h: s)
      c.rect(x: l, y: 0, w: r - l, h: s)
      c.bar(x0: r - s * 0.4, y0: xh - s * 0.4, x1: l + s * 0.4, y1: s * 0.4)
    default:
      break
    }
  }
}

extension EmbeddedVectorGlyphs {
  private static func drawDigit(_ code: UInt8, adv: Float, into c: inout VectorGlyphCanvas) {
    let s = c.stroke
    let l: Float = 70
    let r = adv - 70
    let mx = adv * 0.5
    let rx = (r - l) * 0.5

    switch code {
    case 0x30:  // 0
      c.ring(cx: mx, cy: 350, rx: rx, ry: 350)
      c.bar(x0: l + 70, y0: 150, x1: r - 70, y1: 550, thickness: s * 0.65)
    case 0x31:  // 1
      c.rect(x: mx - s * 0.5, y: 0, w: s, h: 700)
      c.bar(x0: l + 40, y0: 560, x1: mx, y1: 685)
      c.rect(x: l + 20, y: 0, w: r - l - 40, h: s)
    case 0x32:  // 2
      c.arc(cx: mx, cy: 520, rx: rx, ry: 180, startDeg: -20, endDeg: 175)
      c.bar(x0: r - s * 0.4, y0: 470, x1: l + s * 0.4, y1: s * 0.5)
      c.rect(x: l, y: 0, w: r - l, h: s)
    case 0x33:  // 3
      c.arc(cx: mx, cy: 525, rx: rx, ry: 175, startDeg: -90, endDeg: 155)
      c.arc(cx: mx, cy: 175, rx: rx, ry: 175, startDeg: -155, endDeg: 90)
    case 0x34:  // 4
      c.rect(x: r - s - 40, y: 0, w: s, h: 700)
      c.rect(x: l, y: 210, w: r - l, h: s)
      c.bar(x0: l + s * 0.4, y0: 240, x1: r - s * 0.7 - 40, y1: 685)
    case 0x35:  // 5
      c.rect(x: l, y: 700 - s, w: r - l, h: s)
      c.rect(x: l, y: 360, w: s, h: 340)
      c.arc(cx: mx, cy: 210, rx: rx, ry: 210, startDeg: -165, endDeg: 135)
    case 0x36:  // 6
      c.ring(cx: mx, cy: 215, rx: rx, ry: 215)
      c.arc(cx: mx + 20, cy: 360, rx: rx, ry: 340, startDeg: 60, endDeg: 180)
    case 0x37:  // 7
      c.rect(x: l, y: 700 - s, w: r - l, h: s)
      c.bar(x0: r - s * 0.4, y0: 700 - s * 0.4, x1: mx - 60, y1: 0)
    case 0x38:  // 8
      c.ring(cx: mx, cy: 530, rx: rx * 0.92, ry: 170)
      c.ring(cx: mx, cy: 185, rx: rx, ry: 185)
    case 0x39:  // 9
      c.ring(cx: mx, cy: 485, rx: rx, ry: 215)
      c.arc(cx: mx - 20, cy: 340, rx: rx, ry: 340, startDeg: 240, endDeg: 360)
    default:
      break
    }
  }

  private static func drawPunctuation(_ code: UInt8, adv: Float, into c: inout VectorGlyphCanvas) {
    let s = c.stroke
    let l: Float = 60
    let r = adv - 60
    let mx = adv * 0.5

    switch code {
    case 0x21:  // !
      c.rect(x: mx - s * 0.5, y: 200, w: s, h: 500)
      c.disc(cx: mx, cy: 60, rx: s * 0.65)
    case 0x22:  // "
      c.rect(x: mx - s * 1.1, y: 490, w: s * 0.8, h: 210)
      c.rect(x: mx + s * 0.3, y: 490, w: s * 0.8, h: 210)
    case 0x23:  // #
      c.bar(x0: mx - 110, y0: 40, x1: mx - 50, y1: 660, thickness: s * 0.85)
      c.bar(x0: mx + 50, y0: 40, x1: mx + 110, y1: 660, thickness: s * 0.85)
      c.rect(x: l, y: 440, w: r - l, h: s * 0.85)
      c.rect(x: l, y: 200, w: r - l, h: s * 0.85)
    case 0x24:  // $
      let rx = (r - l) * 0.48
      c.rect(x: mx - s * 0.4, y: -70, w: s * 0.8, h: 830)
      c.arc(cx: mx, cy: 500, rx: rx, ry: 155, startDeg: 25, endDeg: 270)
      c.arc(cx: mx, cy: 195, rx: rx, ry: 155, startDeg: -155, endDeg: 90)
    case 0x25:  // %
      c.bar(x0: l + 40, y0: 20, x1: r - 40, y1: 680, thickness: s * 0.8)
      c.ring(cx: l + 135, cy: 550, rx: 120, ry: 120, thickness: s * 0.75)
      c.ring(cx: r - 135, cy: 150, rx: 120, ry: 120, thickness: s * 0.75)
    case 0x26:  // &
      c.ring(cx: mx - 30, cy: 530, rx: 145, ry: 155)
      c.arc(cx: mx - 25, cy: 190, rx: 195, ry: 190, startDeg: 110, endDeg: 350)
      c.bar(x0: mx - 100, y0: 410, x1: r - 20, y1: 10)
    case 0x27:  // '
      c.rect(x: mx - s * 0.45, y: 490, w: s * 0.9, h: 210)
    case 0x28:  // (
      c.arc(cx: r + 80, cy: 300, rx: 220, ry: 440, startDeg: 125, endDeg: 235)
    case 0x29:  // )
      c.arc(cx: l - 80, cy: 300, rx: 220, ry: 440, startDeg: -55, endDeg: 55)
    case 0x2A:  // *
      c.rect(x: mx - s * 0.4, y: 360, w: s * 0.8, h: 320)
      c.bar(x0: mx - 140, y0: 440, x1: mx + 140, y1: 600, thickness: s * 0.8)
      c.bar(x0: mx - 140, y0: 600, x1: mx + 140, y1: 440, thickness: s * 0.8)
    case 0x2B:  // +
      c.rect(x: l, y: 310, w: r - l, h: s)
      c.rect(x: mx - s * 0.5, y: 120, w: s, h: 460)
    case 0x2C:  // ,
      c.disc(cx: mx, cy: 55, rx: s * 0.6)
      c.bar(x0: mx + 10, y0: 45, x1: mx - 50, y1: -120, thickness: s * 0.75)
    case 0x2D:  // -
      c.rect(x: l, y: 290, w: r - l, h: s)
    case 0x2E:  // .
      c.disc(cx: mx, cy: 55, rx: s * 0.65)
    case 0x2F:  // /
      c.bar(x0: l + 10, y0: -50, x1: r - 10, y1: 720)
    default:
      drawPunctuationRest(code, adv: adv, into: &c)
    }
  }

  private static func drawPunctuationRest(
    _ code: UInt8,
    adv: Float,
    into c: inout VectorGlyphCanvas
  ) {
    let s = c.stroke
    let l: Float = 60
    let r = adv - 60
    let mx = adv * 0.5

    switch code {
    case 0x3A:  // :
      c.disc(cx: mx, cy: 420, rx: s * 0.65)
      c.disc(cx: mx, cy: 60, rx: s * 0.65)
    case 0x3B:  // ;
      c.disc(cx: mx, cy: 420, rx: s * 0.65)
      c.disc(cx: mx, cy: 60, rx: s * 0.6)
      c.bar(x0: mx + 10, y0: 50, x1: mx - 50, y1: -120, thickness: s * 0.75)
    case 0x3C:  // <
      c.bar(x0: r - 20, y0: 550, x1: l + 20, y1: 350)
      c.bar(x0: l + 20, y0: 350, x1: r - 20, y1: 150)
    case 0x3D:  // =
      c.rect(x: l, y: 420, w: r - l, h: s)
      c.rect(x: l, y: 220, w: r - l, h: s)
    case 0x3E:  // >
      c.bar(x0: l + 20, y0: 550, x1: r - 20, y1: 350)
      c.bar(x0: r - 20, y0: 350, x1: l + 20, y1: 150)
    case 0x3F:  // ?
      c.arc(cx: mx, cy: 525, rx: (r - l) * 0.5, ry: 175, startDeg: -70, endDeg: 175)
      c.rect(x: mx - s * 0.5, y: 205, w: s, h: 170)
      c.disc(cx: mx, cy: 60, rx: s * 0.65)
    case 0x40:  // @
      c.arc(
        cx: mx, cy: 330, rx: (r - l) * 0.5, ry: 340, startDeg: -50, endDeg: 280, thickness: s * 0.8)
      c.ring(cx: mx - 10, cy: 330, rx: 150, ry: 165, thickness: s * 0.8)
      c.rect(x: mx + 105, y: 180, w: s * 0.8, h: 310)
    case 0x5B:  // [
      c.rect(x: l + 20, y: -100, w: s, h: 820)
      c.rect(x: l + 20, y: 720 - s, w: r - l - 20, h: s)
      c.rect(x: l + 20, y: -100, w: r - l - 20, h: s)
    case 0x5C:  // \
      c.bar(x0: l + 10, y0: 720, x1: r - 10, y1: -50)
    case 0x5D:  // ]
      c.rect(x: r - s - 20, y: -100, w: s, h: 820)
      c.rect(x: l, y: 720 - s, w: r - l - 20, h: s)
      c.rect(x: l, y: -100, w: r - l - 20, h: s)
    case 0x5E:  // ^
      c.bar(x0: l + 40, y0: 440, x1: mx, y1: 690)
      c.bar(x0: mx, y0: 690, x1: r - 40, y1: 440)
    case 0x5F:  // _
      c.rect(x: 20, y: -120, w: adv - 40, h: s * 0.85)
    case 0x60:  // `
      c.bar(x0: mx - 50, y0: 710, x1: mx + 50, y1: 550)
    case 0x7B:  // {
      c.arc(cx: r, cy: 520, rx: 140, ry: 200, startDeg: 90, endDeg: 180)
      c.arc(cx: l, cy: 310, rx: 120, ry: 120, startDeg: -60, endDeg: 60)
      c.arc(cx: r, cy: 100, rx: 140, ry: 200, startDeg: 180, endDeg: 270)
    case 0x7C:  // |
      c.rect(x: mx - s * 0.5, y: -120, w: s, h: 880)
    case 0x7D:  // }
      c.arc(cx: l, cy: 520, rx: 140, ry: 200, startDeg: 0, endDeg: 90)
      c.arc(cx: r, cy: 310, rx: 120, ry: 120, startDeg: 120, endDeg: 240)
      c.arc(cx: l, cy: 100, rx: 140, ry: 200, startDeg: 270, endDeg: 360)
    case 0x7E:  // ~
      let q = (r - l) * 0.25
      c.arc(cx: l + q, cy: 310, rx: q + 20, ry: 100, startDeg: 10, endDeg: 175)
      c.arc(cx: r - q, cy: 360, rx: q + 20, ry: 100, startDeg: 190, endDeg: 355)
    default:
      drawNotdef(into: &c, advance: adv)
    }
  }
}
