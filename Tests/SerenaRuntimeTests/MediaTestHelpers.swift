import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRef
import SerenaRuntime
import SerenaText
import Testing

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

internal enum MediaTestHelpers {
  @safe
  static var requiresGPU: Bool {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      guard let raw = "SERENA_REQUIRE_GPU".withCString({ unsafe getenv($0) }) else {
        return false
      }
      let value = unsafe String(cString: raw)
      return value == "1" || value == "true" || value == "TRUE"
    #else
      return false
    #endif
  }

  static func renderOnGPUAndRef(
    root: NodeDescriptor,
    width: Int,
    height: Int,
    scale: Float = 1.0,
    clearColor: Color,
    imageAtlasPageSize: Int = 2_048,
    imageAtlasMaxBytes: Int = 64 * 1_024 * 1_024
  ) async throws -> (gpu: RGBA8Framebuffer, ref: RGBA8Framebuffer) {
    let pixelW = Int(Float(width) * scale)
    let pixelH = Int(Float(height) * scale)
    let gpuSession = await AppSession.start(
      width: pixelW,
      height: pixelH,
      clearColor: clearColor,
      preferNativeWebGPU: true,
      imageAtlasPageSize: imageAtlasPageSize,
      imageAtlasMaxBytes: imageAtlasMaxBytes
    )
    if Self.requiresGPU {
      #expect(await gpuSession.isUsingHardwareGPU)
    }
    let refSession = await AppSession.start(
      width: pixelW,
      height: pixelH,
      clearColor: clearColor,
      preferNativeWebGPU: false,
      imageAtlasPageSize: imageAtlasPageSize,
      imageAtlasMaxBytes: imageAtlasMaxBytes
    )

    let viewport = SIMD2<Float>(Float(width), Float(height))
    await gpuSession.commit(root: root, viewport: viewport, scale: scale, at: 0.0)
    await refSession.commit(root: root, viewport: viewport, scale: scale, at: 0.0)

    let gpuPipe = await gpuSession.pipeline
    let refPipe = await refSession.pipeline
    _ = try await gpuPipe.renderFrame(at: 0.0)
    _ = try await refPipe.renderFrame(at: 0.0)
    return (await gpuPipe.framebuffer(), await refPipe.framebuffer())
  }

  static func makeTextRoot(
    text: String,
    style: TextStyle,
    spans: [TextSpan],
    width: Float
  ) -> NodeDescriptor {
    NodeDescriptor(
      id: 1,
      style: CompactStyle(
        direction: .column,
        alignItems: .start,
        padding: .all(10),
        width: .points(width),
        height: .points(64)
      ),
      visual: NodeVisual(background: .black),
      children: [NodeDescriptor(id: 2, text: (text, style), textSpans: spans)]
    )
  }

  static func makeImageChild(
    id: NodeID,
    origin: SIMD2<Float>,
    size: SIMD2<Float>,
    image: NodeImage,
    cornerRadii: SIMD4<Float> = .zero
  ) -> NodeDescriptor {
    NodeDescriptor(
      id: id,
      style: CompactStyle(
        position: .absolute,
        insets: PositionInsets(top: origin.y, left: origin.x),
        width: .points(size.x),
        height: .points(size.y)
      ),
      visual: NodeVisual(image: image, cornerRadii: cornerRadii)
    )
  }

  static func makeImagePagesCommit(
    id: UInt64,
    rect: LayoutRect,
    pages: [RGBA8Framebuffer]
  ) -> SceneCommit {
    let payload = PresentedNodePayload(
      nodeID: 1,
      parentID: nil,
      childIDs: [],
      key: nil,
      role: "image",
      label: nil,
      layoutRect: rect,
      contentInsetOrigin: .zero,
      visual: NodeVisual(background: .black),
      textInstances: [],
      scrollSpec: nil,
      provenance: SourceProvenance()
    )
    return SceneCommit(
      commitID: id,
      timestamp: Double(id) * 0.016,
      viewport: SIMD2(rect.width, rect.height),
      animateInsertions: false,
      targets: [
        SceneTargetNode(
          id: 1,
          rect: rect,
          fill: .black,
          transition: .identity,
          layoutCurve: .instant
        )
      ],
      nodes: [payload],
      atlasImagePages: pages
    )
  }

  static func makeHorizontalTriBandImage(width: Int, height: Int) -> RGBA8Framebuffer {
    var fb = RGBA8Framebuffer(width: width, height: height)
    let q1 = width / 4
    let q3 = width - q1
    for y in 0..<height {
      for x in 0..<width {
        let px: RGBA8Pixel
        if x < q1 {
          px = RGBA8Pixel(r: 255, g: 0, b: 0, a: 255)
        } else if x < q3 {
          px = RGBA8Pixel(r: 0, g: 255, b: 0, a: 255)
        } else {
          px = RGBA8Pixel(r: 0, g: 0, b: 255, a: 255)
        }
        fb.setPixel(x: x, y: y, px)
      }
    }
    return fb
  }

  static func makeVerticalTriBandImage(width: Int, height: Int) -> RGBA8Framebuffer {
    var fb = RGBA8Framebuffer(width: width, height: height)
    let q1 = height / 4
    let q3 = height - q1
    for y in 0..<height {
      let px: RGBA8Pixel
      if y < q1 {
        px = RGBA8Pixel(r: 255, g: 0, b: 0, a: 255)
      } else if y < q3 {
        px = RGBA8Pixel(r: 0, g: 255, b: 0, a: 255)
      } else {
        px = RGBA8Pixel(r: 0, g: 0, b: 255, a: 255)
      }
      for x in 0..<width {
        fb.setPixel(x: x, y: y, px)
      }
    }
    return fb
  }

  static func expectDominantRed(_ px: RGBA8Pixel) {
    #expect(px.r > 230 && px.g < 15 && px.b < 15 && px.a == 255)
  }

  static func expectDominantGreen(_ px: RGBA8Pixel) {
    #expect(px.g > 230 && px.r < 15 && px.b < 15 && px.a == 255)
  }

  static func expectDominantBlue(_ px: RGBA8Pixel) {
    #expect(px.b > 230 && px.r < 15 && px.g < 15 && px.a == 255)
  }

  static func xRangeOfMatchingPixels(
    in fb: RGBA8Framebuffer,
    where predicate: (RGBA8Pixel) -> Bool
  ) -> ClosedRange<Int>? {
    var minX = Int.max
    var maxX = Int.min
    for y in 0..<fb.height {
      for x in 0..<fb.width where predicate(fb.pixel(x: x, y: y)) {
        minX = min(minX, x)
        maxX = max(maxX, x)
      }
    }
    guard minX <= maxX else {
      return nil
    }
    return minX...maxX
  }
}
