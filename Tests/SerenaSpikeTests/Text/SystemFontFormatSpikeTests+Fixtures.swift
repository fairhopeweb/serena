import SerenaRender

/// Self-contained binary font fixture builders for `SystemFontFormatSpikeTests`.
enum SpikeFontBuilder {
  static func u16(_ v: UInt16, _ out: inout [UInt8]) {
    out.append(UInt8(v >> 8))
    out.append(UInt8(v & 0xFF))
  }

  static func i16(_ v: Int16, _ out: inout [UInt8]) {
    u16(UInt16(bitPattern: v), &out)
  }

  static func u24(_ v: UInt32, _ out: inout [UInt8]) {
    out.append(UInt8((v >> 16) & 0xFF))
    out.append(UInt8((v >> 8) & 0xFF))
    out.append(UInt8(v & 0xFF))
  }

  static func u32(_ v: UInt32, _ out: inout [UInt8]) {
    out.append(UInt8((v >> 24) & 0xFF))
    out.append(UInt8((v >> 16) & 0xFF))
    out.append(UInt8((v >> 8) & 0xFF))
    out.append(UInt8(v & 0xFF))
  }

  static func fixed(_ v: Float, _ out: inout [UInt8]) {
    u32(UInt32(bitPattern: Int32((v * 65_536.0).rounded())), &out)
  }

  static func f214(_ v: Float, _ out: inout [UInt8]) {
    i16(Int16((v * 16_384.0).rounded()), &out)
  }

  static func tag(_ s: String, _ out: inout [UInt8]) {
    out.append(contentsOf: s.utf8.prefix(4))
  }

  static func assembleSFNT(sig: UInt32 = 0x0001_0000, tables raw: [(String, [UInt8])]) -> [UInt8] {
    let tables = raw.sorted { $0.0 < $1.0 }
    var out: [UInt8] = []
    u32(sig, &out)
    u16(UInt16(tables.count), &out)
    u16(128, &out)
    u16(3, &out)
    u16(16, &out)
    var off = 12 + tables.count * 16
    for (t, d) in tables {
      tag(t, &out)
      u32(0, &out)
      u32(UInt32(off), &out)
      u32(UInt32(d.count), &out)
      off += (d.count + 3) & ~3
    }
    for (_, d) in tables {
      out.append(contentsOf: d)
      while out.count % 4 != 0 { out.append(0) }
    }
    return out
  }

  static func packTTC(_ faces: [[UInt8]]) -> [UInt8] {
    var out: [UInt8] = []
    tag("ttcf", &out)
    u32(0x0001_0000, &out)
    u32(UInt32(faces.count), &out)
    var cur = 12 + faces.count * 4
    var offs: [Int] = []
    for f in faces {
      offs.append(cur)
      cur += (f.count + 3) & ~3
    }
    for o in offs { u32(UInt32(o), &out) }
    for (f, base) in zip(faces, offs) {
      var p = f
      let n = Int((UInt16(p[4]) << 8) | UInt16(p[5]))
      for i in 0..<n {
        let pos = 12 + i * 16 + 8
        let orig =
          (UInt32(p[pos]) << 24) | (UInt32(p[pos + 1]) << 16)
          | (UInt32(p[pos + 2]) << 8) | UInt32(p[pos + 3])
        let rel = orig + UInt32(base)
        p[pos] = UInt8(rel >> 24)
        p[pos + 1] = UInt8((rel >> 16) & 0xFF)
        p[pos + 2] = UInt8((rel >> 8) & 0xFF)
        p[pos + 3] = UInt8(rel & 0xFF)
      }
      out.append(contentsOf: p)
      while out.count % 4 != 0 { out.append(0) }
    }
    return out
  }

  static func baseTables(
    family: String, style: String, numGlyphs: UInt16, mappings: [(UInt32, UInt32)],
    advances: [UInt16], longLoca: Bool = false, cffMaxp: Bool = false
  ) -> [(String, [UInt8])] {
    var head = [UInt8](repeating: 0, count: 54)
    head[1] = 1
    head[12] = 0x5F
    head[13] = 0x0F
    head[14] = 0x3C
    head[15] = 0xF5
    head[18] = 0x03
    head[19] = 0xE8
    head[51] = longLoca ? 1 : 0
    var maxp: [UInt8] = []
    u32(cffMaxp ? 0x0000_5000 : 0x0001_0000, &maxp)
    u16(numGlyphs, &maxp)
    var hhea = [UInt8](repeating: 0, count: 36)
    hhea[1] = 1
    hhea[4] = 0x03
    hhea[5] = 0x20
    hhea[6] = 0xFF
    hhea[7] = 0x38
    hhea[34] = UInt8(numGlyphs >> 8)
    hhea[35] = UInt8(numGlyphs & 0xFF)
    var hmtx: [UInt8] = []
    for a in advances {
      u16(a, &hmtx)
      i16(0, &hmtx)
    }
    return [
      ("cmap", buildCmap(mappings)), ("head", head), ("hhea", hhea),
      ("hmtx", hmtx), ("maxp", maxp), ("name", buildName(family: family, style: style)),
    ]
  }

  private static func buildCmap(_ mappings: [(UInt32, UInt32)]) -> [UInt8] {
    let sorted = mappings.sorted { $0.0 < $1.0 }
    var cmap: [UInt8] = []
    u16(0, &cmap)
    u16(1, &cmap)
    u16(3, &cmap)
    u16(10, &cmap)
    u32(12, &cmap)
    u16(12, &cmap)
    u16(0, &cmap)
    u32(UInt32(16 + sorted.count * 12), &cmap)
    u32(0, &cmap)
    u32(UInt32(sorted.count), &cmap)
    for (sc, g) in sorted {
      u32(sc, &cmap)
      u32(sc, &cmap)
      u32(g, &cmap)
    }
    return cmap
  }

  private static func buildName(family: String, style: String) -> [UInt8] {
    var strBuf: [UInt8] = []
    let fStart = strBuf.count
    for c in family.utf16 { u16(c, &strBuf) }
    let fLen = strBuf.count - fStart
    let sStart = strBuf.count
    for c in style.utf16 { u16(c, &strBuf) }
    let sLen = strBuf.count - sStart
    var name: [UInt8] = []
    u16(0, &name)
    u16(2, &name)
    u16(30, &name)
    for (id, len, start) in [(UInt16(1), fLen, fStart), (UInt16(2), sLen, sStart)] {
      u16(3, &name)
      u16(1, &name)
      u16(0x0409, &name)
      u16(id, &name)
      u16(UInt16(len), &name)
      u16(UInt16(start), &name)
    }
    name.append(contentsOf: strBuf)
    return name
  }

  static func simpleRectGlyf(_ x1: Int16, _ y1: Int16) -> [UInt8] {
    var g: [UInt8] = []
    i16(1, &g)
    i16(0, &g)
    i16(0, &g)
    i16(x1, &g)
    i16(y1, &g)
    u16(3, &g)
    u16(0, &g)
    g.append(contentsOf: [1, 1, 1, 1])
    for x: Int16 in [0, x1, 0, -x1] { i16(x, &g) }
    for y: Int16 in [0, 0, y1, 0] { i16(y, &g) }
    while g.count % 4 != 0 { g.append(0) }
    return g
  }
}

extension SpikeFontBuilder {
  static func buildRectTTF(family: String, style: String, width: Int16) -> [UInt8] {
    let g1 = simpleRectGlyf(width, 600)
    var loca: [UInt8] = []
    u16(0, &loca)
    u16(0, &loca)
    u16(UInt16(g1.count / 2), &loca)
    var t = baseTables(
      family: family, style: style, numGlyphs: 2,
      mappings: [(0x41, 1)], advances: [500, UInt16(width + 80)]
    )
    t.append(("glyf", g1))
    t.append(("loca", loca))
    return assembleSFNT(tables: t)
  }

  static func buildCFFOTF() -> [UInt8] {
    func cffIdx(_ items: [[UInt8]]) -> [UInt8] {
      var o: [UInt8] = []
      u16(UInt16(items.count), &o)
      if items.isEmpty { return o }
      o.append(2)
      var cur: UInt16 = 1
      u16(cur, &o)
      for it in items {
        cur += UInt16(it.count)
        u16(cur, &o)
      }
      for it in items { o.append(contentsOf: it) }
      return o
    }
    func i32(_ v: Int) -> [UInt8] {
      let b = UInt32(bitPattern: Int32(v))
      return [29, UInt8(b >> 24), UInt8((b >> 16) & 0xFF), UInt8((b >> 8) & 0xFF), UInt8(b & 0xFF)]
    }
    let lsubr: [UInt8] = [28, 1, 144, 6, 11]
    let cs1: [UInt8] =
      [139, 139, 21, 32, 10]
      + [139, 28, 0, 200, 139, 28, 0, 200, 28, 0xFF, 0x38, 28, 0, 100, 8]
      + [28, 0xFF, 0x38, 6, 14]
    let hdr: [UInt8] = [1, 0, 4, 2]
    let nm = cffIdx([Array("SpikeCFF".utf8)])
    let st = cffIdx([])
    let gs = cffIdx([])
    let cs = cffIdx([[14], cs1])
    let priv = i32(6) + [19] + cffIdx([lsubr])
    let topPh = i32(0) + [17] + i32(6) + i32(0) + [18]
    let base = hdr.count + nm.count + cffIdx([topPh]).count + st.count + gs.count
    let top = i32(base) + [17] + i32(6) + i32(base + cs.count) + [18]
    let cff = hdr + nm + cffIdx([top]) + st + gs + cs + priv
    var t = baseTables(
      family: "SpikeCFF", style: "Regular", numGlyphs: 2,
      mappings: [(0x41, 1)], advances: [600, 600], cffMaxp: true
    )
    t.append(("CFF ", cff))
    return assembleSFNT(sig: 0x4F54_544F, tables: t)
  }

  static func buildVariableTTF() -> [UInt8] {
    let g1 = simpleRectGlyf(300, 600)
    var loca: [UInt8] = []
    u16(0, &loca)
    u16(0, &loca)
    u16(UInt16(g1.count / 2), &loca)
    var fvar: [UInt8] = []
    for v: UInt16 in [1, 0, 16, 2, 1, 20, 0, 8] { u16(v, &fvar) }
    tag("wght", &fvar)
    for v: Float in [400, 400, 900] { fixed(v, &fvar) }
    u16(0, &fvar)
    u16(256, &fvar)
    var avar: [UInt8] = []
    for v: UInt16 in [1, 0, 0, 1, 3] { u16(v, &avar) }
    for (a, b): (Float, Float) in [(-1, -1), (0, 0), (1, 1)] {
      f214(a, &avar)
      f214(b, &avar)
    }
    var t = baseTables(
      family: "SpikeVar", style: "Regular", numGlyphs: 2,
      mappings: [(0x41, 1)], advances: [400, 400]
    )
    t.append(contentsOf: [
      ("avar", avar), ("fvar", fvar), ("glyf", g1),
      ("gvar", buildSpikeGvar()), ("HVAR", buildSpikeHVAR()), ("loca", loca),
    ])
    return assembleSFNT(tables: t)
  }

  private static func buildSpikeGvar() -> [UInt8] {
    var g1Ser: [UInt8] = [0, 0x47]
    for v: Int16 in [0, 200, 200, 0, 0, 0, 0, 0] { i16(v, &g1Ser) }
    g1Ser.append(0x87)
    var g1Var: [UInt8] = []
    for v: UInt16 in [1, 8, UInt16(g1Ser.count), 0x2000] { u16(v, &g1Var) }
    g1Var.append(contentsOf: g1Ser)
    while g1Var.count % 4 != 0 { g1Var.append(0) }
    var gvar: [UInt8] = []
    for v: UInt16 in [1, 0, 1, 1] { u16(v, &gvar) }
    u32(32, &gvar)
    u16(2, &gvar)
    u16(1, &gvar)
    u32(34, &gvar)
    u32(0, &gvar)
    u32(0, &gvar)
    u32(UInt32(g1Var.count), &gvar)
    f214(1.0, &gvar)
    gvar.append(contentsOf: g1Var)
    return gvar
  }

  private static func buildSpikeHVAR() -> [UInt8] {
    var hvar: [UInt8] = []
    u16(1, &hvar)
    u16(0, &hvar)
    u32(20, &hvar)
    for _ in 0..<3 { u32(0, &hvar) }
    u16(1, &hvar)
    u32(12, &hvar)
    u16(1, &hvar)
    u32(22, &hvar)
    u16(1, &hvar)
    u16(1, &hvar)
    for v: Float in [0, 1, 1] { f214(v, &hvar) }
    for v: UInt16 in [2, 1, 1, 0] { u16(v, &hvar) }
    i16(0, &hvar)
    i16(150, &hvar)
    return hvar
  }

  static func buildSbixFont() -> [UInt8] {
    let png = PNGCodec.encode(
      RGBA8Framebuffer(width: 12, height: 12, clear: RGBA8Pixel(r: 255, g: 200, b: 0, a: 255))
    )
    var rec: [UInt8] = [0, 0, 0, 0]
    tag("png ", &rec)
    rec.append(contentsOf: png)
    var sbix: [UInt8] = []
    u16(1, &sbix)
    u16(1, &sbix)
    u32(1, &sbix)
    u32(12, &sbix)
    u16(32, &sbix)
    u16(72, &sbix)
    u32(16, &sbix)
    u32(16, &sbix)
    u32(UInt32(16 + rec.count), &sbix)
    sbix.append(contentsOf: rec)
    var t = baseTables(
      family: "SpikeSbix", style: "Regular", numGlyphs: 2,
      mappings: [(0x1F600, 1)], advances: [1000, 1000]
    )
    t.append(("sbix", sbix))
    return assembleSFNT(tables: t)
  }

  static func buildCBDTFont() -> [UInt8] {
    let png = PNGCodec.encode(
      RGBA8Framebuffer(width: 12, height: 12, clear: RGBA8Pixel(r: 20, g: 200, b: 90, a: 255))
    )
    var cbdt: [UInt8] = [0, 3, 0, 0, 12, 12, 0, 10, 14]
    u32(UInt32(png.count), &cbdt)
    cbdt.append(contentsOf: png)
    var sub: [UInt8] = []
    u16(1, &sub)
    u16(17, &sub)
    u32(4, &sub)
    u32(0, &sub)
    u32(UInt32(cbdt.count - 4), &sub)
    var cblc: [UInt8] = [0, 3, 0, 0, 0, 0, 0, 1]
    var bsize = [UInt8](repeating: 0, count: 48)
    bsize[3] = 56
    bsize[11] = 1
    bsize[44] = 24
    bsize[45] = 24
    bsize[46] = 32
    cblc.append(contentsOf: bsize)
    u16(1, &cblc)
    u16(1, &cblc)
    u32(8, &cblc)
    cblc.append(contentsOf: sub)
    var t = baseTables(
      family: "SpikeCBDT", style: "Regular", numGlyphs: 2,
      mappings: [(0x1F340, 1)], advances: [1000, 1000]
    )
    t.append(contentsOf: [("CBDT", cbdt), ("CBLC", cblc)])
    return assembleSFNT(tables: t)
  }

  static func buildCOLRV0AndV1Font() -> [UInt8] {
    let g1 = simpleRectGlyf(700, 700)
    let g2 = simpleRectGlyf(700, 700)
    var loca: [UInt8] = []
    u16(0, &loca)
    u16(0, &loca)
    u16(UInt16(g1.count / 2), &loca)
    u16(UInt16((g1.count + g2.count) / 2), &loca)
    var cpal: [UInt8] = []
    for v: UInt16 in [0, 1, 1, 1] { u16(v, &cpal) }
    u32(14, &cpal)
    u16(0, &cpal)
    cpal.append(contentsOf: [0, 0, 255, 255])
    var colr: [UInt8] = []
    u16(1, &colr)
    u16(1, &colr)
    u32(34, &colr)
    u32(40, &colr)
    u16(1, &colr)
    u32(44, &colr)
    for _ in 0..<4 { u32(0, &colr) }
    for v: UInt16 in [1, 0, 1, 1, 0xFFFF] { u16(v, &colr) }
    u32(1, &colr)
    u16(2, &colr)
    u32(10, &colr)
    colr.append(10)
    u24(6, &colr)
    u16(2, &colr)
    colr.append(2)
    u16(0, &colr)
    f214(1.0, &colr)
    var t = baseTables(
      family: "SpikeCOLR", style: "Regular", numGlyphs: 3,
      mappings: [(0x1F3A8, 1), (0x1F525, 2)], advances: [800, 800, 800]
    )
    t.append(contentsOf: [("COLR", colr), ("CPAL", cpal), ("glyf", g1 + g2), ("loca", loca)])
    return assembleSFNT(tables: t)
  }
}
