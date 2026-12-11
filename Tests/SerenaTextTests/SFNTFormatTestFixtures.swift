import SerenaCore
import SerenaRender
import SerenaText

/// Pure-Swift binary fixture builders for Phase 27 SFNT tests (`.ttc`, CFF/CFF2, variable, color).
enum SFNTFormatTestFixtures {
  // MARK: - Big-Endian Helpers

  static func appendU16(_ v: UInt16, to out: inout [UInt8]) {
    out.append(UInt8((v >> 8) & 0xFF))
    out.append(UInt8(v & 0xFF))
  }

  static func appendI16(_ v: Int16, to out: inout [UInt8]) {
    appendU16(UInt16(bitPattern: v), to: &out)
  }

  static func appendU24(_ v: UInt32, to out: inout [UInt8]) {
    out.append(UInt8((v >> 16) & 0xFF))
    out.append(UInt8((v >> 8) & 0xFF))
    out.append(UInt8(v & 0xFF))
  }

  static func appendU32(_ v: UInt32, to out: inout [UInt8]) {
    out.append(UInt8((v >> 24) & 0xFF))
    out.append(UInt8((v >> 16) & 0xFF))
    out.append(UInt8((v >> 8) & 0xFF))
    out.append(UInt8(v & 0xFF))
  }

  static func appendFixed(_ v: Float, to out: inout [UInt8]) {
    appendU32(UInt32(bitPattern: Int32((v * 65_536.0).rounded())), to: &out)
  }

  static func appendF2Dot14(_ v: Float, to out: inout [UInt8]) {
    appendI16(Int16((v * 16_384.0).rounded()), to: &out)
  }

  static func appendTag(_ s: String, to out: inout [UInt8]) {
    for b in s.utf8.prefix(4) { out.append(b) }
  }

  static func pad4(_ out: inout [UInt8]) {
    while out.count % 4 != 0 { out.append(0) }
  }

  // MARK: - Generic SFNT & TTC Assembly

  static func buildSFNT(
    signature: UInt32 = 0x0001_0000,
    tables rawTables: [(tag: String, data: [UInt8])]
  ) -> [UInt8] {
    let tables = rawTables.sorted { $0.tag < $1.tag }
    var out: [UInt8] = []
    appendU32(signature, to: &out)
    appendU16(UInt16(tables.count), to: &out)
    appendU16(128, to: &out)
    appendU16(3, to: &out)
    appendU16(16, to: &out)
    var dataOffset = 12 + tables.count * 16
    for (tag, data) in tables {
      appendTag(tag, to: &out)
      appendU32(0, to: &out)
      appendU32(UInt32(dataOffset), to: &out)
      appendU32(UInt32(data.count), to: &out)
      dataOffset += (data.count + 3) & ~3
    }
    for (_, data) in tables {
      out.append(contentsOf: data)
      pad4(&out)
    }
    return out
  }

  /// Packs multiple standalone SFNT buffers into a valid `.ttc`/`.otc` (`ttcf`) collection.
  static func buildTTC(
    faces: [[UInt8]],
    version: UInt32 = 0x0001_0000
  ) -> [UInt8] {
    var out: [UInt8] = []
    appendTag("ttcf", to: &out)
    appendU32(version, to: &out)
    appendU32(UInt32(faces.count), to: &out)
    let dirTableStart = 12 + faces.count * 4
    var extraHeader = 0
    if version == 0x0002_0000 {
      extraHeader = 12  // ulDsigTag, ulDsigLength, ulDsigOffset = 0
    }
    var currentOffset = dirTableStart + extraHeader
    var faceOffsets: [Int] = []
    for f in faces {
      faceOffsets.append(currentOffset)
      currentOffset += (f.count + 3) & ~3
    }
    for off in faceOffsets {
      appendU32(UInt32(off), to: &out)
    }
    if version == 0x0002_0000 {
      appendU32(0, to: &out)
      appendU32(0, to: &out)
      appendU32(0, to: &out)
    }
    for (faceBytes, baseOff) in zip(faces, faceOffsets) {
      var patched = faceBytes
      let numTables = Int((UInt16(patched[4]) << 8) | UInt16(patched[5]))
      for i in 0..<numTables {
        let offPos = 12 + i * 16 + 8
        let orig =
          (UInt32(patched[offPos]) << 24) | (UInt32(patched[offPos + 1]) << 16)
          | (UInt32(patched[offPos + 2]) << 8) | UInt32(patched[offPos + 3])
        let relocated = orig + UInt32(baseOff)
        patched[offPos] = UInt8((relocated >> 24) & 0xFF)
        patched[offPos + 1] = UInt8((relocated >> 16) & 0xFF)
        patched[offPos + 2] = UInt8((relocated >> 8) & 0xFF)
        patched[offPos + 3] = UInt8(relocated & 0xFF)
      }
      out.append(contentsOf: patched)
      pad4(&out)
    }
    return out
  }

  // MARK: - Rich Name / OS/2 / Post / Head / Minimal SFNT Tables

  static func buildNameTable(records: [(id: UInt16, value: String)]) -> [UInt8] {
    var storage: [UInt8] = []
    var entries: [(id: UInt16, offset: UInt16, len: UInt16)] = []
    for (id, value) in records {
      let start = storage.count
      for unit in value.utf16 { appendU16(unit, to: &storage) }
      entries.append((id, UInt16(start), UInt16(storage.count - start)))
    }
    var out: [UInt8] = []
    appendU16(0, to: &out)
    appendU16(UInt16(entries.count), to: &out)
    appendU16(UInt16(6 + entries.count * 12), to: &out)
    for e in entries {
      appendU16(3, to: &out)
      appendU16(1, to: &out)
      appendU16(0x0409, to: &out)
      appendU16(e.id, to: &out)
      appendU16(e.len, to: &out)
      appendU16(e.offset, to: &out)
    }
    out.append(contentsOf: storage)
    return out
  }

  static func buildOS2Table(weight: UInt16, fsSelection: UInt16 = 0) -> [UInt8] {
    var d = [UInt8](repeating: 0, count: 90)
    d[0] = 0
    d[1] = 2  // version 2
    d[4] = UInt8(weight >> 8)
    d[5] = UInt8(weight & 0xFF)
    d[62] = UInt8(fsSelection >> 8)
    d[63] = UInt8(fsSelection & 0xFF)
    d[86] = 0x01
    d[87] = 0xF4  // xHeight 500
    d[88] = 0x02
    d[89] = 0xBC  // capHeight 700
    return d
  }

  static func buildPostTable(isFixedPitch: Bool) -> [UInt8] {
    var d = [UInt8](repeating: 0, count: 32)
    d[0] = 0
    d[1] = 3  // version 3.0
    if isFixedPitch { d[15] = 1 }
    return d
  }

  static func buildHeadTable(unitsPerEm: UInt16 = 1_000, indexToLocFormat: Int16 = 0) -> [UInt8] {
    var d = [UInt8](repeating: 0, count: 54)
    d[1] = 1
    d[12] = 0x5F
    d[13] = 0x0F
    d[14] = 0x3C
    d[15] = 0xF5
    d[18] = UInt8(unitsPerEm >> 8)
    d[19] = UInt8(unitsPerEm & 0xFF)
    let locBits = UInt16(bitPattern: indexToLocFormat)
    d[50] = UInt8(locBits >> 8)
    d[51] = UInt8(locBits & 0xFF)
    return d
  }

  static func buildMaxpTable(numGlyphs: UInt16, cffVersion: Bool = false) -> [UInt8] {
    var d: [UInt8] = []
    appendU32(cffVersion ? 0x0000_5000 : 0x0001_0000, to: &d)
    appendU16(numGlyphs, to: &d)
    return d
  }

  static func buildHheaTable(
    numGlyphs: UInt16, ascender: Int16 = 800, descender: Int16 = -200
  ) -> [UInt8] {
    var d = [UInt8](repeating: 0, count: 36)
    d[1] = 1
    let a = UInt16(bitPattern: ascender)
    let desc = UInt16(bitPattern: descender)
    d[4] = UInt8(a >> 8)
    d[5] = UInt8(a & 0xFF)
    d[6] = UInt8(desc >> 8)
    d[7] = UInt8(desc & 0xFF)
    d[34] = UInt8(numGlyphs >> 8)
    d[35] = UInt8(numGlyphs & 0xFF)
    return d
  }

  static func buildHmtxTable(advances: [UInt16], lsbs: [Int16]? = nil) -> [UInt8] {
    var d: [UInt8] = []
    for (idx, adv) in advances.enumerated() {
      appendU16(adv, to: &d)
      appendI16(lsbs?[idx] ?? 0, to: &d)
    }
    return d
  }

  static func buildCmapFormat12(mappings: [(scalar: UInt32, gid: UInt32)]) -> [UInt8] {
    let sorted = mappings.sorted { $0.scalar < $1.scalar }
    var d: [UInt8] = []
    appendU16(0, to: &d)
    appendU16(1, to: &d)
    appendU16(3, to: &d)
    appendU16(10, to: &d)
    appendU32(12, to: &d)
    appendU16(12, to: &d)
    appendU16(0, to: &d)
    appendU32(UInt32(16 + sorted.count * 12), to: &d)
    appendU32(0, to: &d)
    appendU32(UInt32(sorted.count), to: &d)
    for (sc, gid) in sorted {
      appendU32(sc, to: &d)
      appendU32(sc, to: &d)
      appendU32(gid, to: &d)
    }
    return d
  }

  // MARK: - CFF / CFF2 Encoding Helpers

  static func cffInt(_ v: Int) -> [UInt8] {
    if v >= -107 && v <= 107 {
      return [UInt8(v + 139)]
    }
    if v >= 108 && v <= 1_131 {
      let x = v - 108
      return [UInt8(247 + x / 256), UInt8(x % 256)]
    }
    if v >= -1_131 && v <= -108 {
      let x = -v - 108
      return [UInt8(251 + x / 256), UInt8(x % 256)]
    }
    if v >= -32_768 && v <= 32_767 {
      let bits = UInt16(bitPattern: Int16(v))
      return [28, UInt8(bits >> 8), UInt8(bits & 0xFF)]
    }
    let bits = UInt32(bitPattern: Int32(v))
    return [
      29, UInt8((bits >> 24) & 0xFF), UInt8((bits >> 16) & 0xFF),
      UInt8((bits >> 8) & 0xFF), UInt8(bits & 0xFF),
    ]
  }

  static func cffIndex(_ items: [[UInt8]], isCFF2: Bool = false) -> [UInt8] {
    var out: [UInt8] = []
    if isCFF2 {
      appendU32(UInt32(items.count), to: &out)
    } else {
      appendU16(UInt16(items.count), to: &out)
    }
    if items.isEmpty { return out }
    var offsets: [UInt32] = [1]
    var running: UInt32 = 1
    for item in items {
      running += UInt32(item.count)
      offsets.append(running)
    }
    let offSize: UInt8 = running <= 0xFF ? 1 : (running <= 0xFFFF ? 2 : 4)
    out.append(offSize)
    for off in offsets {
      switch offSize {
      case 1: out.append(UInt8(off))
      case 2: appendU16(UInt16(off), to: &out)
      default: appendU32(off, to: &out)
      }
    }
    for item in items { out.append(contentsOf: item) }
    return out
  }

  /// Builds a valid CFF v1 `.otf` font from CharStrings, optional Global/Local Subrs, and optional
  /// CID `FDArray` + `FDSelect`.
  static func buildCFFv1OTF(
    familyName: String = "TestCFF",
    mappings: [(scalar: UInt32, gid: UInt32)],
    charStrings: [[UInt8]],
    globalSubrs: [[UInt8]] = [],
    localSubrs: [[UInt8]] = [],
    cidFDLocalSubrs: [[[UInt8]]]? = nil,
    fdSelectFormat3: [(first: UInt16, fd: UInt8)]? = nil
  ) -> [UInt8] {
    let cff = buildCFFv1Table(
      charStrings: charStrings,
      globalSubrs: globalSubrs,
      localSubrs: localSubrs,
      cidFDLocalSubrs: cidFDLocalSubrs,
      fdSelectFormat3: fdSelectFormat3
    )
    let n = UInt16(charStrings.count)
    return buildSFNT(
      signature: 0x4F54_544F,
      tables: [
        ("CFF ", cff),
        ("cmap", buildCmapFormat12(mappings: mappings)),
        ("head", buildHeadTable(indexToLocFormat: 99)),  // CFF has no loca/glyf
        ("hhea", buildHheaTable(numGlyphs: n)),
        ("hmtx", buildHmtxTable(advances: [UInt16](repeating: 600, count: Int(n)))),
        ("maxp", buildMaxpTable(numGlyphs: n, cffVersion: true)),
        (
          "name",
          buildNameTable(records: [(1, familyName), (2, "Regular"), (6, "\(familyName)-Reg")])
        ),
      ]
    )
  }
}

extension SFNTFormatTestFixtures {
  private static func cffI32(_ v: Int) -> [UInt8] {
    let b = UInt32(bitPattern: Int32(v))
    return [29, UInt8(b >> 24), UInt8((b >> 16) & 0xFF), UInt8((b >> 8) & 0xFF), UInt8(b & 0xFF)]
  }

  private static func makeTopDict(
    csOff: Int, privSize: Int, privOff: Int, fdArrOff: Int?, fdSelOff: Int?
  ) -> [UInt8] {
    var d: [UInt8] = []
    d.append(contentsOf: cffI32(csOff))
    d.append(17)
    if privSize > 0 {
      d.append(contentsOf: cffI32(privSize))
      d.append(contentsOf: cffI32(privOff))
      d.append(18)
    }
    if let fda = fdArrOff {
      d.append(contentsOf: cffI32(fda))
      d.append(contentsOf: [12, 36])
    }
    if let fds = fdSelOff {
      d.append(contentsOf: cffI32(fds))
      d.append(contentsOf: [12, 37])
    }
    return d
  }

  private static func buildCFFv1Table(
    charStrings: [[UInt8]],
    globalSubrs: [[UInt8]],
    localSubrs: [[UInt8]],
    cidFDLocalSubrs: [[[UInt8]]]?,
    fdSelectFormat3: [(first: UInt16, fd: UInt8)]?
  ) -> [UInt8] {
    let header: [UInt8] = [1, 0, 4, 2]
    let nameIdx = cffIndex([Array("TestCFF".utf8)])
    let stringIdx = cffIndex([])
    let gsubrIdx = cffIndex(globalSubrs)
    let csIdx = cffIndex(charStrings)

    var privBlob: [UInt8] = []
    var privSize = 0
    if !localSubrs.isEmpty {
      let privDict = cffI32(6) + [19]
      privSize = privDict.count
      privBlob = privDict + cffIndex(localSubrs)
    }
    let placeholderTop = makeTopDict(
      csOff: 0, privSize: privSize, privOff: 0,
      fdArrOff: cidFDLocalSubrs != nil ? 0 : nil,
      fdSelOff: fdSelectFormat3 != nil ? 0 : nil
    )
    let baseOff =
      header.count + nameIdx.count + cffIndex([placeholderTop]).count
      + stringIdx.count + gsubrIdx.count
    var tail: [UInt8] = csIdx
    let privOff = baseOff + tail.count
    tail.append(contentsOf: privBlob)

    let (fdArrOff, fdSelOff) = appendCIDTables(
      baseOff: baseOff, glyphCount: charStrings.count,
      cidFDLocalSubrs: cidFDLocalSubrs, fdSelectFormat3: fdSelectFormat3, into: &tail
    )
    let finalTop = makeTopDict(
      csOff: baseOff, privSize: privSize, privOff: privOff,
      fdArrOff: fdArrOff, fdSelOff: fdSelOff
    )
    return header + nameIdx + cffIndex([finalTop]) + stringIdx + gsubrIdx + tail
  }

  private static func appendCIDTables(
    baseOff: Int,
    glyphCount: Int,
    cidFDLocalSubrs: [[[UInt8]]]?,
    fdSelectFormat3: [(first: UInt16, fd: UInt8)]?,
    into tail: inout [UInt8]
  ) -> (fdArrOff: Int?, fdSelOff: Int?) {
    var fdArrOff: Int?
    var fdSelOff: Int?
    if let fdSets = cidFDLocalSubrs {
      var fdPrivBlobs: [(off: Int, size: Int, blob: [UInt8])] = []
      let placeholder = cffIndex(fdSets.map { _ in [UInt8](repeating: 0, count: 11) })
      fdArrOff = baseOff + tail.count
      var cursor = baseOff + tail.count + placeholder.count
      for subrs in fdSets {
        let pDict = cffI32(6) + [19]
        let blob = pDict + cffIndex(subrs)
        fdPrivBlobs.append((cursor, pDict.count, blob))
        cursor += blob.count
      }
      let fdDicts = fdPrivBlobs.map { cffI32($0.size) + cffI32($0.off) + [18] }
      tail.append(contentsOf: cffIndex(fdDicts))
      for b in fdPrivBlobs { tail.append(contentsOf: b.blob) }
    }
    if let ranges = fdSelectFormat3 {
      fdSelOff = baseOff + tail.count
      tail.append(3)
      appendU16(UInt16(ranges.count), to: &tail)
      for r in ranges {
        appendU16(r.first, to: &tail)
        tail.append(r.fd)
      }
      appendU16(UInt16(glyphCount), to: &tail)
    }
    return (fdArrOff, fdSelOff)
  }

  /// Builds a valid CFF2 variable `.otf` with `fvar` (`wght` 400...900) and `vstore` + `blend`.
  static func buildCFF2VariableOTF(charStrings: [[UInt8]]) -> [UInt8] {
    func i32(_ v: Int) -> [UInt8] {
      let b = UInt32(bitPattern: Int32(v))
      return [29, UInt8(b >> 24), UInt8((b >> 16) & 0xFF), UInt8((b >> 8) & 0xFF), UInt8(b & 0xFF)]
    }
    // Single-axis region [0.0, 1.0, 1.0] in ItemVariationStore.
    var ivs: [UInt8] = []
    appendU16(1, to: &ivs)  // format
    appendU32(12, to: &ivs)  // regionListOffset
    appendU16(1, to: &ivs)  // dataCount
    appendU32(22, to: &ivs)  // dataOffset[0]
    // Region list at +12 (10 bytes): axisCount=1, regionCount=1, (0.0, 1.0, 1.0)
    appendU16(1, to: &ivs)
    appendU16(1, to: &ivs)
    appendF2Dot14(0.0, to: &ivs)
    appendF2Dot14(1.0, to: &ivs)
    appendF2Dot14(1.0, to: &ivs)
    // ItemVariationData at +22 (8 bytes): itemCount=0, wordDeltaCount=0, regionIdxCount=1, idx[0]=0
    appendU16(0, to: &ivs)
    appendU16(0, to: &ivs)
    appendU16(1, to: &ivs)
    appendU16(0, to: &ivs)

    var vstoreBlob: [UInt8] = []
    appendU16(UInt16(ivs.count), to: &vstoreBlob)
    vstoreBlob.append(contentsOf: ivs)

    let gsubrIdx = cffIndex([], isCFF2: true)
    let csIdx = cffIndex(charStrings, isCFF2: true)
    let topLen = 12  // i32(csOff)+17 + i32(vsOff)+24
    let csOff = 5 + topLen + gsubrIdx.count
    let vsOff = csOff + csIdx.count
    var cff2: [UInt8] = [2, 0, 5]
    appendU16(UInt16(topLen), to: &cff2)
    cff2.append(contentsOf: i32(csOff))
    cff2.append(17)
    cff2.append(contentsOf: i32(vsOff))
    cff2.append(24)
    cff2.append(contentsOf: gsubrIdx)
    cff2.append(contentsOf: csIdx)
    cff2.append(contentsOf: vstoreBlob)

    // Minimal fvar with wght 400...900 (default 400)
    var fvar: [UInt8] = []
    appendU16(1, to: &fvar)
    appendU16(0, to: &fvar)
    appendU16(16, to: &fvar)
    appendU16(2, to: &fvar)
    appendU16(1, to: &fvar)
    appendU16(20, to: &fvar)
    appendU16(0, to: &fvar)
    appendU16(8, to: &fvar)
    appendTag("wght", to: &fvar)
    appendFixed(400, to: &fvar)
    appendFixed(400, to: &fvar)
    appendFixed(900, to: &fvar)
    appendU16(0, to: &fvar)
    appendU16(256, to: &fvar)

    let n = UInt16(charStrings.count)
    return buildSFNT(
      signature: 0x4F54_544F,
      tables: [
        ("CFF2", cff2),
        ("cmap", buildCmapFormat12(mappings: [(0x41, 1)])),
        ("fvar", fvar),
        ("head", buildHeadTable(indexToLocFormat: 0)),
        ("hhea", buildHheaTable(numGlyphs: n)),
        ("hmtx", buildHmtxTable(advances: [UInt16](repeating: 600, count: Int(n)))),
        ("maxp", buildMaxpTable(numGlyphs: n, cffVersion: true)),
        ("name", buildNameTable(records: [(1, "TestCFF2Var"), (2, "Regular")])),
      ]
    )
  }

  // MARK: - Synthetic PNG Helper

  static func solidPNG(width: Int, height: Int, pixel: RGBA8Pixel) -> [UInt8] {
    let fb = RGBA8Framebuffer(width: width, height: height, clear: pixel)
    return PNGCodec.encode(fb)
  }
}
