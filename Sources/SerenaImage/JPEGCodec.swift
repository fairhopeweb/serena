public import SerenaRender

/// A pure Swift baseline JPEG encoder with 4:2:0 chroma subsampling.
public enum JPEGCodec {
  /// Encodes straight-alpha sRGB pixels as an opaque JFIF image. Transparent pixels are
  /// composited over the RGB channels of `backgroundColor` before chroma subsampling.
  /// A finite quality from 0 through 1 controls quantization. Encoded size depends on content.
  /// Throws `ImageError` for invalid quality, dimensions or framebuffer storage.
  public static func encode(
    _ framebuffer: RGBA8Framebuffer,
    quality: Double = 0.88,
    backgroundColor: RGBA8Pixel = .white
  ) throws(ImageError) -> [UInt8] {
    let width = framebuffer.width
    let height = framebuffer.height
    try ImageDecoder.validateDimensions(width: width, height: height)
    guard framebuffer.bytes.count == width * height * 4 else {
      throw .corruptData("JPEG input storage does not match dimensions")
    }
    guard quality.isFinite && (0...1).contains(quality) else {
      throw .invalidHeader("JPEG quality must be finite and between 0 and 1")
    }
    let quantization = JPEGQuantization(quality: quality)
    var writer = JPEGHuffmanWriter()
    writer.header(width: width, height: height, quantization: quantization)
    var samples = JPEGSampleBlocks()
    for y in stride(from: 0, to: height, by: 16) {
      for x in stride(from: 0, to: width, by: 16) {
        samples.load(framebuffer, x: x, y: y, background: backgroundColor)
        samples.write(to: &writer, quantization: quantization)
      }
    }
    return writer.finish()
  }
}

/// Six 8×8 blocks per MCU, four Y then one each of Cb and Cr. All scratch space is reused
/// between MCUs, including the separable transform workspace.
private struct JPEGSampleBlocks {
  private var luma = InlineArray<4, InlineArray<64, Double>>(repeating: .init(repeating: 0))
  private var cb = InlineArray<64, Double>(repeating: 0)
  private var cr = InlineArray<64, Double>(repeating: 0)
  private var scratch = InlineArray<64, Double>(repeating: 0)

  mutating func load(_ image: RGBA8Framebuffer, x: Int, y: Int, background: RGBA8Pixel) {
    for row in 0..<8 {
      for col in 0..<8 {
        var red = 0.0
        var green = 0.0
        var blue = 0.0
        let block = (row / 4) * 2 + col / 4
        let base = (row % 4) * 16 + (col % 4) * 2
        for dy in 0..<2 {
          let py = min(image.height - 1, y + row * 2 + dy)
          for dx in 0..<2 {
            let px = min(image.width - 1, x + col * 2 + dx)
            let pixel = image.pixel(x: px, y: py)
            let alpha = Double(pixel.a) / 255
            let r = Double(pixel.r) * alpha + Double(background.r) * (1 - alpha)
            let g = Double(pixel.g) * alpha + Double(background.g) * (1 - alpha)
            let b = Double(pixel.b) * alpha + Double(background.b) * (1 - alpha)
            luma[block][base + dy * 8 + dx] = 0.299 * r + 0.587 * g + 0.114 * b - 128
            red += r
            green += g
            blue += b
          }
        }
        // Chroma is already centered around zero. Average the four composited colors.
        cb[row * 8 + col] = (-0.168736 * red - 0.331264 * green + 0.5 * blue) * 0.25
        cr[row * 8 + col] = (0.5 * red - 0.418688 * green - 0.081312 * blue) * 0.25
      }
    }
  }

  mutating func write(to writer: inout JPEGHuffmanWriter, quantization: JPEGQuantization) {
    for index in 0..<4 {
      JPEGTransform.forward(&luma[index], scratch: &scratch)
      writer.block(luma[index], component: 0, divisors: quantization.luma)
    }
    JPEGTransform.forward(&cb, scratch: &scratch)
    writer.block(cb, component: 1, divisors: quantization.chroma)
    JPEGTransform.forward(&cr, scratch: &scratch)
    writer.block(cr, component: 2, divisors: quantization.chroma)
  }
}
