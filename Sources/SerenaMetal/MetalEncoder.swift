internal import SerenaRender

#if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
  internal import Metal
  internal import QuartzCore
#endif

/// `@safe` owned `MTLRenderCommandEncoder` retaining its parent `MetalCommandBuffer` so teardown
/// is strictly ordered `encoder -> commandBuffer -> context`.
@safe
internal final class MetalRenderEncoder {
  private let commandBuffer: MetalCommandBuffer
  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
    private let encoder: any MTLRenderCommandEncoder
  #endif
  private var ended = false

  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
    init(commandBuffer: MetalCommandBuffer, encoder: any MTLRenderCommandEncoder) {
      self.commandBuffer = commandBuffer
      self.encoder = encoder
    }
  #else
    init(commandBuffer: MetalCommandBuffer) {
      self.commandBuffer = commandBuffer
    }
  #endif

  deinit {
    end()
  }

  func setPipeline(_ pipeline: MetalRenderPipeline) {
    guard !ended else { return }
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      encoder.setRenderPipelineState(pipeline.raw)
    #endif
  }

  func setViewport(width: Int, height: Int) {
    guard !ended else { return }
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      encoder.setViewport(
        MTLViewport(
          originX: 0.0,
          originY: 0.0,
          width: Double(max(width, 1)),
          height: Double(max(height, 1)),
          znear: 0.0,
          zfar: 1.0
        )
      )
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
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      encoder.setScissorRect(
        MTLScissorRect(
          x: Int(rect.x),
          y: Int(rect.y),
          width: Int(rect.width),
          height: Int(rect.height)
        )
      )
    #endif
  }

  func setVertexBuffer(_ buffer: MetalOwnedBuffer, offset: Int = 0, index: UInt32) {
    guard !ended, offset >= 0 else { return }
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      encoder.setVertexBuffer(buffer.buffer.raw, offset: offset, index: Int(index))
    #endif
  }

  func setFragmentBuffer(_ buffer: MetalOwnedBuffer, offset: Int = 0, index: UInt32) {
    guard !ended, offset >= 0 else { return }
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      encoder.setFragmentBuffer(buffer.buffer.raw, offset: offset, index: Int(index))
    #endif
  }

  func setVertexBytes<T: BitwiseCopyable>(_ value: T, index: UInt32) {
    guard !ended else { return }
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      var copy = value
      withUnsafeBytes(of: &copy) { raw in
        guard let base = raw.baseAddress, raw.count > 0 else { return }
        unsafe encoder.setVertexBytes(base, length: raw.count, index: Int(index))
      }
    #endif
  }

  func setFragmentBytes<T: BitwiseCopyable>(_ value: T, index: UInt32) {
    guard !ended else { return }
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      var copy = value
      withUnsafeBytes(of: &copy) { raw in
        guard let base = raw.baseAddress, raw.count > 0 else { return }
        unsafe encoder.setFragmentBytes(base, length: raw.count, index: Int(index))
      }
    #endif
  }

  func setFragmentRawBytes(_ bytes: [UInt8], index: UInt32) {
    guard !ended, !bytes.isEmpty else { return }
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      bytes.withUnsafeBytes { raw in
        guard let base = raw.baseAddress, raw.count > 0 else { return }
        unsafe encoder.setFragmentBytes(base, length: raw.count, index: Int(index))
      }
    #endif
  }

  func setFragmentTexture(_ texture: MetalOwnedTexture, index: UInt32) {
    guard !ended else { return }
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      encoder.setFragmentTexture(texture.texture.raw, index: Int(index))
    #endif
  }

  func setFragmentSampler(_ sampler: MetalSampler, index: UInt32) {
    guard !ended else { return }
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      encoder.setFragmentSamplerState(sampler.raw, index: Int(index))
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
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      encoder.drawPrimitives(
        type: primitive.mtlPrimitiveType,
        vertexStart: max(vertexStart, 0),
        vertexCount: vertexCount,
        instanceCount: instanceCount,
        baseInstance: max(baseInstance, 0)
      )
    #endif
  }

  func end() {
    guard !ended else { return }
    ended = true
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      encoder.endEncoding()
    #endif
  }
}

/// A wait on a producer event orders one renderer's work. Giving each renderer its own queue
/// keeps an independent window or offscreen capture runnable while that producer is stalled.
internal final class MetalSubmissionQueue {
  let context: MetalContext
  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
    let raw: any MTLCommandQueue
  #endif

  init(context: MetalContext) throws(SerenaGPUError) {
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      guard let queue = context.device.makeCommandQueue() else {
        throw .hardwareUnavailable("Failed to create the renderer's Metal command queue")
      }
      self.context = context
      self.raw = queue
    #else
      throw .hardwareUnavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }
}

/// `@safe` owned `MTLCommandBuffer` encapsulating render passes, texture blits, and submission.
@safe
internal final class MetalCommandBuffer {
  let context: MetalContext
  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
    internal let commandBuffer: any MTLCommandBuffer
  #endif
  private(set) var committed = false
  var submission: GPUFrameResources<MetalOwnedTexture, MetalOwnedBuffer>?

  init(queue: MetalSubmissionQueue) throws(SerenaGPUError) {
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      guard let created = queue.raw.makeCommandBuffer() else {
        throw .deviceError("Failed to allocate MTLCommandBuffer")
      }
      self.context = queue.context
      self.commandBuffer = created
    #else
      throw .hardwareUnavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }

  func beginRenderPass(
    target: MetalOwnedTexture,
    loadClear: Bool,
    clearColor: SIMD4<Float> = .zero,
    discardContents: Bool = false
  ) throws(SerenaGPUError) -> MetalRenderEncoder {
    guard !committed else {
      throw .deviceError("Metal command buffer was already committed")
    }
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      return try beginPass(
        for: target.texture.raw,
        loadClear: loadClear,
        clearColor: clearColor,
        discardContents: discardContents,
        errorMessage: "Failed to begin Metal render pass"
      )
    #else
      throw .hardwareUnavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }

  func beginDrawablePass(
    drawable: MetalOwnedDrawable,
    loadClear: Bool,
    clearColor: SIMD4<Float> = .zero,
    discardContents: Bool = false
  ) throws(SerenaGPUError) -> MetalRenderEncoder {
    guard !committed else {
      throw .deviceError("Metal command buffer was already committed")
    }
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      return try beginPass(
        for: drawable.drawable.raw.texture,
        loadClear: loadClear,
        clearColor: clearColor,
        discardContents: discardContents,
        errorMessage: "Failed to begin Metal drawable render pass"
      )
    #else
      throw .hardwareUnavailable("SerenaMetal is unavailable without the SerenaMetal trait")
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
  ) throws(SerenaGPUError) {
    guard !committed else {
      throw .deviceError("Metal command buffer was already committed")
    }
    guard width > 0 && height > 0 else { return }
    guard src.format == dst.format else {
      throw .deviceError("Metal blit format mismatch: \(src.format) vs \(dst.format)")
    }
    guard srcX >= 0 && srcY >= 0 && dstX >= 0 && dstY >= 0,
      width <= src.width - srcX && height <= src.height - srcY,
      width <= dst.width - dstX && height <= dst.height - dstY
    else {
      throw .deviceError("Metal texture blit copy region out of bounds")
    }
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      guard isOpen, let blit = commandBuffer.makeBlitCommandEncoder() else {
        throw .deviceError("Metal texture blit copy failed (\(width)x\(height))")
      }
      blit.copy(
        from: src.texture.raw,
        sourceSlice: 0,
        sourceLevel: 0,
        sourceOrigin: MTLOrigin(x: srcX, y: srcY, z: 0),
        sourceSize: MTLSize(width: width, height: height, depth: 1),
        to: dst.texture.raw,
        destinationSlice: 0,
        destinationLevel: 0,
        destinationOrigin: MTLOrigin(x: dstX, y: dstY, z: 0)
      )
      blit.endEncoding()
    #else
      throw .hardwareUnavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }

  func commitAndWait() throws(SerenaGPUError) {
    try commit()
    try waitUntilCompleted()
  }

  func commit() throws(SerenaGPUError) {
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      guard !committed, isOpen else {
        throw .deviceError("Metal command buffer was already committed")
      }
      committed = true
      commandBuffer.commit()
    #else
      throw .hardwareUnavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }

  func presentAndCommit(
    drawable: MetalOwnedDrawable,
    presentsWithTransaction: Bool = false
  ) throws(SerenaGPUError) {
    guard !committed else {
      throw .deviceError("Metal command buffer was already committed")
    }
    committed = true
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      guard isOpen else {
        throw .deviceError("Metal command buffer was already committed")
      }
      if presentsWithTransaction {
        commandBuffer.commit()
        commandBuffer.waitUntilScheduled()
        guard commandBuffer.status != .error else {
          throw .deviceError(
            Self.errorMessage(
              for: commandBuffer, fallback: "Metal command buffer execution failed"
            )
          )
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        drawable.drawable.raw.present()
        CATransaction.commit()
        CATransaction.flush()
      } else {
        commandBuffer.present(drawable.drawable.raw)
        commandBuffer.commit()
      }
    #else
      _ = drawable
      _ = presentsWithTransaction
      throw .hardwareUnavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }

  func waitUntilCompleted() throws(SerenaGPUError) {
    guard committed else { return }
    #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
      if commandBuffer.status == .committed || commandBuffer.status == .scheduled {
        commandBuffer.waitUntilCompleted()
      }
      guard commandBuffer.status != .error else {
        throw .deviceError(
          Self.errorMessage(
            for: commandBuffer, fallback: "Metal command buffer execution failed"
          )
        )
      }
    #else
      throw .hardwareUnavailable("SerenaMetal is unavailable without the SerenaMetal trait")
    #endif
  }

  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
    private var isOpen: Bool {
      commandBuffer.status == .notEnqueued || commandBuffer.status == .enqueued
    }

    private func beginPass(
      for texture: any MTLTexture,
      loadClear: Bool,
      clearColor: SIMD4<Float>,
      discardContents: Bool,
      errorMessage: String
    ) throws(SerenaGPUError) -> MetalRenderEncoder {
      guard isOpen else {
        throw .deviceError("Metal command buffer was already committed")
      }
      let c = Self.sanitize(clearColor)
      let descriptor = MTLRenderPassDescriptor()
      guard let attachment = descriptor.colorAttachments[0] else {
        throw .deviceError(errorMessage)
      }
      attachment.texture = texture
      attachment.loadAction = discardContents ? .dontCare : (loadClear ? .clear : .load)
      attachment.storeAction = .store
      attachment.clearColor = MTLClearColor(
        red: Double(c.x),
        green: Double(c.y),
        blue: Double(c.z),
        alpha: Double(c.w)
      )
      guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) else {
        throw .deviceError(errorMessage)
      }
      return MetalRenderEncoder(commandBuffer: self, encoder: encoder)
    }

    private static func errorMessage(
      for commandBuffer: any MTLCommandBuffer,
      fallback: String
    ) -> String {
      commandBuffer.error.map { String(describing: $0) } ?? fallback
    }
  #endif

  private static func sanitize(_ color: SIMD4<Float>) -> SIMD4<Float> {
    SIMD4(
      color.x.isFinite ? color.x : 0.0,
      color.y.isFinite ? color.y : 0.0,
      color.z.isFinite ? color.z : 0.0,
      color.w.isFinite ? color.w : 0.0
    )
  }
}
