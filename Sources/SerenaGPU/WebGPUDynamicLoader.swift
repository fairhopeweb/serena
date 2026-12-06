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
    maxTextureDimension2D: Int = 8_192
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
    maxTextureDimension2D: 8_192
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

/// `@safe` ref-counted leaf owning a dynamically opened `dlopen` handle.
///
/// `WebGPUContext` retains this box and releases every WGPU object inside
/// `withExtendedLifetime(libraryBox)` before ARC invokes `deinit` and `dlclose`.
@safe
internal final class WebGPULibraryBox: @unchecked Sendable {
  let path: String
  private let handle: UnsafeMutableRawPointer?

  init(path: String, handle: UnsafeMutableRawPointer?) {
    self.path = path
    unsafe self.handle = unsafe handle
  }

  func loadSymbol(_ name: String) -> UnsafeMutableRawPointer? {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      return unsafe withExtendedLifetime(self) {
        guard let handle = unsafe self.handle else { return nil }
        return name.withCString { cName in
          unsafe dlsym(handle, cName)
        }
      }
    #else
      return nil
    #endif
  }

  deinit {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      if let handle = unsafe handle {
        _ = unsafe dlclose(handle)
      }
    #endif
  }
}

/// Owns a dynamically opened `webgpu.h` shared library handle and closes it on `deinit`.
@safe
public struct WebGPULoadedLibrary: ~Copyable {
  public let adapterInfo: WebGPUAdapterInfo
  public let procTable: WebGPUProcTable
  internal let libraryBox: WebGPULibraryBox
}

/// `@safe` dynamic `dlopen`/`dlsym` prober for `libwgpu_native` and `libwebgpu_dawn`.
///
/// Auto-discovers libraries from:
/// 1. `SERENA_WEBGPU_LIB` environment variable (file path or directory),
/// 2. explicit `searchPaths`,
/// 3. `.serena-deps/webgpu/lib/libwgpu_native.{dylib,so}` (checking cwd and up to 4 parents),
/// 4. standard system library paths.
@safe
public enum WebGPUDynamicLoader {
  /// Default shared library candidates in priority order.
  public static var defaultCandidates: [(kind: WebGPUBackendKind, libraryName: String)] {
    #if os(macOS)
      return [
        (.wgpuNative, "libwgpu_native.dylib"),
        (.dawn, "libwebgpu_dawn.dylib"),
      ]
    #elseif os(Linux) || os(Android)
      return [
        (.wgpuNative, "libwgpu_native.so"),
        (.dawn, "libwebgpu_dawn.so"),
      ]
    #elseif os(Windows)
      return [
        (.wgpuNative, "wgpu_native.dll"),
        (.dawn, "webgpu_dawn.dll"),
      ]
    #else
      return []
    #endif
  }

  /// Platform filename for `libwgpu_native`.
  public static var wgpuNativeLibraryName: String {
    #if os(macOS)
      return "libwgpu_native.dylib"
    #elseif os(Linux) || os(Android)
      return "libwgpu_native.so"
    #elseif os(Windows)
      return "wgpu_native.dll"
    #else
      return "libwgpu_native.so"
    #endif
  }

  /// Probes auto-discovered and explicit `searchPaths` and returns an owned library if found.
  public static func open(searchPaths: [String] = []) -> WebGPULoadedLibrary? {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      for candidate in buildCandidateList(searchPaths: searchPaths) {
        guard let handle = unsafe openRaw(candidate.path) else { continue }
        let box = unsafe WebGPULibraryBox(path: candidate.path, handle: handle)
        let table = inspectSymbols(box: box)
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
            maxTextureDimension2D: 8_192
          )
          return WebGPULoadedLibrary(adapterInfo: info, procTable: table, libraryBox: box)
        }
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

  internal static var isUnifiedMemoryHost: Bool {
    #if os(macOS) && arch(arm64)
      return true
    #else
      return false
    #endif
  }

  internal static func envString(_ name: String) -> String? {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      return name.withCString { cName in
        guard let ptr = unsafe getenv(cName) else { return nil }
        return unsafe String(cString: ptr)
      }
    #else
      return nil
    #endif
  }

  private static func currentWorkingDirectory() -> String? {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      var buffer = [CChar](repeating: 0, count: 4_096)
      return buffer.withUnsafeMutableBufferPointer { ptr in
        guard let base = ptr.baseAddress else { return nil }
        guard unsafe getcwd(base, ptr.count) != nil else { return nil }
        return unsafe String(cString: base)
      }
    #else
      return nil
    #endif
  }

  private static func buildCandidateList(
    searchPaths: [String]
  ) -> [(kind: WebGPUBackendKind, path: String)] {
    var list: [(kind: WebGPUBackendKind, path: String)] = []
    var seen: Set<String> = []

    func appendUnique(_ kind: WebGPUBackendKind, _ path: String) {
      if seen.insert(path).inserted {
        list.append((kind, path))
      }
    }

    if let envPath = envString("SERENA_WEBGPU_LIB"), !envPath.isEmpty {
      let inferredKind: WebGPUBackendKind = envPath.contains("dawn") ? .dawn : .wgpuNative
      appendUnique(inferredKind, envPath)
      let sep = envPath.hasSuffix("/") ? "" : "/"
      for entry in defaultCandidates {
        appendUnique(entry.kind, "\(envPath)\(sep)\(entry.libraryName)")
      }
    }

    for dir in searchPaths where !dir.isEmpty {
      if dir.hasSuffix(".dylib") || dir.hasSuffix(".so") || dir.hasSuffix(".dll") {
        let inferredKind: WebGPUBackendKind = dir.contains("dawn") ? .dawn : .wgpuNative
        appendUnique(inferredKind, dir)
      } else {
        let sep = dir.hasSuffix("/") ? "" : "/"
        for entry in defaultCandidates {
          appendUnique(entry.kind, "\(dir)\(sep)\(entry.libraryName)")
        }
      }
    }

    if let cwd = currentWorkingDirectory(), !cwd.isEmpty {
      let libName = wgpuNativeLibraryName
      var dir = cwd
      for level in 0...4 {
        let sep = dir.hasSuffix("/") ? "" : "/"
        appendUnique(.wgpuNative, "\(dir)\(sep).serena-deps/webgpu/lib/\(libName)")
        if level < 4 {
          guard let parent = parentDirectory(of: dir) else { break }
          dir = parent
        }
      }
    }

    for entry in defaultCandidates {
      appendUnique(entry.kind, entry.libraryName)
    }
    return list
  }

  private static func parentDirectory(of path: String) -> String? {
    var trimmed = path
    while trimmed.count > 1 && trimmed.hasSuffix("/") {
      trimmed.removeLast()
    }
    guard let slash = trimmed.lastIndex(of: "/") else { return nil }
    if slash == trimmed.startIndex {
      return trimmed == "/" ? nil : "/"
    }
    return String(trimmed[..<slash])
  }

  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    private static func openRaw(_ path: String) -> UnsafeMutableRawPointer? {
      path.withCString { cPath in
        unsafe dlopen(cPath, RTLD_NOW | RTLD_LOCAL)
      }
    }

    private static func inspectSymbols(box: WebGPULibraryBox) -> WebGPUProcTable {
      WebGPUProcTable(
        hasCreateInstance: unsafe box.loadSymbol("wgpuCreateInstance") != nil,
        hasInstanceRelease: unsafe box.loadSymbol("wgpuInstanceRelease") != nil,
        hasCreateShaderModule: unsafe box.loadSymbol("wgpuDeviceCreateShaderModule") != nil,
        hasCreateRenderPipeline: unsafe box.loadSymbol("wgpuDeviceCreateRenderPipeline") != nil,
        hasCreateBuffer: unsafe box.loadSymbol("wgpuDeviceCreateBuffer") != nil,
        hasQueueSubmit: unsafe box.loadSymbol("wgpuQueueSubmit") != nil
      )
    }
  #endif
}
