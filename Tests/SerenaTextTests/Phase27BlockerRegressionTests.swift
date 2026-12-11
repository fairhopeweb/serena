import SerenaCore
import SerenaRender
import SerenaText
import Testing

@Suite("Phase 27 Reviewer Blocker Regressions (Blockers 1-5 & Cleanups 1-3)")
struct Phase27BlockerRegressionTests {
  // MARK: - Blocker 1: CFF / CFF2 Unchecked Double->Int & Offset Overflow Guards

  @Test("Blocker 1: CFF DICT 1E100 BCD real operands for offsets throw invalidCFFData safely")
  func cffDictHugeBCDRealOperandsThrowCleanly() {
    // BCD real 1E100: [30, 0x1B, 0x10, 0x0F]
    let hugeBCD: [UInt8] = [30, 0x1B, 0x10, 0x0F]
    let cases: [[UInt8]] = [
      hugeBCD + [17],  // CharStrings = 1E100
      hugeBCD + SFNTFormatTestFixtures.cffInt(0) + [18],  // Private size = 1E100
      SFNTFormatTestFixtures.cffInt(10) + hugeBCD + [18],  // Private offset = 1E100
      SFNTFormatTestFixtures.cffInt(100) + [17] + hugeBCD + [12, 36],  // FDArray = 1E100
    ]
    for topDict in cases {
      let otf = BlockerFixtures.buildRawTopDictCFF(topDict: topDict)
      #expect(throws: SFNTError.invalidCFFData) {
        _ = try SFNTParser.parse(otf)
      }
    }
    // Private DICT Subrs = 1E100 throws invalidCFFData cleanly.
    let badPrivOTF = BlockerFixtures.buildCFFWithRawPrivateDict(privDict: hugeBCD + [19])
    #expect(throws: SFNTError.invalidCFFData) {
      _ = try SFNTParser.parse(badPrivOTF)
    }
  }

  @Test("Blocker 1: CFF/CFF2 CharStrings with huge Double operands fail cleanly without trapping")
  func cffCharStringHugeDoubleOperandsReturnNil() throws {
    let i = SFNTFormatTestFixtures.cffInt
    // 10_000 -> dup mul (1e8) -> dup mul (1e16) -> dup mul (1e32)
    let pushHuge: [UInt8] =
      i(10_000) + [12, 27, 12, 24, 12, 27, 12, 24, 12, 27, 12, 24]
    let csCallSubr = pushHuge + [10, 14]
    let csCallGSubr = pushHuge + [29, 14]
    let otf = SFNTFormatTestFixtures.buildCFFv1OTF(
      mappings: [(0x41, 1), (0x42, 2)],
      charStrings: [[14], csCallSubr, csCallGSubr],
      globalSubrs: [[11]],
      localSubrs: [[11]]
    )
    let face = try SFNTParser.parse(otf)
    #expect(face.outline(for: 1) == nil)
    #expect(face.outline(for: 2) == nil)

    // CFF2 vsindex (15) & blend (16) with huge Double operand return nil cleanly.
    let csVsIndex = pushHuge + [15]
    let csBlend = pushHuge + [16]
    let cff2 = SFNTFormatTestFixtures.buildCFF2VariableOTF(
      charStrings: [[], csVsIndex, csBlend]
    )
    let face2 = try SFNTParser.parse(cff2)
    #expect(face2.outline(for: 1) == nil)
    #expect(face2.outline(for: 2) == nil)
  }

  // MARK: - Blocker 2: Int16 Overflow & Unchecked Float/Double->Int Traps

  @Test("Blocker 2: COLR v1 wide Int16 linear gradient and extreme transform/pixelSize never trap")
  func colrV1WideInt16AndExtremePixelSizeSafe() throws {
    let wideFace = try BlockerFixtures.buildWideInt16LinearGradientFont()
    let bm = try #require(wideFace.colorGlyph(for: 1, pixelSize: 32, foregroundColor: .white))
    #expect(bm.framebuffer.width > 8 && bm.framebuffer.height > 8)
    let midY = bm.framebuffer.height / 2
    let midPx = bm.framebuffer.pixel(x: bm.framebuffer.width / 2, y: midY)
    #expect(midPx.a > 200)

    let extremeFace = try BlockerFixtures.buildExtremeSkewTransformFont()
    _ = extremeFace.colorGlyph(for: 1, pixelSize: 1e30, foregroundColor: .white)
    _ = extremeFace.colorGlyph(for: 1, pixelSize: 32, foregroundColor: .white)
  }

  // MARK: - Blocker 3: Cycle & Exponential Diamond-DAG Guards

  @Test("Blocker 3: Cyclic PaintComposite, cyclic PaintColrLayers, and 32-level diamond DAG finish")
  func colrV1CycleAndDiamondDAGGuards() throws {
    let face = try BlockerFixtures.buildCyclicAndDiamondCOLRV1Font()
    // Glyph 1: self-referential PaintComposite (srcRel = 0, dstRel = 0)
    #expect(face.colorGlyph(for: 1, pixelSize: 24, foregroundColor: .white) == nil)
    // Glyph 2: cyclic PaintColrLayers pointing back to itself
    #expect(face.colorGlyph(for: 2, pixelSize: 24, foregroundColor: .white) == nil)
    // Glyph 3: 32-level diamond DAG of PaintComposite nodes capped by remainingPaints budget
    let dagBM = face.colorGlyph(for: 3, pixelSize: 24, foregroundColor: .white)
    #expect(dagBM != nil)
  }

  // MARK: - Blocker 4: CompositeMode 23 vs 19, VarColorLine Stride, PaintGlyph Child Fills

  @Test("Blocker 4: CompositeMode 23 multiplies while mode 19 does not; VarColorLine & child fills")
  func colrV1CompositeModeVarColorLineAndChildFills() throws {
    let face = try BlockerFixtures.buildBlocker4COLRV1Font()

    // Glyph 1: CompositeMode 23 (MULTIPLY) of red over green -> black!
    let bmMul = try #require(face.colorGlyph(for: 1, pixelSize: 32, foregroundColor: .white))
    let mulPx = bmMul.framebuffer.pixel(
      x: bmMul.framebuffer.width / 2, y: bmMul.framebuffer.height / 2
    )
    #expect(mulPx.a > 200 && mulPx.r < 20 && mulPx.g < 20 && mulPx.b < 20)

    // Glyph 2: CompositeMode 19 (HARD_LIGHT) of red over green -> red (NOT multiplied to black!)
    let bmHard = try #require(face.colorGlyph(for: 2, pixelSize: 32, foregroundColor: .white))
    let hardPx = bmHard.framebuffer.pixel(
      x: bmHard.framebuffer.width / 2, y: bmHard.framebuffer.height / 2
    )
    #expect(hardPx.a > 200 && hardPx.r > 200 && hardPx.g < 30)

    // Glyph 3: PaintVarLinearGradient (format 5) with 3 10-byte VarColorStops (red->green->blue)
    let bmVar = try #require(face.colorGlyph(for: 3, pixelSize: 32, foregroundColor: .white))
    let vy = bmVar.framebuffer.height / 2
    let vLeft = bmVar.framebuffer.pixel(x: 2, y: vy)
    let vMid = bmVar.framebuffer.pixel(x: bmVar.framebuffer.width / 2, y: vy)
    let vRight = bmVar.framebuffer.pixel(x: bmVar.framebuffer.width - 3, y: vy)
    #expect(vLeft.r > 180 && vLeft.b < 80)
    #expect(vMid.g > 180 && vMid.r < 120 && vMid.b < 120)
    #expect(vRight.b > 180 && vRight.r < 80)

    // Glyph 4: PaintGlyph -> PaintTranslate(dx: 400, dy: 0) -> PaintLinearGradient((0,0)->(400,0))
    let bmXform = try #require(face.colorGlyph(for: 4, pixelSize: 32, foregroundColor: .white))
    let xy = bmXform.framebuffer.height / 2
    let xLeft = bmXform.framebuffer.pixel(x: 4, y: xy)
    let xRight = bmXform.framebuffer.pixel(x: bmXform.framebuffer.width - 3, y: xy)
    #expect(xLeft.a > 200 && xLeft.r > 220 && xLeft.b < 20)
    #expect(xRight.a > 200 && xRight.b > 180 && xRight.r < 90)
  }

  // MARK: - Blocker 5: 0xFFFF Foreground Sentinel Cache Key Precision

  @Test("Blocker 5: Dark and low-alpha 0xFFFF foreground colors produce distinct cacheKeys")
  func colrForegroundSentinelDarkAndLowAlphaCacheKeys() throws {
    let face = try SFNTColorTestHelper.buildCOLRV0Font()
    let darkRed = Color.srgb(red: 0.02, green: 0, blue: 0)
    let darkGreen = Color.srgb(red: 0, green: 0.02, blue: 0)
    let lowAlphaRed = Color.srgb(red: 0.15, green: 0, blue: 0, alpha: 0.05)
    let lowAlphaGreen = Color.srgb(red: 0, green: 0.15, blue: 0, alpha: 0.05)

    let bmDR = try #require(face.colorGlyph(for: 1, pixelSize: 28, foregroundColor: darkRed))
    let bmDG = try #require(face.colorGlyph(for: 1, pixelSize: 28, foregroundColor: darkGreen))
    let bmLR = try #require(face.colorGlyph(for: 1, pixelSize: 28, foregroundColor: lowAlphaRed))
    let bmLG = try #require(face.colorGlyph(for: 1, pixelSize: 28, foregroundColor: lowAlphaGreen))
    let bmClr = try #require(face.colorGlyph(for: 1, pixelSize: 28, foregroundColor: .clear))

    #expect(
      Set([bmDR.cacheKey, bmDG.cacheKey, bmLR.cacheKey, bmLG.cacheKey, bmClr.cacheKey]).count == 5)
    let cx = bmDR.framebuffer.width / 2
    let cy = bmDR.framebuffer.height / 2
    #expect(bmDR.framebuffer.pixel(x: cx, y: cy) != bmDG.framebuffer.pixel(x: cx, y: cy))
  }

  // MARK: - Cleanups 1 & 2: gvar Phantom Point 0 Shift & HarfBuzzShaperBackend.canShape

  @Test(
    "Cleanups 1 & 2: gvar phantom point 0 shifts X and HarfBuzz canShape tracks variation support"
  )
  func gvarPhantomOriginShiftAndHarfBuzzCanShape() throws {
    let varBytes = BlockerFixtures.buildPhantomOriginShiftVarTTF()
    let base = try SFNTParser.parse(varBytes)
    let inst = base.instantiated(coords: [FontVariationCoord(tag: .weight, value: 900)])
    let outBase = try #require(base.outline(for: 1))
    let outInst = try #require(inst.outline(for: 1))
    // Phantom point 0 shifted by +50 -> contour points shift left by -50!
    #expect(abs(outBase.bounds.minX - 100) < 0.5)
    #expect(abs(outInst.bounds.minX - 50) < 0.5)

    let hb = HarfBuzzShaperBackend()
    #expect(hb.canShape(face: inst) == hb.supportsVariations)
    let unavailableHB = HarfBuzzShaperBackend(
      loader: HarfBuzzDynamicLoader(candidatePaths: ["/nonexistent/libharfbuzz.so.999"])
    )
    #expect(unavailableHB.canShape(face: inst) == false)
  }
}
