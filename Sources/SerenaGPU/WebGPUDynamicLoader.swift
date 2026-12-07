#if canImport(CSerenaWGPUBridge)
  internal import CSerenaWGPUBridge
#endif

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#elseif os(Windows)
  private import WinSDK
#endif

/// Active execution backend powering `SerenaGPUBackend`.
@frozen
public enum WebGPUBackendKind: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  /// Google Dawn (`libwebgpu_dawn`) dynamically loaded via `webgpu.h` C ABI.
  case dawn = 0
  /// `wgpu-native` (statically bundled or dynamically loaded) via `webgpu.h` C ABI.
  case wgpuNative = 1
  /// Deterministic pure-Swift `SerenaRefBackend` software fallback on GPU-less hosts.
  case softwareReference = 2
  /// Native Apple Metal backend (zero wgpu-native / Naga overhead).
  case metalNative = 3
}

/// Capabilities and identity reported for the active WebGPU or software fallback adapter.
public struct WebGPUAdapterInfo: Sendable, Equatable {
  public let backendKind: WebGPUBackendKind
  public let name: String
  public let libraryPath: String?
  public let supportsDualSourceBlending: Bool
  public let supportsUnifiedMemoryDirectWrite: Bool
  public let maxTextureDimension2D: Int
  public let supportsTimestampQueries: Bool

  public init(
    backendKind: WebGPUBackendKind,
    name: String,
    libraryPath: String? = nil,
    supportsDualSourceBlending: Bool = true,
    supportsUnifiedMemoryDirectWrite: Bool = false,
    maxTextureDimension2D: Int = 8_192,
    supportsTimestampQueries: Bool = false
  ) {
    self.backendKind = backendKind
    self.name = name
    self.libraryPath = libraryPath
    self.supportsDualSourceBlending = supportsDualSourceBlending
    self.supportsUnifiedMemoryDirectWrite = supportsUnifiedMemoryDirectWrite
    self.maxTextureDimension2D = maxTextureDimension2D
    self.supportsTimestampQueries = supportsTimestampQueries
  }

  public static let softwareReference = Self(
    backendKind: .softwareReference,
    name: "SerenaRef Deterministic Software Adapter",
    libraryPath: nil,
    supportsDualSourceBlending: true,
    supportsUnifiedMemoryDirectWrite: true,
    maxTextureDimension2D: 8_192,
    supportsTimestampQueries: false
  )
}

/// Resolved `webgpu.h` C ABI function presence snapshot from a dynamically loaded library.
package struct WebGPUProcTable: BitwiseCopyable, Sendable, Equatable {
  package let hasCreateInstance: Bool
  package let hasInstanceRelease: Bool
  package let hasCreateShaderModule: Bool
  package let hasCreateRenderPipeline: Bool
  package let hasCreateBuffer: Bool
  package let hasQueueSubmit: Bool

  package var isComplete: Bool {
    hasCreateInstance && hasInstanceRelease && hasCreateShaderModule
      && hasCreateRenderPipeline && hasCreateBuffer && hasQueueSubmit
  }

  package init(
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
package struct WebGPUProbeResult: Sendable, Equatable {
  package let adapterInfo: WebGPUAdapterInfo
  package let procTable: WebGPUProcTable?
  package let probedCandidates: [String]

  package init(
    adapterInfo: WebGPUAdapterInfo,
    procTable: WebGPUProcTable?,
    probedCandidates: [String]
  ) {
    self.adapterInfo = adapterInfo
    self.procTable = procTable
    self.probedCandidates = probedCandidates
  }
}

/// `@safe` ref-counted leaf owning either a dynamically opened `dlopen` handle or a statically
/// linked bundled `wgpu-native` symbol provider.
///
/// `WebGPUContext` retains this box and releases every WGPU object inside
/// `withExtendedLifetime(libraryBox)` before ARC invokes `deinit` (and `dlclose` for dynamic
/// handles only).
@safe
internal final class WebGPULibraryBox: @unchecked Sendable {
  static let bundledLibrarySentinel = "<bundled:wgpu-native>"

  let path: String
  private let handle: UnsafeMutableRawPointer?
  private let isBundledStatic: Bool

  static var isBundledStaticAvailable: Bool {
    #if canImport(CSerenaWGPUBridge)
      return "wgpuCreateInstance".withCString { cName in
        unsafe serena_wgpu_bundled_symbol(cName) != nil
      }
    #else
      return false
    #endif
  }

  init(path: String, handle: UnsafeMutableRawPointer?) {
    self.path = path
    unsafe self.handle = unsafe handle
    self.isBundledStatic = false
  }

  init(bundledPath: String) {
    self.path = bundledPath
    unsafe self.handle = nil
    self.isBundledStatic = true
  }

  func loadSymbol(_ name: String) -> UnsafeMutableRawPointer? {
    guard !name.isEmpty && !name.utf8.contains(0) else { return nil }
    if isBundledStatic {
      #if canImport(CSerenaWGPUBridge)
        return name.withCString { cName in
          guard let ptr = unsafe serena_wgpu_bundled_symbol(cName) else { return nil }
          return unsafe UnsafeMutableRawPointer(mutating: ptr)
        }
      #else
        return nil
      #endif
    }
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
      if !isBundledStatic, let handle = unsafe handle {
        _ = unsafe dlclose(handle)
      }
    #endif
  }
}

/// Owns a resolved `webgpu.h` library provider (bundled static or dynamic `dlopen` handle).
@safe
package struct WebGPULoadedLibrary: ~Copyable {
  package let adapterInfo: WebGPUAdapterInfo
  package let procTable: WebGPUProcTable
  internal let libraryBox: WebGPULibraryBox
}

/// `@safe` WebGPU C ABI loader supporting statically bundled `wgpu-native` and dynamic
/// `dlopen`/`dlsym` discovery for `libwgpu_native` and `libwebgpu_dawn`.
///
/// Resolution order (when `includeDefaultCandidates == true`):
/// 1. Explicit `SERENA_WEBGPU_LIB` env override or caller-supplied `searchPaths` (`dlopen`),
/// 2. Statically linked bundled `wgpu-native` (`<bundled:wgpu-native>` via `CSerenaWGPUBridge`),
/// 3. Legacy `.serena-deps/webgpu/lib/libwgpu_native.{dylib,so}` (cwd and up to 4 parents) and
///    standard system library paths (`dlopen`),
/// 4. Safe fallback (`nil` / `.softwareReference`).
///
/// When `includeDefaultCandidates == false`, only explicit `searchPaths` are probed.
@safe
package enum WebGPUDynamicLoader {
  /// Sentinel `libraryPath` reported when resolving the statically linked bundled `wgpu-native`.
  package static let bundledLibrarySentinel = WebGPULibraryBox.bundledLibrarySentinel

  /// `true` when `CSerenaWGPUBridge` statically links `wgpu-native` into the current binary.
  package static var isBundledStaticAvailable: Bool {
    WebGPULibraryBox.isBundledStaticAvailable
  }

  /// Default shared library candidates in priority order.
  package static var defaultCandidates: [(kind: WebGPUBackendKind, libraryName: String)] {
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
  package static var wgpuNativeLibraryName: String {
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

  /// Resolves the first available WebGPU library and returns an owned handle if found.
  package static func open(
    searchPaths: [String] = [],
    includeDefaultCandidates: Bool = true
  ) -> WebGPULoadedLibrary? {
    var ignoredCandidates: [String] = []
    return openTrackingCandidates(
      searchPaths: searchPaths,
      includeDefaultCandidates: includeDefaultCandidates,
      probedCandidates: &ignoredCandidates
    )
  }

  /// Probes the host without retaining a handle, returning `.softwareReference` if none found.
  package static func probe(
    searchPaths: [String] = [],
    includeDefaultCandidates: Bool = true
  ) -> WebGPUProbeResult {
    var candidates: [String] = []
    if let loaded = openTrackingCandidates(
      searchPaths: searchPaths,
      includeDefaultCandidates: includeDefaultCandidates,
      probedCandidates: &candidates
    ) {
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

  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    internal static func envString(_ name: String) -> String? {
      name.withCString { cName in
        guard let ptr = unsafe getenv(cName) else { return nil }
        return unsafe String(cString: ptr)
      }
    }
  #elseif os(Windows)
    internal static func envString(_ name: String) -> String? {
      guard !name.isEmpty && !name.utf8.contains(0) else { return nil }
      return name.withCString(encodedAs: UTF16.self) { wideName in
        let required = unsafe GetEnvironmentVariableW(wideName, nil, 0)
        guard required > 0 else { return nil }
        var buffer = [WCHAR](repeating: 0, count: Int(required))
        let written = buffer.withUnsafeMutableBufferPointer { buf in
          guard let base = buf.baseAddress else { return DWORD(0) }
          return unsafe GetEnvironmentVariableW(wideName, base, DWORD(buf.count))
        }
        guard written < DWORD(buffer.count) else { return nil }
        if written == 0 && GetLastError() != 0 { return nil }
        return String(decoding: buffer[0..<Int(written)], as: UTF16.self)
      }
    }
  #else
    internal static func envString(_ name: String) -> String? {
      nil
    }
  #endif

  private static func openTrackingCandidates(
    searchPaths: [String],
    includeDefaultCandidates: Bool,
    probedCandidates: inout [String]
  ) -> WebGPULoadedLibrary? {
    var seen: Set<String> = []
    func recordCandidate(_ path: String) -> Bool {
      if seen.insert(path).inserted {
        probedCandidates.append(path)
        return true
      }
      return false
    }

    // Tier 1: Explicit SERENA_WEBGPU_LIB override (when includeDefaultCandidates) or searchPaths.
    let explicit = buildExplicitCandidates(
      searchPaths: searchPaths,
      envOverride: includeDefaultCandidates ? envString("SERENA_WEBGPU_LIB") : nil
    )
    if let loaded = openFirstDynamic(candidates: explicit, recordCandidate: recordCandidate) {
      return loaded
    }

    guard includeDefaultCandidates else {
      return nil
    }

    // Tier 2: Statically linked bundled wgpu-native (CSerenaWGPUBridge).
    if WebGPULibraryBox.isBundledStaticAvailable {
      _ = recordCandidate(WebGPULibraryBox.bundledLibrarySentinel)
      if let bundled = openBundledStatic() {
        return bundled
      }
    }

    // Tier 3: Legacy .serena-deps/webgpu/lib/ + standard system shared library search.
    let defaults = buildDefaultDynamicCandidates()
    return openFirstDynamic(candidates: defaults, recordCandidate: recordCandidate)
  }

  private static func openBundledStatic() -> WebGPULoadedLibrary? {
    let box = WebGPULibraryBox(bundledPath: WebGPULibraryBox.bundledLibrarySentinel)
    let table = inspectSymbols(box: box)
    guard table.isComplete else { return nil }
    let info = WebGPUAdapterInfo(
      backendKind: .wgpuNative,
      name: "wgpu-native WebGPU (Bundled Static C ABI)",
      libraryPath: WebGPULibraryBox.bundledLibrarySentinel,
      supportsDualSourceBlending: true,
      supportsUnifiedMemoryDirectWrite: isUnifiedMemoryHost,
      maxTextureDimension2D: 8_192
    )
    return WebGPULoadedLibrary(adapterInfo: info, procTable: table, libraryBox: box)
  }

  private static func openFirstDynamic(
    candidates: [(kind: WebGPUBackendKind, path: String)],
    recordCandidate: (String) -> Bool
  ) -> WebGPULoadedLibrary? {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      for candidate in candidates {
        guard recordCandidate(candidate.path) else { continue }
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
      for candidate in candidates {
        _ = recordCandidate(candidate.path)
      }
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

  private static func isLibraryFilename(_ path: String) -> Bool {
    let filename = path.split(separator: "/", omittingEmptySubsequences: false).last ?? ""
    return filename.hasSuffix(".dylib") || filename.hasSuffix(".so") || filename.contains(".so.")
      || filename.hasSuffix(".dll")
  }

  internal static func buildExplicitCandidates(
    searchPaths: [String],
    envOverride: String?
  ) -> [(kind: WebGPUBackendKind, path: String)] {
    var list: [(kind: WebGPUBackendKind, path: String)] = []
    var seen: Set<String> = []

    func appendUnique(_ kind: WebGPUBackendKind, _ path: String) {
      if seen.insert(path).inserted {
        list.append((kind, path))
      }
    }

    if let envPath = envOverride, !envPath.isEmpty {
      let inferredKind: WebGPUBackendKind = envPath.contains("dawn") ? .dawn : .wgpuNative
      appendUnique(inferredKind, envPath)
      if !isLibraryFilename(envPath) {
        let sep = envPath.hasSuffix("/") ? "" : "/"
        for entry in defaultCandidates {
          appendUnique(entry.kind, "\(envPath)\(sep)\(entry.libraryName)")
        }
      }
    }

    for dir in searchPaths where !dir.isEmpty {
      if isLibraryFilename(dir) {
        let inferredKind: WebGPUBackendKind = dir.contains("dawn") ? .dawn : .wgpuNative
        appendUnique(inferredKind, dir)
      } else {
        let sep = dir.hasSuffix("/") ? "" : "/"
        for entry in defaultCandidates {
          appendUnique(entry.kind, "\(dir)\(sep)\(entry.libraryName)")
        }
      }
    }
    return list
  }

  private static func buildDefaultDynamicCandidates() -> [(kind: WebGPUBackendKind, path: String)] {
    var list: [(kind: WebGPUBackendKind, path: String)] = []
    var seen: Set<String> = []

    func appendUnique(_ kind: WebGPUBackendKind, _ path: String) {
      if seen.insert(path).inserted {
        list.append((kind, path))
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

  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    private static func openRaw(_ path: String) -> UnsafeMutableRawPointer? {
      guard !path.isEmpty && !path.utf8.contains(0) else { return nil }
      return path.withCString { cPath in
        unsafe dlopen(cPath, RTLD_NOW | RTLD_LOCAL)
      }
    }
  #endif
}
