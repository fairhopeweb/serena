internal import CWebGPU

internal let wgpuFalse: WGPUBool = 0
internal let wgpuTrue: WGPUBool = 1

internal enum InstanceTag {}
internal enum AdapterTag {}
internal enum DeviceTag {}
internal enum QueueTag {}
internal enum BufferTag {}
internal enum TextureTag {}
internal enum TextureViewTag {}
internal enum SamplerTag {}
internal enum ShaderModuleTag {}
internal enum BindGroupLayoutTag {}
internal enum PipelineLayoutTag {}
internal enum BindGroupTag {}
internal enum RenderPipelineTag {}
internal enum CommandEncoderTag {}
internal enum CommandBufferTag {}
internal enum RenderPassEncoderTag {}
internal enum SurfaceTag {}

/// Zero-cost `@safe` phantom-typed wrapper around an opaque `webgpu.h` C handle (`OpaquePointer`).
///
/// Keeps all handle storage, collections, and Swift value passing memory-safe while isolating
/// raw `OpaquePointer` bridging strictly to C FFI call sites.
@safe
internal struct WGPUHandle<Tag>: BitwiseCopyable, @unchecked Sendable, Equatable, Hashable {
  private let raw: OpaquePointer

  @unsafe
  init(_ raw: OpaquePointer) {
    unsafe self.raw = unsafe raw
  }

  @unsafe
  var opaque: OpaquePointer {
    unsafe raw
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    unsafe lhs.raw == rhs.raw
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(UInt(bitPattern: unsafe raw))
  }
}

internal typealias InstanceHandle = WGPUHandle<InstanceTag>
internal typealias AdapterHandle = WGPUHandle<AdapterTag>
internal typealias DeviceHandle = WGPUHandle<DeviceTag>
internal typealias QueueHandle = WGPUHandle<QueueTag>
internal typealias BufferHandle = WGPUHandle<BufferTag>
internal typealias TextureHandle = WGPUHandle<TextureTag>
internal typealias TextureViewHandle = WGPUHandle<TextureViewTag>
internal typealias SamplerHandle = WGPUHandle<SamplerTag>
internal typealias ShaderModuleHandle = WGPUHandle<ShaderModuleTag>
internal typealias BindGroupLayoutHandle = WGPUHandle<BindGroupLayoutTag>
internal typealias PipelineLayoutHandle = WGPUHandle<PipelineLayoutTag>
internal typealias BindGroupHandle = WGPUHandle<BindGroupTag>
internal typealias RenderPipelineHandle = WGPUHandle<RenderPipelineTag>
internal typealias CommandEncoderHandle = WGPUHandle<CommandEncoderTag>
internal typealias CommandBufferHandle = WGPUHandle<CommandBufferTag>
internal typealias RenderPassEncoderHandle = WGPUHandle<RenderPassEncoderTag>
internal typealias SurfaceHandle = WGPUHandle<SurfaceTag>

/// `@safe` leaf holding all dynamically resolved `webgpu.h` and `wgpu.h` C ABI function pointers.
@safe
internal struct WebGPUNativeProcs: Sendable {
  // Instance & extensions
  let createInstance: WGPUProcCreateInstance
  let instanceRelease: WGPUProcInstanceRelease
  let instanceRequestAdapter: WGPUProcInstanceRequestAdapter
  let instanceCreateSurface: WGPUProcInstanceCreateSurface
  let instanceProcessEvents: WGPUProcInstanceProcessEvents?
  let devicePoll: SerenaWGPUProcDevicePoll
  let setLogLevel: SerenaWGPUProcSetLogLevel?
  let getVersion: SerenaWGPUProcGetVersion?
  let queueSubmitForIndex: SerenaWGPUProcQueueSubmitForIndex?

  // Adapter
  let adapterGetInfo: WGPUProcAdapterGetInfo
  let adapterInfoFreeMembers: WGPUProcAdapterInfoFreeMembers
  let adapterGetLimits: WGPUProcAdapterGetLimits
  let adapterHasFeature: WGPUProcAdapterHasFeature
  let adapterRequestDevice: WGPUProcAdapterRequestDevice
  let adapterRelease: WGPUProcAdapterRelease

  // Device
  let deviceGetQueue: WGPUProcDeviceGetQueue
  let deviceGetLimits: WGPUProcDeviceGetLimits
  let deviceHasFeature: WGPUProcDeviceHasFeature
  let devicePushErrorScope: WGPUProcDevicePushErrorScope
  let devicePopErrorScope: WGPUProcDevicePopErrorScope
  let deviceCreateShaderModule: WGPUProcDeviceCreateShaderModule
  let deviceCreateBindGroupLayout: WGPUProcDeviceCreateBindGroupLayout
  let deviceCreatePipelineLayout: WGPUProcDeviceCreatePipelineLayout
  let deviceCreateRenderPipeline: WGPUProcDeviceCreateRenderPipeline
  let deviceCreateBuffer: WGPUProcDeviceCreateBuffer
  let deviceCreateTexture: WGPUProcDeviceCreateTexture
  let deviceCreateSampler: WGPUProcDeviceCreateSampler
  let deviceCreateBindGroup: WGPUProcDeviceCreateBindGroup
  let deviceCreateCommandEncoder: WGPUProcDeviceCreateCommandEncoder
  let deviceDestroy: WGPUProcDeviceDestroy
  let deviceRelease: WGPUProcDeviceRelease

  // Queue
  let queueSubmit: WGPUProcQueueSubmit
  let queueWriteBuffer: WGPUProcQueueWriteBuffer
  let queueWriteTexture: WGPUProcQueueWriteTexture
  let queueRelease: WGPUProcQueueRelease

  // Buffer
  let bufferMapAsync: WGPUProcBufferMapAsync
  let bufferGetConstMappedRange: WGPUProcBufferGetConstMappedRange
  let bufferGetMappedRange: WGPUProcBufferGetMappedRange
  let bufferUnmap: WGPUProcBufferUnmap
  let bufferDestroy: WGPUProcBufferDestroy
  let bufferRelease: WGPUProcBufferRelease

  // Texture / View / Sampler
  let textureCreateView: WGPUProcTextureCreateView
  let textureDestroy: WGPUProcTextureDestroy
  let textureRelease: WGPUProcTextureRelease
  let textureViewRelease: WGPUProcTextureViewRelease
  let samplerRelease: WGPUProcSamplerRelease

  // Pipeline / BindGroup / ShaderModule
  let shaderModuleRelease: WGPUProcShaderModuleRelease
  let bindGroupLayoutRelease: WGPUProcBindGroupLayoutRelease
  let pipelineLayoutRelease: WGPUProcPipelineLayoutRelease
  let bindGroupRelease: WGPUProcBindGroupRelease
  let renderPipelineRelease: WGPUProcRenderPipelineRelease

  // CommandEncoder / RenderPassEncoder / CommandBuffer
  let commandEncoderBeginRenderPass: WGPUProcCommandEncoderBeginRenderPass
  let commandEncoderCopyBufferToBuffer: WGPUProcCommandEncoderCopyBufferToBuffer
  let commandEncoderCopyBufferToTexture: WGPUProcCommandEncoderCopyBufferToTexture
  let commandEncoderCopyTextureToBuffer: WGPUProcCommandEncoderCopyTextureToBuffer
  let commandEncoderCopyTextureToTexture: WGPUProcCommandEncoderCopyTextureToTexture
  let commandEncoderFinish: WGPUProcCommandEncoderFinish
  let commandEncoderRelease: WGPUProcCommandEncoderRelease
  let commandBufferRelease: WGPUProcCommandBufferRelease
  let renderPassEncoderSetPipeline: WGPUProcRenderPassEncoderSetPipeline
  let renderPassEncoderSetBindGroup: WGPUProcRenderPassEncoderSetBindGroup
  let renderPassEncoderSetVertexBuffer: WGPUProcRenderPassEncoderSetVertexBuffer
  let renderPassEncoderSetScissorRect: WGPUProcRenderPassEncoderSetScissorRect
  let renderPassEncoderSetViewport: WGPUProcRenderPassEncoderSetViewport
  let renderPassEncoderDraw: WGPUProcRenderPassEncoderDraw
  let renderPassEncoderEnd: WGPUProcRenderPassEncoderEnd
  let renderPassEncoderRelease: WGPUProcRenderPassEncoderRelease

  // Surface
  let surfaceGetCapabilities: WGPUProcSurfaceGetCapabilities
  let surfaceCapabilitiesFreeMembers: WGPUProcSurfaceCapabilitiesFreeMembers
  let surfaceConfigure: WGPUProcSurfaceConfigure
  let surfaceUnconfigure: WGPUProcSurfaceUnconfigure
  let surfaceGetCurrentTexture: WGPUProcSurfaceGetCurrentTexture
  let surfacePresent: WGPUProcSurfacePresent
  let surfaceRelease: WGPUProcSurfaceRelease

  /// `T` must match the symbol's C ABI, and `box` must outlive all uses of the result.
  @unsafe
  internal static func loadSym<T>(_ box: WebGPULibraryBox, _ name: String, as _: T.Type = T.self)
    -> T?
  {
    guard let raw = unsafe box.loadSymbol(name) else { return nil }
    return unsafe unsafeBitCast(raw, to: T.self)
  }
}

/// `@safe` helpers for bridging Swift `String` values to and from `WGPUStringView`.
@safe
internal enum WGPUStringBridge {
  static var empty: WGPUStringView {
    unsafe WGPUStringView(data: nil, length: 0)
  }

  static func withStringView<R>(_ string: String, _ body: (WGPUStringView) throws -> R) rethrows
    -> R
  {
    let utf8Count = string.utf8.count
    return try string.withCString { cStr in
      let view = unsafe WGPUStringView(data: cStr, length: utf8Count)
      return try unsafe body(view)
    }
  }

  static func toSwiftString(_ view: WGPUStringView) -> String {
    guard let ptr = unsafe view.data else { return "" }
    let rawLength = unsafe view.length
    if UInt(bitPattern: rawLength) == UInt.max {
      return unsafe String(cString: ptr)
    }
    guard rawLength > 0 else { return "" }
    return unsafe ptr.withMemoryRebound(to: UInt8.self, capacity: rawLength) { u8Ptr in
      let buf = unsafe UnsafeBufferPointer(start: u8Ptr, count: rawLength)
      return unsafe String(decoding: buf, as: UTF8.self)
    }
  }

  internal static func decodeForTesting(_ string: String?, useStrlenSentinel: Bool) -> String {
    guard let string else {
      let len = useStrlenSentinel ? Int(bitPattern: UInt.max) : 0
      return unsafe toSwiftString(WGPUStringView(data: nil, length: len))
    }
    return string.withCString { cStr in
      let len = useStrlenSentinel ? Int(bitPattern: UInt.max) : string.utf8.count
      return unsafe toSwiftString(WGPUStringView(data: cStr, length: len))
    }
  }
}
