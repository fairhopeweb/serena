internal import SerenaCore
package import SerenaRender

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

#if BundledWGPU && !SERENA_HAS_BUNDLED_WGPU && (os(macOS) || os(Linux) || os(Windows))
  #error(
    "BundledWGPU requires native downloads and SERENA_BUNDLED_WGPU=1 on macOS."
  )
#endif

#if canImport(CSerenaWGPUBridge)
  internal import CSerenaWGPUBridge
#endif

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

/// `@safe` ref-counted leaf owning either a `SerenaCore.DynamicLibrary` handle or a statically
/// linked bundled `wgpu-native` symbol provider.
///
/// `WebGPUContext` retains this box and releases every WGPU object inside
/// `withExtendedLifetime(libraryBox)` before ARC invokes `deinit`.
@safe
internal final class WebGPULibraryBox: Sendable {
  static let bundledLibrarySentinel = "<bundled:wgpu-native>"

  let path: String
  private let isBundledStatic: Bool
  private let library: DynamicLibrary?

  static var isBundledStaticAvailable: Bool {
    #if canImport(CSerenaWGPUBridge)
      return "wgpuCreateInstance".withCString { cName in
        unsafe serena_wgpu_bundled_symbol(cName) != nil
      }
    #else
      return false
    #endif
  }

  init(bundledPath: String) {
    self.path = bundledPath
    self.isBundledStatic = true
    self.library = nil
  }

  private init(library: DynamicLibrary) {
    self.path = library.path
    self.isBundledStatic = false
    self.library = library
  }

  static func openDynamic(_ path: String) -> WebGPULibraryBox? {
    guard let lib = DynamicLibrary(path: path) else { return nil }
    return WebGPULibraryBox(library: lib)
  }

  @unsafe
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
    return unsafe library?.symbolPointer(named: name)
  }
}

/// Owns a resolved `webgpu.h` library provider (bundled static or dynamic handle).
@safe
package struct WebGPULoadedLibrary: ~Copyable {
  package let adapterInfo: WebGPUAdapterInfo
  package let procTable: WebGPUProcTable
  internal let libraryBox: WebGPULibraryBox
}

/// `@safe` WebGPU C ABI loader supporting statically bundled `wgpu-native` and dynamic
/// `dlopen`/`LoadLibraryW` discovery for `libwgpu_native` and `libwebgpu_dawn`.
///
/// Resolution order (when `includeDefaultCandidates == true`):
/// 1. Explicit `SERENA_WEBGPU_LIB` env override or caller-supplied `searchPaths`,
/// 2. Statically linked bundled `wgpu-native` (`<bundled:wgpu-native>` via `CSerenaWGPUBridge`),
/// 3. Workspace `.serena-deps/webgpu/lib/` (cwd and up to 4 parents) and standard system paths,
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
      envOverride: includeDefaultCandidates
        ? SerenaConfiguration.environmentVariable("SERENA_WEBGPU_LIB")
        : nil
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

    // Tier 3: Workspace .serena-deps/webgpu/lib/ + standard system shared library search.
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
    for candidate in candidates {
      guard recordCandidate(candidate.path) else { continue }
      guard let box = WebGPULibraryBox.openDynamic(candidate.path) else { continue }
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
  }

  private static func currentWorkingDirectory() -> String? {
    let cwd = FileManager.default.currentDirectoryPath
    return cwd.isEmpty ? nil : cwd
  }

  private static func isLibraryFilename(_ path: String) -> Bool {
    let filename = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last ?? ""
    let lowered = String(filename).lowercasedASCII()
    return lowered.hasSuffix(".dylib") || lowered.hasSuffix(".so") || lowered.contains(".so.")
      || lowered.hasSuffix(".dll")
  }

  private static func joinPath(_ dir: String, _ suffix: String) -> String {
    if dir.hasSuffix("/") || dir.hasSuffix("\\") {
      return "\(dir)\(suffix)"
    }
    let sep = dir.contains("\\") ? "\\" : "/"
    return "\(dir)\(sep)\(suffix)"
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
        for entry in defaultCandidates {
          appendUnique(entry.kind, joinPath(envPath, entry.libraryName))
        }
      }
    }

    for dir in searchPaths where !dir.isEmpty {
      if isLibraryFilename(dir) {
        let inferredKind: WebGPUBackendKind = dir.contains("dawn") ? .dawn : .wgpuNative
        appendUnique(inferredKind, dir)
      } else {
        for entry in defaultCandidates {
          appendUnique(entry.kind, joinPath(dir, entry.libraryName))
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
        appendUnique(.wgpuNative, joinPath(dir, ".serena-deps/webgpu/lib/\(libName)"))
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
    while trimmed.count > 1 && (trimmed.hasSuffix("/") || trimmed.hasSuffix("\\")) {
      if trimmed.count == 3 && trimmed[trimmed.index(after: trimmed.startIndex)] == ":" {
        return nil
      }
      trimmed.removeLast()
    }
    guard let sep = trimmed.lastIndex(where: { $0 == "/" || $0 == "\\" }) else { return nil }
    if sep == trimmed.startIndex {
      return trimmed == "/" ? nil : "/"
    }
    let parent = String(trimmed[..<sep])
    if parent.count == 2 && parent.hasSuffix(":") {
      return "\(parent)\\"
    }
    return parent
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
}
