internal import CWebGPU
internal import SerenaRender

private struct AdapterCallbackPayload: Sendable {
  var status: WGPURequestAdapterStatus = WGPURequestAdapterStatus_Unavailable
  var adapter: AdapterHandle?
  var message: String = ""
  var done: Bool = false
}

private struct DeviceCallbackPayload: Sendable {
  var status: WGPURequestDeviceStatus = WGPURequestDeviceStatus_Error
  var device: DeviceHandle?
  var message: String = ""
  var done: Bool = false
}

extension WebGPUContext {
  internal static func bootstrapHandles(
    box: WebGPULibraryBox,
    procs: WebGPUNativeProcs,
    errorSink: DeviceErrorSink
  ) throws(SerenaGPUError) -> (
    instance: InstanceHandle, adapter: AdapterHandle, device: DeviceHandle, queue: QueueHandle
  ) {
    let instance: InstanceHandle? = withExtendedLifetime(box) {
      guard let raw = unsafe procs.createInstance(nil) else { return nil }
      return unsafe InstanceHandle(raw)
    }
    guard let instance else {
      throw .hardwareUnavailable("wgpuCreateInstance returned null")
    }
    let (adapter, adapterErr) = requestAdapterWithFallback(
      box: box, procs: procs, instance: instance)
    guard let adapter else {
      withExtendedLifetime(box) { unsafe procs.instanceRelease(instance.opaque) }
      throw .hardwareUnavailable("wgpuInstanceRequestAdapter failed: \(adapterErr)")
    }
    let dualSource = withExtendedLifetime(box) {
      unsafe procs.adapterHasFeature(adapter.opaque, WGPUFeatureName_DualSourceBlending) != 0
    }
    let (device, deviceErr) = requestDevice(
      box: box, procs: procs, instance: instance, adapter: adapter,
      enableDualSource: dualSource, errorSink: errorSink
    )
    guard let device else {
      withExtendedLifetime(box) {
        withExtendedLifetime(errorSink) {
          unsafe procs.adapterRelease(adapter.opaque)
          unsafe procs.instanceRelease(instance.opaque)
        }
      }
      throw .hardwareUnavailable("wgpuAdapterRequestDevice failed: \(deviceErr)")
    }
    let queue: QueueHandle? = withExtendedLifetime(box) {
      guard let raw = unsafe procs.deviceGetQueue(device.opaque) else { return nil }
      return unsafe QueueHandle(raw)
    }
    guard let queue else {
      withExtendedLifetime(box) {
        withExtendedLifetime(errorSink) {
          unsafe procs.deviceRelease(device.opaque)
          unsafe procs.adapterRelease(adapter.opaque)
          unsafe procs.instanceRelease(instance.opaque)
        }
      }
      throw .hardwareUnavailable("wgpuDeviceGetQueue returned null")
    }
    return (instance, adapter, device, queue)
  }

  private static func requestAdapterWithFallback(
    box: WebGPULibraryBox,
    procs: WebGPUNativeProcs,
    instance: InstanceHandle
  ) -> (AdapterHandle?, String) {
    let primary = requestSingleAdapter(
      box: box, procs: procs, instance: instance, forceFallback: false)
    if primary.0 != nil { return primary }
    let fallback = requestSingleAdapter(
      box: box, procs: procs, instance: instance, forceFallback: true)
    if fallback.0 != nil { return fallback }
    return (nil, fallback.1.isEmpty ? primary.1 : fallback.1)
  }

  private static func requestSingleAdapter(
    box: WebGPULibraryBox,
    procs: WebGPUNativeProcs,
    instance: InstanceHandle,
    forceFallback: Bool
  ) -> (AdapterHandle?, String) {
    let state = CallbackMutexBox(AdapterCallbackPayload())
    withExtendedLifetime(box) {
      let rawBox = unsafe Unmanaged.passRetained(state).toOpaque()
      var options = unsafe WGPURequestAdapterOptions(
        nextInChain: nil,
        featureLevel: WGPUFeatureLevel_Core,
        powerPreference: forceFallback
          ? WGPUPowerPreference_Undefined : WGPUPowerPreference_HighPerformance,
        forceFallbackAdapter: forceFallback ? wgpuTrue : wgpuFalse,
        backendType: WGPUBackendType_Undefined,
        compatibleSurface: nil
      )
      let callbackInfo = unsafe WGPURequestAdapterCallbackInfo(
        nextInChain: nil,
        mode: WGPUCallbackMode_AllowSpontaneous,
        callback: { status, adapter, message, userdata1, _ in
          guard let ptr = unsafe userdata1 else { return }
          let box = unsafe Unmanaged<CallbackMutexBox<AdapterCallbackPayload>>.fromOpaque(ptr)
            .takeRetainedValue()
          let handle = unsafe adapter.map { unsafe AdapterHandle($0) }
          let msg = unsafe WGPUStringBridge.toSwiftString(message)
          box.update {
            $0.status = status
            $0.adapter = handle
            $0.message = msg
            $0.done = true
          }
        },
        userdata1: rawBox,
        userdata2: nil
      )
      _ = unsafe procs.instanceRequestAdapter(instance.opaque, &options, callbackInfo)
      pollUntilDone(box: box, procs: procs, instance: instance, device: nil) {
        state.snapshot().done
      }
    }
    let snap = state.snapshot()
    guard snap.done else {
      return (nil, "requestAdapter callback did not complete")
    }
    if snap.status == WGPURequestAdapterStatus_Success, let adapter = snap.adapter {
      return (adapter, "")
    }
    if let staleAdapter = snap.adapter {
      withExtendedLifetime(box) { unsafe procs.adapterRelease(staleAdapter.opaque) }
    }
    return (nil, snap.message.isEmpty ? "status=\(snap.status.rawValue)" : snap.message)
  }

  private static func makeUncapturedErrorCallback(
    errorSink: DeviceErrorSink
  ) -> WGPUUncapturedErrorCallbackInfo {
    let sinkPtr = unsafe Unmanaged.passUnretained(errorSink).toOpaque()
    return unsafe WGPUUncapturedErrorCallbackInfo(
      nextInChain: nil,
      callback: { _, errorType, message, userdata1, _ in
        guard let ptr = unsafe userdata1 else { return }
        let sink = unsafe Unmanaged<DeviceErrorSink>.fromOpaque(ptr).takeUnretainedValue()
        let text = unsafe WGPUStringBridge.toSwiftString(message)
        sink.append("WGPU uncaptured error (\(errorType.rawValue)): \(text)")
      },
      userdata1: sinkPtr,
      userdata2: nil
    )
  }

  private static func requestDevice(
    box: WebGPULibraryBox,
    procs: WebGPUNativeProcs,
    instance: InstanceHandle,
    adapter: AdapterHandle,
    enableDualSource: Bool,
    errorSink: DeviceErrorSink
  ) -> (DeviceHandle?, String) {
    let state = CallbackMutexBox(DeviceCallbackPayload())
    var features: [WGPUFeatureName] = []
    if enableDualSource { features.append(WGPUFeatureName_DualSourceBlending) }

    withExtendedLifetime(box) {
      withExtendedLifetime(errorSink) {
        let rawBox = unsafe Unmanaged.passRetained(state).toOpaque()
        let callbackInfo = unsafe WGPURequestDeviceCallbackInfo(
          nextInChain: nil,
          mode: WGPUCallbackMode_AllowSpontaneous,
          callback: { status, device, message, userdata1, _ in
            guard let ptr = unsafe userdata1 else { return }
            let box = unsafe Unmanaged<CallbackMutexBox<DeviceCallbackPayload>>.fromOpaque(ptr)
              .takeRetainedValue()
            let handle = unsafe device.map { unsafe DeviceHandle($0) }
            let msg = unsafe WGPUStringBridge.toSwiftString(message)
            box.update {
              $0.status = status
              $0.device = handle
              $0.message = msg
              $0.done = true
            }
          },
          userdata1: rawBox,
          userdata2: nil
        )
        let uncapturedInfo = unsafe makeUncapturedErrorCallback(errorSink: errorSink)
        features.withUnsafeBufferPointer { featBuf in
          unsafe WGPUStringBridge.withStringView("serena.device") { devLabel in
            unsafe WGPUStringBridge.withStringView("serena.queue") { queueLabel in
              var desc = unsafe WGPUDeviceDescriptor(
                nextInChain: nil, label: devLabel, requiredFeatureCount: featBuf.count,
                requiredFeatures: featBuf.baseAddress, requiredLimits: nil,
                defaultQueue: WGPUQueueDescriptor(nextInChain: nil, label: queueLabel),
                deviceLostCallbackInfo: WGPUDeviceLostCallbackInfo(
                  nextInChain: nil, mode: WGPUCallbackMode_AllowSpontaneous,
                  callback: nil, userdata1: nil, userdata2: nil
                ),
                uncapturedErrorCallbackInfo: uncapturedInfo
              )
              _ = unsafe procs.adapterRequestDevice(adapter.opaque, &desc, callbackInfo)
            }
          }
        }
        pollUntilDone(box: box, procs: procs, instance: instance, device: nil) {
          state.snapshot().done
        }
      }
    }
    let snap = state.snapshot()
    guard snap.done else { return (nil, "requestDevice callback did not complete") }
    if snap.status == WGPURequestDeviceStatus_Success, let device = snap.device {
      return (device, "")
    }
    if let staleDevice = snap.device {
      withExtendedLifetime(box) {
        withExtendedLifetime(errorSink) { unsafe procs.deviceRelease(staleDevice.opaque) }
      }
    }
    return (nil, snap.message.isEmpty ? "status=\(snap.status.rawValue)" : snap.message)
  }

  internal static func queryAdapterInfo(
    box: WebGPULibraryBox,
    procs: WebGPUNativeProcs,
    adapter: AdapterHandle,
    fallback: String
  ) -> (name: String, isD3D12: Bool) {
    withExtendedLifetime(box) {
      var info = unsafe WGPUAdapterInfo()
      guard unsafe procs.adapterGetInfo(adapter.opaque, &info) == WGPUStatus_Success else {
        return (fallback, false)
      }
      defer { unsafe procs.adapterInfoFreeMembers(info) }
      let backend = unsafe info.backendType
      let isD3D12 = backend == WGPUBackendType_D3D12
      let deviceName = unsafe WGPUStringBridge.toSwiftString(info.device)
      let desc = unsafe WGPUStringBridge.toSwiftString(info.description)
      let backendLabel = Self.backendTypeName(backend)
      if !deviceName.isEmpty { return ("\(deviceName) (\(backendLabel))", isD3D12) }
      if !desc.isEmpty { return ("\(desc) (\(backendLabel))", isD3D12) }
      return ("\(fallback) (\(backendLabel))", isD3D12)
    }
  }

  private static func backendTypeName(_ backend: WGPUBackendType) -> String {
    switch backend {
    case WGPUBackendType_Metal: return "Metal"
    case WGPUBackendType_Vulkan: return "Vulkan"
    case WGPUBackendType_D3D12: return "D3D12"
    case WGPUBackendType_D3D11: return "D3D11"
    case WGPUBackendType_OpenGL: return "OpenGL"
    case WGPUBackendType_OpenGLES: return "OpenGLES"
    default: return "WebGPU"
    }
  }

  internal static func queryMaxTextureDimension2D(
    box: WebGPULibraryBox,
    procs: WebGPUNativeProcs,
    device: DeviceHandle,
    adapter: AdapterHandle
  ) -> Int {
    withExtendedLifetime(box) {
      var limits = unsafe WGPULimits()
      if unsafe procs.deviceGetLimits(device.opaque, &limits) == WGPUStatus_Success {
        let dim = unsafe limits.maxTextureDimension2D
        if dim > 0 && dim != UInt32.max { return Int(dim) }
      }
      var adapterLimits = unsafe WGPULimits()
      if unsafe procs.adapterGetLimits(adapter.opaque, &adapterLimits) == WGPUStatus_Success {
        let dim = unsafe adapterLimits.maxTextureDimension2D
        if dim > 0 && dim != UInt32.max { return Int(dim) }
      }
      return 8_192
    }
  }

  internal static func querySupportsTimestampQueries(
    box: WebGPULibraryBox,
    procs: WebGPUNativeProcs,
    adapter: AdapterHandle
  ) -> Bool {
    withExtendedLifetime(box) {
      unsafe procs.adapterHasFeature(adapter.opaque, WGPUFeatureName_TimestampQuery) != 0
    }
  }
}
