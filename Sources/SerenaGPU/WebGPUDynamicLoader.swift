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

/// Active execution backend powering `SerenaGPUBackend`.
@frozen
public enum WebGPUBackendKind: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  /// Google Dawn (`libwebgpu_dawn`) dynamically loaded via `webgpu.h` C ABI.
  case dawn = 0
  /// `wgpu-native` (`libwgpu_native`) dynamically loaded via `webgpu.h` C ABI.
  case wgpuNative = 1
  /// Deterministic pure-Swift `SerenaRefBackend` software fallback on GPU-less hosts.
  case softwareReference = 2
}

/// Capabilities and identity reported for the active WebGPU or software fallback adapter.
public struct WebGPUAdapterInfo: Sendable, Equatable {
  public let backendKind: WebGPUBackendKind
  public let name: String
  public let libraryPath: String?
  public let supportsDualSourceBlending: Bool
  public let supportsUnifiedMemoryDirectWrite: Bool
  public let maxTextureDimension2D: Int

  public init(
    backendKind: WebGPUBackendKind,
    name: String,
    libraryPath: String? = nil,
    supportsDualSourceBlending: Bool = true,
    supportsUnifiedMemoryDirectWrite: Bool = false,
    maxTextureDimension2D: Int = 8192
  ) {
    self.backendKind = backendKind
    self.name = name
    self.libraryPath = libraryPath
    self.supportsDualSourceBlending = supportsDualSourceBlending
    self.supportsUnifiedMemoryDirectWrite = supportsUnifiedMemoryDirectWrite
    self.maxTextureDimension2D = maxTextureDimension2D
  }

  public static let softwareReference = Self(
    backendKind: .softwareReference,
    name: "SerenaRef Deterministic Software Adapter",
    libraryPath: nil,
    supportsDualSourceBlending: true,
    supportsUnifiedMemoryDirectWrite: true,
    maxTextureDimension2D: 8192
  )
}

/// Resolved `webgpu.h` C ABI function presence snapshot from a dynamically loaded library.
@frozen
public struct WebGPUProcTable: BitwiseCopyable, Sendable, Equatable {
  public let hasCreateInstance: Bool
  public let hasInstanceRelease: Bool
  public let hasCreateShaderModule: Bool
  public let hasCreateRenderPipeline: Bool
  public let hasCreateBuffer: Bool
  public let hasQueueSubmit: Bool

  public var isComplete: Bool {
    hasCreateInstance && hasInstanceRelease && hasCreateShaderModule
      && hasCreateRenderPipeline && hasCreateBuffer && hasQueueSubmit
  }

  public init(
    hasCreateInstance: Bool,
    hasInstanceRelease: Bool,
    hasCreateShaderModule: Bool,
    hasCreateRenderPipeline: Bool,
    hasCreateBuffer: Bool,
    hasQueueSubmit: Bool
  ) {
    self.hasCreateInstance = hasCreateInstance
    self.hasInstanceRelease = hasInstanceRelease
    self.hasCreateShaderModule = hasCreateShaderModule
    self.hasCreateRenderPipeline = hasCreateRenderPipeline
    self.hasCreateBuffer = hasCreateBuffer
    self.hasQueueSubmit = hasQueueSubmit
  }
}

/// Result of probing the host for a dynamically loadable `webgpu.h` shared library.
public struct WebGPUProbeResult: Sendable, Equatable {
  public let adapterInfo: WebGPUAdapterInfo
  public let procTable: WebGPUProcTable?
  public let probedCandidates: [String]

  public init(
    adapterInfo: WebGPUAdapterInfo,
    procTable: WebGPUProcTable?,
    probedCandidates: [String]
  ) {
    self.adapterInfo = adapterInfo
    self.procTable = procTable
    self.probedCandidates = probedCandidates
  }
}

/// Owns a dynamically opened `webgpu.h` shared library handle and closes it on `deinit`.
@safe
public struct WebGPULoadedLibrary: ~Copyable {
  public let adapterInfo: WebGPUAdapterInfo
  public let procTable: WebGPUProcTable
  private var handle: UnsafeMutableRawPointer?

  fileprivate init(
    adapterInfo: WebGPUAdapterInfo,
    procTable: WebGPUProcTable,
    handle: UnsafeMutableRawPointer?
  ) {
    self.adapterInfo = adapterInfo
    self.procTable = procTable
    unsafe self.handle = unsafe handle
  }

  deinit {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      if let handle = unsafe handle {
        _ = unsafe dlclose(handle)
      }
    #endif
  }
}

/// `@safe` dynamic `dlopen`/`dlsym` prober for `libwebgpu_dawn` and `libwgpu_native`.
///
/// Guarantees zero link-time dependency failures on GPU-less CI containers and headless hosts.
@safe
public enum WebGPUDynamicLoader {
  /// Default shared library candidates in priority order (Dawn first, then wgpu-native).
  public static var defaultCandidates: [(kind: WebGPUBackendKind, libraryName: String)] {
    #if os(macOS)
      return [
        (.dawn, "libwebgpu_dawn.dylib"),
        (.wgpuNative, "libwgpu_native.dylib"),
      ]
    #elseif os(Linux) || os(Android)
      return [
        (.dawn, "libwebgpu_dawn.so"),
        (.wgpuNative, "libwgpu_native.so"),
      ]
    #elseif os(Windows)
      return [
        (.dawn, "webgpu_dawn.dll"),
        (.wgpuNative, "wgpu_native.dll"),
      ]
    #else
      return []
    #endif
  }

  /// Probes `searchPaths` (plus standard library names) and returns an owned library if found.
  public static func open(searchPaths: [String] = []) -> WebGPULoadedLibrary? {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      for candidate in buildCandidateList(searchPaths: searchPaths) {
        guard let handle = unsafe openRaw(candidate.path) else { continue }
        let table = unsafe inspectSymbols(handle: handle)
        if table.isComplete {
          let name =
            candidate.kind == .dawn
            ? "Google Dawn WebGPU (Dynamic C ABI)"
            : "wgpu-native WebGPU (Dynamic C ABI)"
          let info = WebGPUAdapterInfo(
            backendKind: candidate.kind,
            name: name,
            libraryPath: candidate.path,
            supportsDualSourceBlending: true,
            supportsUnifiedMemoryDirectWrite: isUnifiedMemoryHost,
            maxTextureDimension2D: 8192
          )
          return unsafe WebGPULoadedLibrary(adapterInfo: info, procTable: table, handle: handle)
        }
        _ = unsafe dlclose(handle)
      }
      return nil
    #else
      return nil
    #endif
  }

  /// Probes the host without retaining a handle, returning `.softwareReference` if none found.
  public static func probe(searchPaths: [String] = []) -> WebGPUProbeResult {
    let candidates = buildCandidateList(searchPaths: searchPaths).map(\.path)
    if let loaded = open(searchPaths: searchPaths) {
      return WebGPUProbeResult(
        adapterInfo: loaded.adapterInfo,
        procTable: loaded.procTable,
        probedCandidates: candidates
      )
    }
    return WebGPUProbeResult(
      adapterInfo: .softwareReference,
      procTable: nil,
      probedCandidates: candidates
    )
  }

  private static var isUnifiedMemoryHost: Bool {
    #if os(macOS) && arch(arm64)
      return true
    #else
      return false
    #endif
  }

  private static func buildCandidateList(
    searchPaths: [String]
  ) -> [(kind: WebGPUBackendKind, path: String)] {
    var list: [(kind: WebGPUBackendKind, path: String)] = []
    for dir in searchPaths where !dir.isEmpty {
      let sep = dir.hasSuffix("/") ? "" : "/"
      for entry in defaultCandidates {
        list.append((entry.kind, "\(dir)\(sep)\(entry.libraryName)"))
      }
    }
    for entry in defaultCandidates {
      list.append((entry.kind, entry.libraryName))
    }
    return list
  }

  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    private static func openRaw(_ path: String) -> UnsafeMutableRawPointer? {
      path.withCString { cPath in
        unsafe dlopen(cPath, RTLD_NOW | RTLD_LOCAL)
      }
    }

    private static func hasSymbol(_ handle: UnsafeMutableRawPointer, named name: String) -> Bool {
      name.withCString { cName in
        unsafe dlsym(handle, cName) != nil
      }
    }

    private static func inspectSymbols(handle: UnsafeMutableRawPointer) -> WebGPUProcTable {
      WebGPUProcTable(
        hasCreateInstance: unsafe hasSymbol(handle, named: "wgpuCreateInstance"),
        hasInstanceRelease: unsafe hasSymbol(handle, named: "wgpuInstanceRelease"),
        hasCreateShaderModule: unsafe hasSymbol(handle, named: "wgpuDeviceCreateShaderModule"),
        hasCreateRenderPipeline: unsafe hasSymbol(handle, named: "wgpuDeviceCreateRenderPipeline"),
        hasCreateBuffer: unsafe hasSymbol(handle, named: "wgpuDeviceCreateBuffer"),
        hasQueueSubmit: unsafe hasSymbol(handle, named: "wgpuQueueSubmit")
      )
    }
  #endif
}
