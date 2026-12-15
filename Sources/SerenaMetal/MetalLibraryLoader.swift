import SerenaRender

#if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
  internal import Metal
  #if canImport(Dispatch)
    private import Dispatch
  #endif
#endif

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

/// Precompiled `.metallib` discovery, FNV-1a-64 sidecar validation, entry-point verification, and
/// unified library resolution (with seamless runtime MSL fallback).
@safe
internal enum MetalLibraryLoader {
  internal static let requiredEntryPoints: [String] = [
    "uber_vs",
    "uber_fs",
    "uber_fs_lcd",
    "uber_fs_unit_clamp",
    "backdrop_blur_vs",
    "backdrop_blur_fs_down",
    "backdrop_blur_fs_up",
    "backdrop_composite_vs",
    "backdrop_composite_fs",
    "layer_blur_vs",
    "layer_blur_fs",
    "clear_color_vs",
    "clear_color_fs",
    "present_blit_vs",
    "present_blit_fs",
    "effect_vs",
    "effect_fs",
  ]

  internal static func resolveCandidateMetallibURLs(
    explicitPath: String?,
    environment: [String: String]? = nil,
    cacheDirectory: URL?,
    mslHashHex: String
  ) -> [(url: URL, requireSidecar: Bool)] {
    var candidates: [(url: URL, requireSidecar: Bool)] = []
    if let explicit = MetalBinaryArchiveCache.trimmedNonEmpty(explicitPath) {
      candidates.append((URL(fileURLWithPath: explicit), false))
      return candidates
    }
    if let envPath = MetalBinaryArchiveCache.trimmedEnvValue(
      "SERENA_METALLIB_PATH", in: environment
    ) {
      candidates.append((URL(fileURLWithPath: envPath), false))
    }
    let hashedName = "serena_unified-\(mslHashHex).metallib"
    if let cacheDirectory {
      candidates.append((cacheDirectory.appendingPathComponent(hashedName), false))
      candidates.append((cacheDirectory.appendingPathComponent("serena_unified.metallib"), true))
    }
    if let exeArg = CommandLine.arguments.first, !exeArg.isEmpty {
      let exeDir = URL(fileURLWithPath: exeArg).deletingLastPathComponent()
      candidates.append((exeDir.appendingPathComponent(hashedName), false))
      candidates.append((exeDir.appendingPathComponent("serena_unified.metallib"), true))
      let resourcesDir =
        exeDir
        .deletingLastPathComponent()
        .appendingPathComponent("Resources", isDirectory: true)
      candidates.append((resourcesDir.appendingPathComponent(hashedName), false))
      candidates.append((resourcesDir.appendingPathComponent("serena_unified.metallib"), true))
    }
    return candidates
  }

  internal static func parseHashSidecar(_ contents: String) -> String? {
    let lines = contents.split(whereSeparator: \.isNewline)
    for rawLine in lines {
      let line = MetalBinaryArchiveCache.trimmedNonEmpty(String(rawLine)) ?? ""
      if line.isEmpty || line.hasPrefix("#") { continue }
      if line.lowercased().hasPrefix("fnv1a64=") {
        let value = String(line.dropFirst("fnv1a64=".count))
        if let hex = validateHex16(value) { return hex }
      }
    }
    for rawLine in lines {
      let line = MetalBinaryArchiveCache.trimmedNonEmpty(String(rawLine)) ?? ""
      if line.isEmpty || line.hasPrefix("#") { continue }
      if let hex = validateHex16(line) { return hex }
    }
    return nil
  }

  internal static func sidecarMatches(metallibURL: URL, expectedHashHex: String) -> Bool? {
    let sidecarURL = URL(fileURLWithPath: metallibURL.path + ".sha")
    guard let data = try? Data(contentsOf: sidecarURL),
      let text = String(validating: data, as: UTF8.self)
    else {
      return nil
    }
    guard let parsed = parseHashSidecar(text) else { return false }
    return parsed == expectedHashHex.lowercased()
  }

  private static func validateHex16(_ raw: String) -> String? {
    guard let trimmed = MetalBinaryArchiveCache.trimmedNonEmpty(raw), trimmed.count == 16 else {
      return nil
    }
    var out = ""
    out.reserveCapacity(16)
    for byte in trimmed.utf8 {
      if byte >= 48 && byte <= 57 {
        out.append(Character(UnicodeScalar(byte)))
      } else if byte >= 65 && byte <= 70 {
        out.append(Character(UnicodeScalar(byte + 32)))
      } else if byte >= 97 && byte <= 102 {
        out.append(Character(UnicodeScalar(byte)))
      } else {
        return nil
      }
    }
    return out
  }

  #if SerenaMetal && canImport(Metal) && canImport(QuartzCore)
    internal static func resolveUnifiedLibrary(
      device: any MTLDevice,
      source: String,
      mslHash: UInt64,
      mslHashHex: String,
      metallibPath: String?,
      environment: [String: String]? = nil,
      cacheDirectory: URL?,
      bypassProcessCache: Bool
    ) throws(SerenaGPUError) -> (
      entry: MetalLibraryCache.Entry, source: MetalLibrarySource, loadMs: Double
    ) {
      let start = GPUClock.now()
      let hasExplicitMetallib = metallibPath != nil
      if !bypassProcessCache && !hasExplicitMetallib,
        let cached = MetalLibraryCache.shared.lookupCached(
          device: device, source: source, precomputedHash: mslHash
        )
      {
        return (cached, .processCache, GPUClock.elapsedMs(since: start))
      }

      let candidates = resolveCandidateMetallibURLs(
        explicitPath: metallibPath,
        environment: environment,
        cacheDirectory: cacheDirectory,
        mslHashHex: mslHashHex
      )
      if let precompiled = loadValidatedMetallib(
        device: device, candidates: candidates, expectedHashHex: mslHashHex
      ) {
        let resolved: MetalLibraryCache.Entry
        if !bypassProcessCache && !hasExplicitMetallib {
          resolved = MetalLibraryCache.shared.insertCached(
            device: device, source: source, precomputedHash: mslHash, library: precompiled
          )
        } else {
          resolved = precompiled
        }
        return (resolved, .precompiledMetallib, GPUClock.elapsedMs(since: start))
      }

      if bypassProcessCache {
        let compiled = try MetalLibraryCache.compileMSL(
          device: device, source: source, shaderName: "unifiedMSL"
        )
        return (compiled, .runtimeMSL, GPUClock.elapsedMs(since: start))
      }

      let result = try MetalLibraryCache.shared.libraryWithCacheStatus(
        device: device, source: source, shaderName: "unifiedMSL", precomputedHash: mslHash
      )
      return (
        result.entry,
        result.fromCache ? .processCache : .runtimeMSL,
        GPUClock.elapsedMs(since: start)
      )
    }

    internal static func loadValidatedMetallib(
      device: any MTLDevice,
      candidates: [(url: URL, requireSidecar: Bool)],
      expectedHashHex: String
    ) -> MetalLibraryCache.Entry? {
      let fm = FileManager.default
      for candidate in candidates {
        guard fm.fileExists(atPath: candidate.url.path) else { continue }
        let sidecarCheck = sidecarMatches(
          metallibURL: candidate.url, expectedHashHex: expectedHashHex
        )
        if let matches = sidecarCheck {
          guard matches else { continue }
        } else if candidate.requireSidecar {
          continue
        }
        // Hash and compile the same bytes even if another process replaces the file.
        guard let data = try? Data(contentsOf: candidate.url) else { continue }
        let bytes = unsafe data.withUnsafeBytes { unsafe DispatchData(bytes: $0) }
        guard let library = try? device.makeLibrary(data: bytes), hasRequiredEntryPoints(library)
        else { continue }
        let hash = MetalLibraryCacheKey.fnv1a64(bytes: data)
        let archiveID = "metallib-" + MetalBinaryArchiveCache.formatHex64(hash)
        return MetalLibraryCache.Entry(raw: library, archiveID: archiveID)
      }
      return nil
    }

    internal static func hasRequiredEntryPoints(_ library: any MTLLibrary) -> Bool {
      let available = Set(library.functionNames)
      for entry in requiredEntryPoints {
        if !available.contains(entry) { return false }
      }
      return true
    }
  #endif
}
