import SerenaCore
import SerenaRef
import SerenaRender
import SerenaText
import Testing

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

@Suite("Phase 27 Spike: Cross-Platform OpenType/SFNT Formats (.ttc, CFF, Variable, Color Emoji)")
struct SystemFontFormatSpikeTests {
  @Test("Synthetic .ttc, CFF .otf, variable .ttf (fvar/avar/gvar/HVAR), sbix, CBDT, & COLR v0/v1")
  func syntheticOpenTypeFormatsEndToEnd() throws {
    let faceA = SpikeFontBuilder.buildRectTTF(family: "SpikeFam", style: "Regular", width: 400)
    let faceB = SpikeFontBuilder.buildRectTTF(family: "SpikeFam", style: "Bold", width: 520)
    let ttc = SpikeFontBuilder.packTTC([faceA, faceB])
    #expect(try SFNTParser.faceCount(in: ttc) == 2)
    let metas = try SFNTParser.inspectCollectionMetadata(ttc)
    #expect(metas.count == 2 && metas[0].styleName == "Regular" && metas[1].styleName == "Bold")
    let parsedFaces = try SFNTParser.parseCollection(ttc)
    #expect(parsedFaces.count == 2 && parsedFaces[0].faceID != parsedFaces[1].faceID)

    let otf = SpikeFontBuilder.buildCFFOTF()
    let cffFace = try SFNTParser.parse(otf)
    let cffOutline = try #require(cffFace.outline(for: 1))
    #expect(!cffOutline.isEmpty && cffOutline.bounds.width > 300 && cffOutline.bounds.height > 400)

    let varBytes = SpikeFontBuilder.buildVariableTTF()
    let varMeta = try SFNTParser.inspectMetadata(varBytes)
    #expect(varMeta.isVariable && varMeta.weightAxisRange == 400...900)
    let varBase = try SFNTParser.parse(varBytes)
    let var800 = varBase.instantiated(coords: [FontVariationCoord(tag: .weight, value: 800)])
    let out400 = try #require(varBase.outline(for: 1))
    let out800 = try #require(var800.outline(for: 1))
    #expect(out800.bounds.width > out400.bounds.width + 100)
    #expect(var800.advanceWidth(for: 1) > varBase.advanceWidth(for: 1) + 50)

    let sbixFace = try SFNTParser.parse(SpikeFontBuilder.buildSbixFont())
    let sbixBM = try #require(sbixFace.colorGlyph(for: 1, pixelSize: 24, foregroundColor: .white))
    #expect(sbixBM.framebuffer.pixel(x: 4, y: 4) == RGBA8Pixel(r: 255, g: 200, b: 0, a: 255))

    let cbdtFace = try SFNTParser.parse(SpikeFontBuilder.buildCBDTFont())
    let cbdtBM = try #require(cbdtFace.colorGlyph(for: 1, pixelSize: 24, foregroundColor: .white))
    #expect(cbdtBM.framebuffer.pixel(x: 4, y: 4) == RGBA8Pixel(r: 20, g: 200, b: 90, a: 255))

    let colrFace = try SFNTParser.parse(SpikeFontBuilder.buildCOLRV0AndV1Font())
    let colrV0BM = try #require(
      colrFace.colorGlyph(
        for: 1, pixelSize: 28, foregroundColor: Color.srgb(red: 0, green: 1, blue: 1)
      )
    )
    let colrV1BM = try #require(colrFace.colorGlyph(for: 2, pixelSize: 28, foregroundColor: .white))
    #expect(colrV0BM.framebuffer.width > 10 && colrV1BM.framebuffer.width > 10)
    let midV1 = colrV1BM.framebuffer.pixel(
      x: colrV1BM.framebuffer.width / 2, y: colrV1BM.framebuffer.height / 2
    )
    #expect(midV1.a > 200 && midV1.r > 150)
  }

  @Test(
    "Opportunistic macOS system fonts: Helvetica.ttc, Menlo.ttc, SFNS.ttf, Apple Color Emoji"
  )
  func realMacOSSystemFontsWhenPresent() throws {
    if let helv = readFileIfExists("/System/Library/Fonts/Helvetica.ttc") {
      let count = try SFNTParser.faceCount(in: helv)
      #expect(count >= 2)
      let metas = try SFNTParser.inspectCollectionMetadata(helv)
      #expect(metas.count == count && metas.allSatisfy { $0.hasOutlines })
      let face0 = try SFNTParser.parseFace(helv, index: 0)
      let gidA = face0.glyphID(for: "A")
      #expect(gidA != 0)
      let outA = try #require(face0.outline(for: gidA))
      #expect(!outA.isEmpty && outA.bounds.width > 0)
    }

    if let menlo = readFileIfExists("/System/Library/Fonts/Menlo.ttc") {
      let metas = try SFNTParser.inspectCollectionMetadata(menlo)
      #expect(metas.count >= 2 && metas[0].isMonospace == true)
      let face0 = try SFNTParser.parseFace(menlo, index: 0)
      #expect(face0.metrics.isMonospace == true)
    }

    if let sfns = readFileIfExists("/System/Library/Fonts/SFNS.ttf") {
      let meta = try SFNTParser.inspectMetadata(sfns)
      #expect(meta.isVariable == true && meta.weightAxisRange != nil)
      let base = try SFNTParser.parse(sfns)
      let light = base.instantiated(coords: [FontVariationCoord(tag: .weight, value: 300)])
      let heavy = base.instantiated(coords: [FontVariationCoord(tag: .weight, value: 700)])
      #expect(light.faceID != heavy.faceID)
      let gid = base.glyphID(for: "H")
      #expect(gid != 0)
      let outLight = try #require(light.outline(for: gid))
      let outHeavy = try #require(heavy.outline(for: gid))
      #expect(!outLight.isEmpty && !outHeavy.isEmpty && outLight.contours != outHeavy.contours)
    }

    if let emoji = readFileIfExists("/System/Library/Fonts/Apple Color Emoji.ttc") {
      let metas = try SFNTParser.inspectCollectionMetadata(emoji)
      #expect(!metas.isEmpty && metas[0].hasColorTables == true)
      let face0 = try SFNTParser.parseFace(emoji, index: 0)
      #expect(face0.hasColorGlyphs == true)
      let smiling = try #require(Unicode.Scalar(0x1F600))
      let gid = face0.glyphID(for: smiling)
      #expect(gid != 0)
      let bm = try #require(face0.colorGlyph(for: gid, pixelSize: 32, foregroundColor: .white))
      #expect(bm.framebuffer.width >= 20 && bm.framebuffer.height >= 20)
      var colorfulPixels = 0
      for y in 0..<bm.framebuffer.height {
        for x in 0..<bm.framebuffer.width {
          let px = bm.framebuffer.pixel(x: x, y: y)
          if px.a > 200 && (px.r != px.b || px.g != px.b) { colorfulPixels += 1 }
        }
      }
      #expect(colorfulPixels > 50)
    }
  }

  private func readFileIfExists(_ path: String) -> [UInt8]? {
    guard FileManager.default.fileExists(atPath: path),
      let data = try? Data(contentsOf: URL(fileURLWithPath: path))
    else {
      return nil
    }
    return Array(data)
  }
}
