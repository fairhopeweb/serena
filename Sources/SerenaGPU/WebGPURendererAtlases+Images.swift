internal import CWebGPU
internal import SerenaRender

extension WebGPUResourcePool {
  var imageCount: Int { imageTextures.count }

  func uploadImage(_ image: RGBA8Framebuffer) throws(SerenaGPUError) {
    let maxDim = context.maxTextureDimension2D
    guard image.width > 0 && image.height > 0 && image.width <= maxDim && image.height <= maxDim
    else {
      imageTextures.append(dummyImageTexture)
      return
    }
    try Self.validateImageBuffer(image)
    let tex = try makeImageTexture(
      label: "serena.tex.imagePage.\(imageTextures.count)",
      width: image.width,
      height: image.height
    )
    Self.writeTexture2D(
      context: context,
      texture: tex.texture,
      width: image.width,
      height: image.height,
      bytesPerRow: image.width * 4,
      bytes: image.bytes
    )
    imageTextures.append(tex)
  }

  func replaceImage(at index: Int, _ image: RGBA8Framebuffer) throws(SerenaGPUError) {
    guard index >= 0 && index < imageTextures.count else {
      return
    }
    let maxDim = context.maxTextureDimension2D
    guard image.width > 0 && image.height > 0 && image.width <= maxDim && image.height <= maxDim
    else {
      imageTextures[index] = dummyImageTexture
      return
    }
    try Self.validateImageBuffer(image)
    let existing = imageTextures[index]
    let target: OwnedGPUTexture
    if existing !== dummyImageTexture,
      existing.width == image.width && existing.height == image.height
    {
      target = existing
    } else {
      let created = try makeImageTexture(
        label: "serena.tex.imagePage.\(index)",
        width: image.width,
        height: image.height
      )
      imageTextures[index] = created
      target = created
    }
    Self.writeTexture2D(
      context: context,
      texture: target.texture,
      width: image.width,
      height: image.height,
      bytesPerRow: image.width * 4,
      bytes: image.bytes
    )
  }

  func appendDummyImage() {
    imageTextures.append(dummyImageTexture)
  }

  func setDummyImage(at index: Int) {
    guard index >= 0 && index < imageTextures.count else {
      return
    }
    imageTextures[index] = dummyImageTexture
  }

  func truncateImages(to count: Int) {
    let clamped = max(count, 0)
    if clamped < imageTextures.count {
      imageTextures.removeSubrange(clamped..<imageTextures.count)
    }
  }

  private func makeImageTexture(
    label: String,
    width: Int,
    height: Int
  ) throws(SerenaGPUError) -> OwnedGPUTexture {
    try OwnedGPUTexture(
      context: context, owner: owner,
      label: label,
      width: width,
      height: height,
      format: WGPUTextureFormat_RGBA8UnormSrgb,
      usage: WGPUTextureUsage_TextureBinding | WGPUTextureUsage_CopyDst
    )
  }

  private static func validateImageBuffer(_ image: RGBA8Framebuffer) throws(SerenaGPUError) {
    let (pixels, pOv) = image.width.multipliedReportingOverflow(by: image.height)
    let (expected, bOv) = pixels.multipliedReportingOverflow(by: 4)
    guard !pOv && !bOv && image.bytes.count >= expected else {
      throw .deviceError(
        "Image byte buffer too small: got \(image.bytes.count), need \(image.width)x\(image.height)"
      )
    }
  }
}
