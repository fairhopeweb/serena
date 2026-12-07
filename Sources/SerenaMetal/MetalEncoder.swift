#if canImport(CSerenaMetal)
  internal import CSerenaMetal
#endif

/// `@safe` owned `CAMetalDrawable` released deterministically in `deinit`.
@safe
internal final class MetalOwnedDrawable: @unchecked Sendable {
  let handle: MetalDrawableHandle
  let width: Int
  let height: Int

  init(handle: MetalDrawableHandle, width: Int, height: Int) {
    self.handle = handle
    self.width = width
    self.height = height
  }

  deinit {
    #if canImport(CSerenaMetal)
      unsafe serena_metal_drawable_release(handle.opaque)
    #endif
  }
}

/// `@safe` bridge configuring and acquiring drawables from a host `CAMetalLayer`.
@safe
internal enum MetalLayerBridge {
  static func isSupportedDrawableFormat(_ format: MetalPixelFormat) -> Bool {
    format == .bgra8Unorm || format == .bgra8UnormSRGB || format == .rgba16Float
  }

  static func configure(
    context: MetalContext,
    layer: MetalLayerHandle,
    width: Int,
    height: Int,
    pixelFormat: MetalPixelFormat,
    presentMode: MetalPresentMode
  ) throws(MetalError) {
    guard isSupportedDrawableFormat(pixelFormat) else {
      throw .surfaceError("Unsupported CAMetalLayer pixel format: \(pixelFormat)")
    }
    #if canImport(CSerenaMetal)
      guard !layer.isNull, let ptr = unsafe layer.rawPointer else {
        throw .surfaceError("Cannot configure a null CAMetalLayer handle")
      }
      let maxDim = context.adapterInfo.maxTextureDimension2D
      guard width >= 1 && height >= 1 && width <= maxDim && height <= maxDim else {
        throw .surfaceError("Invalid CAMetalLayer dimensions: \(width)x\(height) (max \(maxDim))")
      }
      let ok = unsafe serena_metal_layer_configure(
        context.device.opaque,
        ptr,
        UInt32(width),
        UInt32(height),
        pixelFormat.rawValue,
        presentMode.displaySyncEnabled ? 1 : 0
      )
      guard ok != 0 else {
        throw .surfaceError("Failed to configure CAMetalLayer (\(width)x\(height))")
      }
    #else
      throw .unavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }

  static func nextDrawable(from layer: MetalLayerHandle) -> MetalOwnedDrawable? {
    #if canImport(CSerenaMetal)
      guard !layer.isNull, let ptr = unsafe layer.rawPointer else { return nil }
      var width: UInt32 = 0
      var height: UInt32 = 0
      guard let raw = unsafe serena_metal_layer_next_drawable(ptr, &width, &height) else {
        return nil
      }
      return MetalOwnedDrawable(
        handle: unsafe MetalDrawableHandle(raw),
        width: Int(width),
        height: Int(height)
      )
    #else
      return nil
    #endif
  }
}

/// `@safe` owned `MTLRenderCommandEncoder` retaining its parent `MetalCommandBuffer` so teardown
/// is strictly ordered `encoder -> commandBuffer -> context`.
@safe
internal final class MetalRenderEncoder: @unchecked Sendable {
  private let commandBuffer: MetalCommandBuffer
  private let handle: MetalRenderEncHandle
  private var ended = false

  init(commandBuffer: MetalCommandBuffer, handle: MetalRenderEncHandle) {
    self.commandBuffer = commandBuffer
    self.handle = handle
  }

  deinit {
    end()
  }

  func setPipeline(_ pipeline: MetalPipelineHandle) {
    guard !ended else { return }
    #if canImport(CSerenaMetal)
      unsafe serena_metal_render_set_pipeline(handle.opaque, pipeline.opaque)
    #endif
  }

  func setViewport(width: Int, height: Int) {
    guard !ended else { return }
    #if canImport(CSerenaMetal)
      unsafe serena_metal_render_set_viewport(
        handle.opaque, 0.0, 0.0, Double(max(width, 1)), Double(max(height, 1)))
    #endif
  }

  /// Exact overflow-safe interval intersection `[x, x + max(w, 0)) ∩ [0, targetWidth)`.
  static func intersectScissor(
    x: Int,
    y: Int,
    width: Int,
    height: Int,
    targetWidth: Int,
    targetHeight: Int
  ) -> (x: UInt32, y: UInt32, width: UInt32, height: UInt32) {
    let maxW = max(targetWidth, 0)
    let maxH = max(targetHeight, 0)
    let clampedW = max(width, 0)
    let clampedH = max(height, 0)
    guard maxW > 0 && maxH > 0 && clampedW > 0 && clampedH > 0 else {
      return (0, 0, 0, 0)
    }
    let (rawX1, xOv) = x.addingReportingOverflow(clampedW)
    let x1 = xOv ? Int.max : rawX1
    let (rawY1, yOv) = y.addingReportingOverflow(clampedH)
    let y1 = yOv ? Int.max : rawY1

    let ix0 = max(x, 0)
    let iy0 = max(y, 0)
    let ix1 = min(x1, maxW)
    let iy1 = min(y1, maxH)
    guard ix1 > ix0 && iy1 > iy0 else {
      return (0, 0, 0, 0)
    }
    return (UInt32(ix0), UInt32(iy0), UInt32(ix1 - ix0), UInt32(iy1 - iy0))
  }

  func setScissor(x: Int, y: Int, width: Int, height: Int, targetWidth: Int, targetHeight: Int) {
    guard !ended else { return }
    let rect = Self.intersectScissor(
      x: x, y: y, width: width, height: height,
      targetWidth: targetWidth, targetHeight: targetHeight
    )
    #if canImport(CSerenaMetal)
      unsafe serena_metal_render_set_scissor(
        handle.opaque, rect.x, rect.y, rect.width, rect.height)
    #endif
  }

  func setVertexBuffer(_ buffer: MetalOwnedBuffer, offset: Int = 0, index: UInt32) {
    guard !ended, offset >= 0 else { return }
    #if canImport(CSerenaMetal)
      unsafe serena_metal_render_set_vertex_buffer(
        handle.opaque, buffer.handle.opaque, offset, index)
    #endif
  }

  func setFragmentBuffer(_ buffer: MetalOwnedBuffer, offset: Int = 0, index: UInt32) {
    guard !ended, offset >= 0 else { return }
    #if canImport(CSerenaMetal)
      unsafe serena_metal_render_set_fragment_buffer(
        handle.opaque, buffer.handle.opaque, offset, index)
    #endif
  }

  func setVertexBytes<T: BitwiseCopyable>(_ value: T, index: UInt32) {
    guard !ended else { return }
    #if canImport(CSerenaMetal)
      var copy = value
      withUnsafeBytes(of: &copy) { raw in
        guard let base = raw.baseAddress else { return }
        unsafe serena_metal_render_set_vertex_bytes(handle.opaque, base, raw.count, index)
      }
    #endif
  }

  func setFragmentBytes<T: BitwiseCopyable>(_ value: T, index: UInt32) {
    guard !ended else { return }
    #if canImport(CSerenaMetal)
      var copy = value
      withUnsafeBytes(of: &copy) { raw in
        guard let base = raw.baseAddress else { return }
        unsafe serena_metal_render_set_fragment_bytes(handle.opaque, base, raw.count, index)
      }
    #endif
  }

  func setFragmentRawBytes(_ bytes: [UInt8], index: UInt32) {
    guard !ended, !bytes.isEmpty else { return }
    #if canImport(CSerenaMetal)
      bytes.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        unsafe serena_metal_render_set_fragment_bytes(handle.opaque, base, raw.count, index)
      }
    #endif
  }

  func setFragmentTexture(_ texture: MetalOwnedTexture, index: UInt32) {
    guard !ended else { return }
    #if canImport(CSerenaMetal)
      unsafe serena_metal_render_set_fragment_texture(handle.opaque, texture.handle.opaque, index)
    #endif
  }

  func setFragmentSampler(_ sampler: MetalSamplerHandle, index: UInt32) {
    guard !ended else { return }
    #if canImport(CSerenaMetal)
      unsafe serena_metal_render_set_fragment_sampler(handle.opaque, sampler.opaque, index)
    #endif
  }

  func draw(
    primitive: MetalPrimitiveType,
    vertexStart: Int = 0,
    vertexCount: Int,
    instanceCount: Int = 1,
    baseInstance: Int = 0
  ) {
    guard !ended, vertexCount > 0, instanceCount > 0 else { return }
    #if canImport(CSerenaMetal)
      unsafe serena_metal_render_draw(
        handle.opaque,
        primitive.rawValue,
        UInt32(max(vertexStart, 0)),
        UInt32(vertexCount),
        UInt32(instanceCount),
        UInt32(max(baseInstance, 0))
      )
    #endif
  }

  func end() {
    guard !ended else { return }
    ended = true
    #if canImport(CSerenaMetal)
      unsafe serena_metal_render_end(handle.opaque)
    #endif
  }
}

/// `@safe` owned `MTLCommandBuffer` encapsulating render passes, texture blits, and submission.
@safe
internal final class MetalCommandBuffer: @unchecked Sendable {
  let context: MetalContext
  private let handle: MetalCmdBufHandle
  private var committed = false

  init(context: MetalContext) throws(MetalError) {
    #if canImport(CSerenaMetal)
      guard let raw = unsafe serena_metal_cmdbuf_begin(context.device.opaque) else {
        throw .commandBufferFailed("Failed to allocate MTLCommandBuffer")
      }
      self.context = context
      self.handle = unsafe MetalCmdBufHandle(raw)
    #else
      throw .unavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }

  deinit {
    #if canImport(CSerenaMetal)
      unsafe serena_metal_cmdbuf_release(handle.opaque)
    #endif
  }

  func beginRenderPass(
    target: MetalOwnedTexture,
    loadClear: Bool,
    clearColor: SIMD4<Float> = .zero
  ) throws(MetalError) -> MetalRenderEncoder {
    guard !committed else {
      throw .commandBufferFailed("Metal command buffer was already committed")
    }
    #if canImport(CSerenaMetal)
      let c = Self.sanitize(clearColor)
      guard
        let raw = unsafe serena_metal_render_begin(
          handle.opaque, target.handle.opaque, loadClear ? 1 : 0, c.x, c.y, c.z, c.w)
      else {
        throw .commandBufferFailed("Failed to begin Metal render pass")
      }
      return MetalRenderEncoder(commandBuffer: self, handle: unsafe MetalRenderEncHandle(raw))
    #else
      throw .unavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }

  func beginDrawablePass(
    drawable: MetalOwnedDrawable,
    loadClear: Bool,
    clearColor: SIMD4<Float> = .zero
  ) throws(MetalError) -> MetalRenderEncoder {
    guard !committed else {
      throw .commandBufferFailed("Metal command buffer was already committed")
    }
    #if canImport(CSerenaMetal)
      let c = Self.sanitize(clearColor)
      guard
        let raw = unsafe serena_metal_render_begin_drawable(
          handle.opaque, drawable.handle.opaque, loadClear ? 1 : 0, c.x, c.y, c.z, c.w)
      else {
        throw .commandBufferFailed("Failed to begin Metal drawable render pass")
      }
      return MetalRenderEncoder(commandBuffer: self, handle: unsafe MetalRenderEncHandle(raw))
    #else
      throw .unavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }

  func blitCopyTexture(
    src: MetalOwnedTexture,
    srcX: Int,
    srcY: Int,
    dst: MetalOwnedTexture,
    dstX: Int = 0,
    dstY: Int = 0,
    width: Int,
    height: Int
  ) throws(MetalError) {
    guard !committed else {
      throw .commandBufferFailed("Metal command buffer was already committed")
    }
    guard width > 0 && height > 0 else { return }
    guard src.format == dst.format else {
      throw .commandBufferFailed("Metal blit format mismatch: \(src.format) vs \(dst.format)")
    }
    guard srcX >= 0 && srcY >= 0 && dstX >= 0 && dstY >= 0,
      width <= src.width - srcX && height <= src.height - srcY,
      width <= dst.width - dstX && height <= dst.height - dstY
    else {
      throw .commandBufferFailed("Metal texture blit copy region out of bounds")
    }
    #if canImport(CSerenaMetal)
      let ok = unsafe serena_metal_cmdbuf_blit_copy_texture(
        handle.opaque,
        src.handle.opaque,
        UInt32(srcX),
        UInt32(srcY),
        dst.handle.opaque,
        UInt32(dstX),
        UInt32(dstY),
        UInt32(width),
        UInt32(height)
      )
      guard ok != 0 else {
        throw .commandBufferFailed("Metal texture blit copy failed (\(width)x\(height))")
      }
    #else
      throw .unavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }

  func commitAndWait() throws(MetalError) {
    guard !committed else {
      throw .commandBufferFailed("Metal command buffer was already committed")
    }
    committed = true
    #if canImport(CSerenaMetal)
      var errBuf = [CChar](repeating: 0, count: MetalErrorBuffer.capacity)
      let ok: Int32 = errBuf.withUnsafeMutableBufferPointer { errPtr in
        unsafe serena_metal_cmdbuf_commit_and_wait(handle.opaque, errPtr.baseAddress, errPtr.count)
      }
      guard ok != 0 else {
        let msg = MetalErrorBuffer.decode(errBuf, fallback: "Metal command buffer execution failed")
        throw .commandBufferFailed(msg)
      }
    #else
      throw .unavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }

  func presentAndCommit(drawable: MetalOwnedDrawable) throws(MetalError) {
    guard !committed else {
      throw .commandBufferFailed("Metal command buffer was already committed")
    }
    committed = true
    #if canImport(CSerenaMetal)
      var errBuf = [CChar](repeating: 0, count: MetalErrorBuffer.capacity)
      let ok: Int32 = errBuf.withUnsafeMutableBufferPointer { errPtr in
        unsafe serena_metal_cmdbuf_present_and_commit(
          handle.opaque, drawable.handle.opaque, errPtr.baseAddress, errPtr.count)
      }
      guard ok != 0 else {
        let msg = MetalErrorBuffer.decode(errBuf, fallback: "Metal present commit failed")
        throw .commandBufferFailed(msg)
      }
    #else
      throw .unavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }

  func waitUntilCompleted() throws(MetalError) {
    guard committed else { return }
    #if canImport(CSerenaMetal)
      var errBuf = [CChar](repeating: 0, count: MetalErrorBuffer.capacity)
      let ok: Int32 = errBuf.withUnsafeMutableBufferPointer { errPtr in
        unsafe serena_metal_cmdbuf_wait(handle.opaque, errPtr.baseAddress, errPtr.count)
      }
      guard ok != 0 else {
        let msg = MetalErrorBuffer.decode(errBuf, fallback: "Metal command buffer execution failed")
        throw .commandBufferFailed(msg)
      }
    #else
      throw .unavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }

  private static func sanitize(_ color: SIMD4<Float>) -> SIMD4<Float> {
    SIMD4(
      color.x.isFinite ? color.x : 0.0,
      color.y.isFinite ? color.y : 0.0,
      color.z.isFinite ? color.z : 0.0,
      color.w.isFinite ? color.w : 0.0
    )
  }
}
