import SerenaCore
import SerenaRef
import SerenaRender
import Testing

@Suite("SerenaRef PNG Codec, PixelDiff, & Parallel Parity")
struct SerenaRefOracleTests {
  @Test("Parallel @concurrent tiled rendering matches synchronous submit bit-for-bit")
  func parallelTiledRenderMatchesSynchronousBitExact() async {
    let width = 192
    let height = 96
    let globals = GlobalsUniform(viewport: SIMD2(Float(width), Float(height)))
    let instances = [
      GPUInstance.shadow(
        rect: SIMD4(20, 16, 150, 64),
        radius: 12,
        color: Color(red: 0, green: 0, blue: 0, alpha: 0.4),
        sigma: 6
      ),
      GPUInstance.roundedRect(
        rect: SIMD4(20, 16, 150, 64),
        radius: -12,
        fill: Color.srgb(red: 0.15, green: 0.45, blue: 0.9, alpha: 1.0),
        border: .white,
        borderWidth: 2
      ),
      GPUInstance(
        rect: SIMD4(40, 24, 100, 48),
        fill: SIMD4(0, 0, 0, 0.6),
        params: SIMD4(0, PrimitiveKind.layer.shaderValue, 0, 0)
      ),
      GPUInstance.roundedRect(rect: SIMD4(40, 24, 60, 40), radius: 8, fill: .white),
      GPUInstance.roundedRect(
        rect: SIMD4(70, 32, 60, 40),
        radius: 8,
        fill: Color(red: 1, green: 0.2, blue: 0.2, alpha: 1)
      ),
      GPUInstance(rect: .zero, params: SIMD4(0, PrimitiveKind.layerEnd.shaderValue, 0, 0)),
      GPUInstance(
        rect: SIMD4(100, 30, 60, 40),
        radii: SIMD4(repeating: 6),
        fill: SIMD4(0, 0, 0, 1),
        params: SIMD4(4.0, PrimitiveKind.backdropBlur.shaderValue, 0, 1.0)
      ),
    ]

    var syncBackend = SerenaRefBackend(width: width, height: height, clearColor: Color.black.simd)
    syncBackend.submit(globals: globals, instances: instances.span)

    var parBackend = SerenaRefBackend(width: width, height: height, clearColor: Color.black.simd)
    await parBackend.submitParallel(globals: globals, instances: instances)

    let diff = PixelDiff.compare(syncBackend.framebuffer, parBackend.framebuffer)
    #expect(diff.maxChannelDelta == 0)
    #expect(diff.mismatchedPixels == 0)
    #expect(diff.psnr == .infinity)
  }

  @Test("Pure-Swift PNG encoder produces valid magic, IHDR, CRCs, Adler32, and lossless round-trip")
  func pureSwiftPNGEncodeValidateAndDecode() throws {
    var backend = SerenaRefBackend(
      width: 64,
      height: 48,
      clearColor: Color.srgb(red: 0.1, green: 0.12, blue: 0.18, alpha: 1.0).simd
    )
    let instances = [
      GPUInstance.roundedRect(
        rect: SIMD4(8, 8, 48, 32),
        radius: -10,
        fill: Color.srgb(red: 0.95, green: 0.35, blue: 0.2, alpha: 1.0),
        border: .white,
        borderWidth: 2
      )
    ]
    backend.submit(globals: GlobalsUniform(viewport: SIMD2(64, 48)), instances: instances.span)
    let fb = backend.framebuffer

    let storedPNG = PNGCodec.encode(fb, compression: .stored)
    let huffmanPNG = PNGCodec.encode(fb, compression: .fixedHuffman)

    #expect(Array(storedPNG.prefix(8)) == PNGCodec.signature)
    #expect(Array(huffmanPNG.prefix(8)) == PNGCodec.signature)
    #expect(huffmanPNG.count < storedPNG.count)

    let storedMeta = try PNGCodec.validate(storedPNG)
    #expect(storedMeta.width == 64 && storedMeta.height == 48)
    #expect(storedMeta.bitDepth == 8 && storedMeta.colorType == 6)
    #expect(storedMeta.chunkTypes == ["IHDR", "IDAT", "IEND"])

    let huffmanMeta = try PNGCodec.validate(huffmanPNG)
    #expect(huffmanMeta.width == 64 && huffmanMeta.height == 48)
    #expect(huffmanMeta.adler32 == storedMeta.adler32)

    let decodedStored = try PNGCodec.decode(storedPNG)
    let decodedHuffman = try PNGCodec.decode(huffmanPNG)
    #expect(decodedStored == fb)
    #expect(decodedHuffman == fb)

    // Corrupted CRC and corrupted signature fail validation cleanly.
    var badCRC = huffmanPNG
    badCRC[20] ^= 0xFF
    #expect(throws: PNGError.invalidCRC(chunkType: "IHDR")) {
      _ = try PNGCodec.validate(badCRC)
    }

    var badSig = huffmanPNG
    badSig[0] = 0x00
    #expect(throws: PNGError.invalidSignature) {
      _ = try PNGCodec.validate(badSig)
    }
  }

  @Test("PixelDiff reports exact match, tolerance thresholds, cropping, and visual diffImage")
  func pixelDiffExactMatchAndDriftDetection() {
    let base = RGBA8Framebuffer(
      width: 8,
      height: 8,
      clear: RGBA8Pixel(r: 100, g: 120, b: 140, a: 255)
    )
    let exact = PixelDiff.compare(base, base)
    #expect(exact.maxChannelDelta == 0)
    #expect(exact.mismatchedPixels == 0)
    #expect(exact.meanAbsError == 0.0)
    #expect(exact.psnr == .infinity)
    #expect(exact.diffImage().pixel(x: 3, y: 3) == .black)

    var drifted = base
    drifted.setPixel(x: 2, y: 4, RGBA8Pixel(r: 110, g: 120, b: 140, a: 235))

    let diffStrict = PixelDiff.compare(base, drifted, channelTolerance: 0)
    #expect(diffStrict.maxChannelDelta == 20)
    #expect(diffStrict.mismatchedPixels == 1)
    #expect(abs(diffStrict.meanAbsError - (30.0 / 256.0)) < 1e-9)
    #expect(diffStrict.psnr.isFinite && diffStrict.psnr > 30.0)

    let diffTolerant = PixelDiff.compare(base, drifted, channelTolerance: 20)
    #expect(diffTolerant.mismatchedPixels == 0)

    let visual = diffStrict.diffImage(amplification: 4)
    #expect(visual.pixel(x: 0, y: 0) == .black)
    #expect(visual.pixel(x: 2, y: 4).r == 80)
    #expect(visual.pixel(x: 2, y: 4).b == 80)
    #expect(visual.pixel(x: 2, y: 4).a == 255)

    // Framebuffer cropping extracts the exact pixel sub-rectangle.
    let cropped = drifted.cropped(x: 2, y: 4, width: 2, height: 2)
    #expect(cropped.width == 2 && cropped.height == 2)
    #expect(cropped.pixel(x: 0, y: 0) == RGBA8Pixel(r: 110, g: 120, b: 140, a: 235))
    #expect(cropped.pixel(x: 1, y: 0) == RGBA8Pixel(r: 100, g: 120, b: 140, a: 255))
  }
}
