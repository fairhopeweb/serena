internal import CWebGPU

@safe
private struct CoreProcs: @unchecked Sendable {
  let createInstance: WGPUProcCreateInstance
  let instanceRelease: WGPUProcInstanceRelease
  let instanceRequestAdapter: WGPUProcInstanceRequestAdapter
  let instanceCreateSurface: WGPUProcInstanceCreateSurface
  let instanceProcessEvents: WGPUProcInstanceProcessEvents?
  let devicePoll: SerenaWGPUProcDevicePoll
  let setLogLevel: SerenaWGPUProcSetLogLevel?
  let getVersion: SerenaWGPUProcGetVersion?
  let queueSubmitForIndex: SerenaWGPUProcQueueSubmitForIndex?
  let adapterGetInfo: WGPUProcAdapterGetInfo
  let adapterInfoFreeMembers: WGPUProcAdapterInfoFreeMembers
  let adapterGetLimits: WGPUProcAdapterGetLimits
  let adapterHasFeature: WGPUProcAdapterHasFeature
  let adapterRequestDevice: WGPUProcAdapterRequestDevice
  let adapterRelease: WGPUProcAdapterRelease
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
}

@safe
private struct ResourceProcs: @unchecked Sendable {
  let queueSubmit: WGPUProcQueueSubmit
  let queueWriteBuffer: WGPUProcQueueWriteBuffer
  let queueWriteTexture: WGPUProcQueueWriteTexture
  let queueRelease: WGPUProcQueueRelease
  let bufferMapAsync: WGPUProcBufferMapAsync
  let bufferGetConstMappedRange: WGPUProcBufferGetConstMappedRange
  let bufferGetMappedRange: WGPUProcBufferGetMappedRange
  let bufferUnmap: WGPUProcBufferUnmap
  let bufferDestroy: WGPUProcBufferDestroy
  let bufferRelease: WGPUProcBufferRelease
  let textureCreateView: WGPUProcTextureCreateView
  let textureDestroy: WGPUProcTextureDestroy
  let textureRelease: WGPUProcTextureRelease
  let textureViewRelease: WGPUProcTextureViewRelease
  let samplerRelease: WGPUProcSamplerRelease
  let shaderModuleRelease: WGPUProcShaderModuleRelease
  let bindGroupLayoutRelease: WGPUProcBindGroupLayoutRelease
  let pipelineLayoutRelease: WGPUProcPipelineLayoutRelease
  let bindGroupRelease: WGPUProcBindGroupRelease
  let renderPipelineRelease: WGPUProcRenderPipelineRelease
}

@safe
private struct CommandSurfaceProcs: @unchecked Sendable {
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
  let surfaceGetCapabilities: WGPUProcSurfaceGetCapabilities
  let surfaceCapabilitiesFreeMembers: WGPUProcSurfaceCapabilitiesFreeMembers
  let surfaceConfigure: WGPUProcSurfaceConfigure
  let surfaceUnconfigure: WGPUProcSurfaceUnconfigure
  let surfaceGetCurrentTexture: WGPUProcSurfaceGetCurrentTexture
  let surfacePresent: WGPUProcSurfacePresent
  let surfaceRelease: WGPUProcSurfaceRelease
}

extension WebGPUNativeProcs {
  static func load(from box: WebGPULibraryBox) -> Self? {
    guard
      let core = loadCoreProcs(from: box),
      let res = loadResourceProcs(from: box),
      let cmd = loadCommandAndSurfaceProcs(from: box)
    else {
      return nil
    }
    return assemble(core: core, res: res, cmd: cmd)
  }

  private static func loadCoreProcs(from box: WebGPULibraryBox) -> CoreProcs? {
    guard
      let createInstance: WGPUProcCreateInstance = unsafe loadSym(box, "wgpuCreateInstance"),
      let instanceRelease: WGPUProcInstanceRelease = unsafe loadSym(box, "wgpuInstanceRelease"),
      let instanceRequestAdapter: WGPUProcInstanceRequestAdapter = unsafe loadSym(
        box, "wgpuInstanceRequestAdapter"),
      let instanceCreateSurface: WGPUProcInstanceCreateSurface = unsafe loadSym(
        box, "wgpuInstanceCreateSurface"),
      let devicePoll: SerenaWGPUProcDevicePoll = unsafe loadSym(box, "wgpuDevicePoll"),
      let adapterGetInfo: WGPUProcAdapterGetInfo = unsafe loadSym(box, "wgpuAdapterGetInfo"),
      let adapterInfoFreeMembers: WGPUProcAdapterInfoFreeMembers = unsafe loadSym(
        box, "wgpuAdapterInfoFreeMembers"),
      let adapterGetLimits: WGPUProcAdapterGetLimits = unsafe loadSym(box, "wgpuAdapterGetLimits"),
      let adapterHasFeature: WGPUProcAdapterHasFeature = unsafe loadSym(
        box, "wgpuAdapterHasFeature"),
      let adapterRequestDevice: WGPUProcAdapterRequestDevice = unsafe loadSym(
        box, "wgpuAdapterRequestDevice"),
      let adapterRelease: WGPUProcAdapterRelease = unsafe loadSym(box, "wgpuAdapterRelease"),
      let deviceGetQueue: WGPUProcDeviceGetQueue = unsafe loadSym(box, "wgpuDeviceGetQueue"),
      let deviceGetLimits: WGPUProcDeviceGetLimits = unsafe loadSym(box, "wgpuDeviceGetLimits"),
      let deviceHasFeature: WGPUProcDeviceHasFeature = unsafe loadSym(box, "wgpuDeviceHasFeature"),
      let devicePushErrorScope: WGPUProcDevicePushErrorScope = unsafe loadSym(
        box, "wgpuDevicePushErrorScope"),
      let devicePopErrorScope: WGPUProcDevicePopErrorScope = unsafe loadSym(
        box, "wgpuDevicePopErrorScope"),
      let deviceCreateShaderModule: WGPUProcDeviceCreateShaderModule = unsafe loadSym(
        box, "wgpuDeviceCreateShaderModule"),
      let deviceCreateBindGroupLayout: WGPUProcDeviceCreateBindGroupLayout = unsafe loadSym(
        box, "wgpuDeviceCreateBindGroupLayout"),
      let deviceCreatePipelineLayout: WGPUProcDeviceCreatePipelineLayout = unsafe loadSym(
        box, "wgpuDeviceCreatePipelineLayout"),
      let deviceCreateRenderPipeline: WGPUProcDeviceCreateRenderPipeline = unsafe loadSym(
        box, "wgpuDeviceCreateRenderPipeline"),
      let deviceCreateBuffer: WGPUProcDeviceCreateBuffer = unsafe loadSym(
        box, "wgpuDeviceCreateBuffer"),
      let deviceCreateTexture: WGPUProcDeviceCreateTexture = unsafe loadSym(
        box, "wgpuDeviceCreateTexture"),
      let deviceCreateSampler: WGPUProcDeviceCreateSampler = unsafe loadSym(
        box, "wgpuDeviceCreateSampler"),
      let deviceCreateBindGroup: WGPUProcDeviceCreateBindGroup = unsafe loadSym(
        box, "wgpuDeviceCreateBindGroup"),
      let deviceCreateCommandEncoder: WGPUProcDeviceCreateCommandEncoder = unsafe loadSym(
        box, "wgpuDeviceCreateCommandEncoder"),
      let deviceDestroy: WGPUProcDeviceDestroy = unsafe loadSym(box, "wgpuDeviceDestroy"),
      let deviceRelease: WGPUProcDeviceRelease = unsafe loadSym(box, "wgpuDeviceRelease")
    else { return nil }
    return unsafe CoreProcs(
      createInstance: createInstance, instanceRelease: instanceRelease,
      instanceRequestAdapter: instanceRequestAdapter, instanceCreateSurface: instanceCreateSurface,
      instanceProcessEvents: unsafe loadSym(box, "wgpuInstanceProcessEvents"),
      devicePoll: devicePoll, setLogLevel: loadSym(box, "wgpuSetLogLevel"),
      getVersion: loadSym(box, "wgpuGetVersion"),
      queueSubmitForIndex: unsafe loadSym(box, "wgpuQueueSubmitForIndex"),
      adapterGetInfo: adapterGetInfo, adapterInfoFreeMembers: adapterInfoFreeMembers,
      adapterGetLimits: adapterGetLimits, adapterHasFeature: adapterHasFeature,
      adapterRequestDevice: adapterRequestDevice, adapterRelease: adapterRelease,
      deviceGetQueue: deviceGetQueue, deviceGetLimits: deviceGetLimits,
      deviceHasFeature: deviceHasFeature, devicePushErrorScope: devicePushErrorScope,
      devicePopErrorScope: devicePopErrorScope, deviceCreateShaderModule: deviceCreateShaderModule,
      deviceCreateBindGroupLayout: deviceCreateBindGroupLayout,
      deviceCreatePipelineLayout: deviceCreatePipelineLayout,
      deviceCreateRenderPipeline: deviceCreateRenderPipeline,
      deviceCreateBuffer: deviceCreateBuffer, deviceCreateTexture: deviceCreateTexture,
      deviceCreateSampler: deviceCreateSampler, deviceCreateBindGroup: deviceCreateBindGroup,
      deviceCreateCommandEncoder: deviceCreateCommandEncoder, deviceDestroy: deviceDestroy,
      deviceRelease: deviceRelease
    )
  }

  private static func loadResourceProcs(from box: WebGPULibraryBox) -> ResourceProcs? {
    guard
      let queueSubmit: WGPUProcQueueSubmit = unsafe loadSym(box, "wgpuQueueSubmit"),
      let queueWriteBuffer: WGPUProcQueueWriteBuffer = unsafe loadSym(box, "wgpuQueueWriteBuffer"),
      let queueWriteTexture: WGPUProcQueueWriteTexture = unsafe loadSym(
        box, "wgpuQueueWriteTexture"),
      let queueRelease: WGPUProcQueueRelease = unsafe loadSym(box, "wgpuQueueRelease"),
      let bufferMapAsync: WGPUProcBufferMapAsync = unsafe loadSym(box, "wgpuBufferMapAsync"),
      let bufferGetConstMappedRange: WGPUProcBufferGetConstMappedRange = unsafe loadSym(
        box, "wgpuBufferGetConstMappedRange"),
      let bufferGetMappedRange: WGPUProcBufferGetMappedRange = unsafe loadSym(
        box, "wgpuBufferGetMappedRange"),
      let bufferUnmap: WGPUProcBufferUnmap = unsafe loadSym(box, "wgpuBufferUnmap"),
      let bufferDestroy: WGPUProcBufferDestroy = unsafe loadSym(box, "wgpuBufferDestroy"),
      let bufferRelease: WGPUProcBufferRelease = unsafe loadSym(box, "wgpuBufferRelease"),
      let textureCreateView: WGPUProcTextureCreateView = unsafe loadSym(
        box, "wgpuTextureCreateView"),
      let textureDestroy: WGPUProcTextureDestroy = unsafe loadSym(box, "wgpuTextureDestroy"),
      let textureRelease: WGPUProcTextureRelease = unsafe loadSym(box, "wgpuTextureRelease"),
      let textureViewRelease: WGPUProcTextureViewRelease = unsafe loadSym(
        box, "wgpuTextureViewRelease"),
      let samplerRelease: WGPUProcSamplerRelease = unsafe loadSym(box, "wgpuSamplerRelease"),
      let shaderModuleRelease: WGPUProcShaderModuleRelease = unsafe loadSym(
        box, "wgpuShaderModuleRelease"),
      let bindGroupLayoutRelease: WGPUProcBindGroupLayoutRelease = unsafe loadSym(
        box, "wgpuBindGroupLayoutRelease"),
      let pipelineLayoutRelease: WGPUProcPipelineLayoutRelease = unsafe loadSym(
        box, "wgpuPipelineLayoutRelease"),
      let bindGroupRelease: WGPUProcBindGroupRelease = unsafe loadSym(box, "wgpuBindGroupRelease"),
      let renderPipelineRelease: WGPUProcRenderPipelineRelease = unsafe loadSym(
        box, "wgpuRenderPipelineRelease")
    else { return nil }
    return unsafe ResourceProcs(
      queueSubmit: queueSubmit, queueWriteBuffer: queueWriteBuffer,
      queueWriteTexture: queueWriteTexture, queueRelease: queueRelease,
      bufferMapAsync: bufferMapAsync, bufferGetConstMappedRange: bufferGetConstMappedRange,
      bufferGetMappedRange: bufferGetMappedRange, bufferUnmap: bufferUnmap,
      bufferDestroy: bufferDestroy, bufferRelease: bufferRelease,
      textureCreateView: textureCreateView, textureDestroy: textureDestroy,
      textureRelease: textureRelease, textureViewRelease: textureViewRelease,
      samplerRelease: samplerRelease, shaderModuleRelease: shaderModuleRelease,
      bindGroupLayoutRelease: bindGroupLayoutRelease, pipelineLayoutRelease: pipelineLayoutRelease,
      bindGroupRelease: bindGroupRelease, renderPipelineRelease: renderPipelineRelease
    )
  }

  private static func loadCommandAndSurfaceProcs(
    from box: WebGPULibraryBox
  ) -> CommandSurfaceProcs? {
    guard
      let beginRenderPass: WGPUProcCommandEncoderBeginRenderPass = unsafe loadSym(
        box, "wgpuCommandEncoderBeginRenderPass"),
      let copyBufToBuf: WGPUProcCommandEncoderCopyBufferToBuffer = unsafe loadSym(
        box, "wgpuCommandEncoderCopyBufferToBuffer"),
      let copyBufToTex: WGPUProcCommandEncoderCopyBufferToTexture = unsafe loadSym(
        box, "wgpuCommandEncoderCopyBufferToTexture"),
      let copyTexToBuf: WGPUProcCommandEncoderCopyTextureToBuffer = unsafe loadSym(
        box, "wgpuCommandEncoderCopyTextureToBuffer"),
      let copyTexToTex: WGPUProcCommandEncoderCopyTextureToTexture = unsafe loadSym(
        box, "wgpuCommandEncoderCopyTextureToTexture"),
      let finish: WGPUProcCommandEncoderFinish = unsafe loadSym(box, "wgpuCommandEncoderFinish"),
      let cmdEncRelease: WGPUProcCommandEncoderRelease = unsafe loadSym(
        box, "wgpuCommandEncoderRelease"),
      let cmdBufRelease: WGPUProcCommandBufferRelease = unsafe loadSym(
        box, "wgpuCommandBufferRelease"),
      let setPipe: WGPUProcRenderPassEncoderSetPipeline = unsafe loadSym(
        box, "wgpuRenderPassEncoderSetPipeline"),
      let setBG: WGPUProcRenderPassEncoderSetBindGroup = unsafe loadSym(
        box, "wgpuRenderPassEncoderSetBindGroup"),
      let setVB: WGPUProcRenderPassEncoderSetVertexBuffer = unsafe loadSym(
        box, "wgpuRenderPassEncoderSetVertexBuffer"),
      let setScissor: WGPUProcRenderPassEncoderSetScissorRect = unsafe loadSym(
        box, "wgpuRenderPassEncoderSetScissorRect"),
      let setVP: WGPUProcRenderPassEncoderSetViewport = unsafe loadSym(
        box, "wgpuRenderPassEncoderSetViewport"),
      let draw: WGPUProcRenderPassEncoderDraw = unsafe loadSym(box, "wgpuRenderPassEncoderDraw"),
      let endPass: WGPUProcRenderPassEncoderEnd = unsafe loadSym(box, "wgpuRenderPassEncoderEnd"),
      let passRelease: WGPUProcRenderPassEncoderRelease = unsafe loadSym(
        box, "wgpuRenderPassEncoderRelease"),
      let surfCaps: WGPUProcSurfaceGetCapabilities = unsafe loadSym(
        box, "wgpuSurfaceGetCapabilities"),
      let surfFreeCaps: WGPUProcSurfaceCapabilitiesFreeMembers = unsafe loadSym(
        box, "wgpuSurfaceCapabilitiesFreeMembers"),
      let surfCfg: WGPUProcSurfaceConfigure = unsafe loadSym(box, "wgpuSurfaceConfigure"),
      let surfUncfg: WGPUProcSurfaceUnconfigure = unsafe loadSym(box, "wgpuSurfaceUnconfigure"),
      let surfTex: WGPUProcSurfaceGetCurrentTexture = unsafe loadSym(
        box, "wgpuSurfaceGetCurrentTexture"),
      let surfPresent: WGPUProcSurfacePresent = unsafe loadSym(box, "wgpuSurfacePresent"),
      let surfRelease: WGPUProcSurfaceRelease = unsafe loadSym(box, "wgpuSurfaceRelease")
    else { return nil }
    return unsafe CommandSurfaceProcs(
      commandEncoderBeginRenderPass: beginRenderPass,
      commandEncoderCopyBufferToBuffer: copyBufToBuf,
      commandEncoderCopyBufferToTexture: copyBufToTex,
      commandEncoderCopyTextureToBuffer: copyTexToBuf,
      commandEncoderCopyTextureToTexture: copyTexToTex, commandEncoderFinish: finish,
      commandEncoderRelease: cmdEncRelease, commandBufferRelease: cmdBufRelease,
      renderPassEncoderSetPipeline: setPipe, renderPassEncoderSetBindGroup: setBG,
      renderPassEncoderSetVertexBuffer: setVB, renderPassEncoderSetScissorRect: setScissor,
      renderPassEncoderSetViewport: setVP, renderPassEncoderDraw: draw,
      renderPassEncoderEnd: endPass, renderPassEncoderRelease: passRelease,
      surfaceGetCapabilities: surfCaps, surfaceCapabilitiesFreeMembers: surfFreeCaps,
      surfaceConfigure: surfCfg, surfaceUnconfigure: surfUncfg,
      surfaceGetCurrentTexture: surfTex, surfacePresent: surfPresent, surfaceRelease: surfRelease
    )
  }

  private static func assemble(
    core: CoreProcs,
    res: ResourceProcs,
    cmd: CommandSurfaceProcs
  ) -> Self {
    unsafe Self(
      createInstance: core.createInstance, instanceRelease: core.instanceRelease,
      instanceRequestAdapter: core.instanceRequestAdapter,
      instanceCreateSurface: core.instanceCreateSurface,
      instanceProcessEvents: core.instanceProcessEvents, devicePoll: core.devicePoll,
      setLogLevel: core.setLogLevel, getVersion: core.getVersion,
      queueSubmitForIndex: core.queueSubmitForIndex, adapterGetInfo: core.adapterGetInfo,
      adapterInfoFreeMembers: core.adapterInfoFreeMembers, adapterGetLimits: core.adapterGetLimits,
      adapterHasFeature: core.adapterHasFeature, adapterRequestDevice: core.adapterRequestDevice,
      adapterRelease: core.adapterRelease, deviceGetQueue: core.deviceGetQueue,
      deviceGetLimits: core.deviceGetLimits, deviceHasFeature: core.deviceHasFeature,
      devicePushErrorScope: core.devicePushErrorScope,
      devicePopErrorScope: core.devicePopErrorScope,
      deviceCreateShaderModule: core.deviceCreateShaderModule,
      deviceCreateBindGroupLayout: core.deviceCreateBindGroupLayout,
      deviceCreatePipelineLayout: core.deviceCreatePipelineLayout,
      deviceCreateRenderPipeline: core.deviceCreateRenderPipeline,
      deviceCreateBuffer: core.deviceCreateBuffer, deviceCreateTexture: core.deviceCreateTexture,
      deviceCreateSampler: core.deviceCreateSampler,
      deviceCreateBindGroup: core.deviceCreateBindGroup,
      deviceCreateCommandEncoder: core.deviceCreateCommandEncoder,
      deviceDestroy: core.deviceDestroy, deviceRelease: core.deviceRelease,
      queueSubmit: res.queueSubmit, queueWriteBuffer: res.queueWriteBuffer,
      queueWriteTexture: res.queueWriteTexture, queueRelease: res.queueRelease,
      bufferMapAsync: res.bufferMapAsync, bufferGetConstMappedRange: res.bufferGetConstMappedRange,
      bufferGetMappedRange: res.bufferGetMappedRange, bufferUnmap: res.bufferUnmap,
      bufferDestroy: res.bufferDestroy, bufferRelease: res.bufferRelease,
      textureCreateView: res.textureCreateView, textureDestroy: res.textureDestroy,
      textureRelease: res.textureRelease, textureViewRelease: res.textureViewRelease,
      samplerRelease: res.samplerRelease, shaderModuleRelease: res.shaderModuleRelease,
      bindGroupLayoutRelease: res.bindGroupLayoutRelease,
      pipelineLayoutRelease: res.pipelineLayoutRelease, bindGroupRelease: res.bindGroupRelease,
      renderPipelineRelease: res.renderPipelineRelease,
      commandEncoderBeginRenderPass: cmd.commandEncoderBeginRenderPass,
      commandEncoderCopyBufferToBuffer: cmd.commandEncoderCopyBufferToBuffer,
      commandEncoderCopyBufferToTexture: cmd.commandEncoderCopyBufferToTexture,
      commandEncoderCopyTextureToBuffer: cmd.commandEncoderCopyTextureToBuffer,
      commandEncoderCopyTextureToTexture: cmd.commandEncoderCopyTextureToTexture,
      commandEncoderFinish: cmd.commandEncoderFinish,
      commandEncoderRelease: cmd.commandEncoderRelease,
      commandBufferRelease: cmd.commandBufferRelease,
      renderPassEncoderSetPipeline: cmd.renderPassEncoderSetPipeline,
      renderPassEncoderSetBindGroup: cmd.renderPassEncoderSetBindGroup,
      renderPassEncoderSetVertexBuffer: cmd.renderPassEncoderSetVertexBuffer,
      renderPassEncoderSetScissorRect: cmd.renderPassEncoderSetScissorRect,
      renderPassEncoderSetViewport: cmd.renderPassEncoderSetViewport,
      renderPassEncoderDraw: cmd.renderPassEncoderDraw,
      renderPassEncoderEnd: cmd.renderPassEncoderEnd,
      renderPassEncoderRelease: cmd.renderPassEncoderRelease,
      surfaceGetCapabilities: cmd.surfaceGetCapabilities,
      surfaceCapabilitiesFreeMembers: cmd.surfaceCapabilitiesFreeMembers,
      surfaceConfigure: cmd.surfaceConfigure, surfaceUnconfigure: cmd.surfaceUnconfigure,
      surfaceGetCurrentTexture: cmd.surfaceGetCurrentTexture,
      surfacePresent: cmd.surfacePresent, surfaceRelease: cmd.surfaceRelease
    )
  }
}
