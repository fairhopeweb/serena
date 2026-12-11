internal import SerenaCore
import Synchronization

/// Telemetry describing lazy indexing, LRU memory usage, and negative-miss caching in
/// `SystemFontCatalog`.
public struct SystemFontCatalogStats: Sendable, Equatable {
  public var hasScannedDirectories: Bool = false
  public var indexedFaceCount: Int = 0
  public var cachedFaceCount: Int = 0
  public var cachedBytes: Int = 0
  public var faceCacheHits: Int = 0
  public var faceCacheMisses: Int = 0
  public var negativeMissCount: Int = 0
  public var evictions: Int = 0
  public var metadataFilesInspected: Int = 0
  public var fullFaceLoads: Int = 0
}

/// Process-shared, metadata-only lazy OS font catalog with bounded LRU face caching and
/// negative-miss memoization.
///
/// Performs zero disk I/O in `init()`, checks OS fast-path candidates (and Fontconfig on Linux)
/// before indexing directories via `SFNTParser.inspectCollectionMetadata`, and decodes full SFNT
/// outlines/cmaps only for the winning `(path, faceIndex)`.
public final class SystemFontCatalog: Sendable {
  internal struct FamilyQueryKey: Hashable, Sendable {
    let family: String
    let weight: FontWeight
    let style: FontStyle
  }

  internal struct FallbackQueryKey: Hashable, Sendable {
    let script: UnicodeScript
    let locale: String
    let weight: FontWeight
  }

  internal struct FallbackScalarKey: Hashable, Sendable {
    let scalar: UInt32
    let script: UnicodeScript
    let locale: String
    let weight: FontWeight
  }

  internal struct FaceSourceKey: Hashable, Sendable {
    let path: String
    let faceIndex: Int
  }

  internal struct IndexedFaceRecord: Sendable {
    let path: String
    let metadata: SFNTFontMetadata
    let normalizedFamily: String
    let collapsedFamily: String
    let normalizedTypographicFamily: String?
    let collapsedTypographicFamily: String?
    let normalizedPostScript: String?
  }

  internal struct State: Sendable {
    var hasScannedDirectories = false
    var indexedFaces: [IndexedFaceRecord] = []
    var facesBySource = LRUCache<FaceSourceKey, SFNTFontFace>()
    var familyQueryToSource: [FamilyQueryKey: FaceSourceKey] = [:]
    var fallbackQueryToSource: [FallbackQueryKey: FaceSourceKey] = [:]
    var fallbackScalarToSource: [FallbackScalarKey: FaceSourceKey] = [:]
    var negativeFamilyMisses: Set<FamilyQueryKey> = []
    var negativeFallbackMisses: Set<FallbackScalarKey> = []
    var stats = SystemFontCatalogStats()
  }

  public static let shared = SystemFontCatalog()
  package static let maxNegativeMissEntries: Int = 4_096
  package static let maxScalarMappingEntries: Int = 4_096

  private static var defaultUseFontconfig: Bool {
    #if canImport(Glibc) || canImport(Musl)
      return true
    #else
      return false
    #endif
  }

  internal let searchDirectories: [String]
  internal let useFontconfig: Bool
  internal let maxCachedFaces: Int
  internal let maxCachedBytes: Int
  internal let state = Mutex<State>(State())

  /// Creates a catalog searching standard OS font directories with zero startup I/O.
  public convenience init() {
    self.init(
      searchDirectories: POSIXFontDirectoryScanner.standardFontDirectories,
      useFontconfig: Self.defaultUseFontconfig,
      maxCachedFaces: 64,
      maxCachedBytes: 128 * 1_024 * 1_024
    )
  }

  /// Creates an isolated, testable catalog targeting `searchDirectories` with bounded LRU caps.
  public init(
    searchDirectories: [String],
    useFontconfig: Bool = false,
    maxCachedFaces: Int = 64,
    maxCachedBytes: Int = 128 * 1_024 * 1_024
  ) {
    self.searchDirectories = searchDirectories
    self.useFontconfig = useFontconfig
    self.maxCachedFaces = max(maxCachedFaces, 1)
    self.maxCachedBytes = max(maxCachedBytes, 1_024)
  }

  /// Snapshot of lazy indexing, cache usage, eviction, and I/O counters.
  public var stats: SystemFontCatalogStats {
    state.withLock { $0.stats }
  }

  // MARK: - Stage 1: O(1) In-Memory Cache Lookup (Zero Disk I/O)

  /// Returns an already-loaded face matching `(family, weight, style)` in `O(1)` without touching
  /// the filesystem.
  package func cachedFace(
    family: String,
    weight: FontWeight = .regular,
    style: FontStyle = .normal
  ) -> SFNTFontFace? {
    let norm = Self.normalizeFamilyName(family)
    guard !norm.isEmpty else { return nil }
    let key = FamilyQueryKey(family: norm, weight: weight, style: style)
    return state.withLock { s in
      guard let source = s.familyQueryToSource[key] else { return nil }
      return touchCachedFaceLocked(&s, source: source)
    }
  }

  /// Returns an already-loaded fallback face for `(script, locale, weight)` in `O(1)` without
  /// touching the filesystem.
  package func cachedFallbackFace(
    forScript script: UnicodeScript,
    locale: String? = nil,
    weight: FontWeight = .regular
  ) -> SFNTFontFace? {
    let key = FallbackQueryKey(
      script: script, locale: Self.normalizeLocale(locale), weight: weight
    )
    return state.withLock { s in
      guard let source = s.fallbackQueryToSource[key] else { return nil }
      return touchCachedFaceLocked(&s, source: source)
    }
  }

  /// Returns an already-loaded fallback face covering `scalar` in `O(1)` without disk I/O.
  package func cachedFallbackFace(
    forScalar scalar: Unicode.Scalar,
    script: UnicodeScript? = nil,
    locale: String? = nil,
    weight: FontWeight = .regular
  ) -> SFNTFontFace? {
    let resolvedScript = script ?? UnicodeScriptClassifier.classify(scalar)
    let normLocale = Self.normalizeLocale(locale)
    let scalarKey = FallbackScalarKey(
      scalar: scalar.value, script: resolvedScript, locale: normLocale, weight: weight
    )
    let scriptKey = FallbackQueryKey(
      script: resolvedScript, locale: normLocale, weight: weight
    )
    return state.withLock { s in
      if let source = s.fallbackScalarToSource[scalarKey],
        let face = touchCachedFaceLocked(&s, source: source),
        face.glyphID(for: scalar) != 0
      {
        return face
      }
      if let source = s.fallbackQueryToSource[scriptKey],
        let face = touchCachedFaceLocked(&s, source: source),
        face.glyphID(for: scalar) != 0
      {
        return face
      }
      return nil
    }
  }

  /// Returns `true` when `(family, weight, style)` was already resolved as missing.
  package func isKnownMissing(
    family: String,
    weight: FontWeight = .regular,
    style: FontStyle = .normal
  ) -> Bool {
    let norm = Self.normalizeFamilyName(family)
    guard !norm.isEmpty else { return true }
    let key = FamilyQueryKey(family: norm, weight: weight, style: style)
    return state.withLock { $0.negativeFamilyMisses.contains(key) }
  }

  /// Returns `true` when a fallback for `(scalar, script, locale, weight)` was already confirmed
  /// absent.
  package func isKnownMissingFallback(
    forScalar scalar: Unicode.Scalar,
    script: UnicodeScript? = nil,
    locale: String? = nil,
    weight: FontWeight = .regular
  ) -> Bool {
    let resolvedScript = script ?? UnicodeScriptClassifier.classify(scalar)
    let key = FallbackScalarKey(
      scalar: scalar.value,
      script: resolvedScript,
      locale: Self.normalizeLocale(locale),
      weight: weight
    )
    return state.withLock { $0.negativeFallbackMisses.contains(key) }
  }

  // MARK: - Stage 2: On-Demand Resolution & Loading

  /// Resolves, loads, and caches the best matching OS font face for `(family, weight, style)`.
  package func resolveAndLoad(
    family: String,
    weight: FontWeight = .regular,
    style: FontStyle = .normal
  ) -> SFNTFontFace? {
    let norm = Self.normalizeFamilyName(family)
    guard !norm.isEmpty else { return nil }
    let key = FamilyQueryKey(family: norm, weight: weight, style: style)

    if let fastResult = checkFamilyCacheOrNegativeMiss(key: key) {
      return fastResult.face
    }

    if let fcFace = resolveFamilyViaFontconfig(
      family: family, key: key, weight: weight, style: style
    ) {
      return fcFace
    }

    if let directFace = resolveFamilyViaFastPath(
      normalizedFamily: norm, key: key, weight: weight, style: style
    ) {
      return directFace
    }

    let indexed = ensureDirectoryIndexBuilt()
    let winner = Self.selectBestFamilyCandidate(
      from: indexed, normalizedFamily: norm, weight: weight, style: style
    )
    if let winner,
      let face = loadAndCacheFace(atPath: winner.path, faceIndex: winner.metadata.faceIndex)
    {
      recordFamilyBinding(
        key: key, source: FaceSourceKey(path: winner.path, faceIndex: winner.metadata.faceIndex)
      )
      return face
    }

    if recordFamilyNegativeMiss(key), winner != nil {
      SerenaLogging.logWarning(
        component: "text",
        "Failed to load the matched system font face; using fallback fonts"
      )
    }
    return nil
  }

  /// Resolves, loads, and caches a fallback face verified to map `scalar` (`glyphID(for:) != 0`),
  /// falling through subsequent candidates if an earlier face lacks the scalar.
  package func resolveAndLoadFallback(
    forScalar scalar: Unicode.Scalar,
    script: UnicodeScript? = nil,
    locale: String? = nil,
    weight: FontWeight = .regular
  ) -> SFNTFontFace? {
    let resolvedScript = script ?? UnicodeScriptClassifier.classify(scalar)
    let normLocale = Self.normalizeLocale(locale)
    let scalarKey = FallbackScalarKey(
      scalar: scalar.value, script: resolvedScript, locale: normLocale, weight: weight
    )
    let scriptKey = FallbackQueryKey(
      script: resolvedScript, locale: normLocale, weight: weight
    )

    if let fast = checkFallbackCacheOrNegativeMiss(
      scalar: scalar, scalarKey: scalarKey, scriptKey: scriptKey
    ) {
      return fast.face
    }

    var attempted = Set<FaceSourceKey>()
    if let fcFace = resolveFallbackViaFontconfig(
      scalar: scalar, locale: locale, scalarKey: scalarKey,
      scriptKey: scriptKey, attempted: &attempted
    ) {
      return fcFace
    }

    if let directFace = resolveFallbackViaFastPath(
      scalar: scalar, script: resolvedScript, locale: locale, weight: weight,
      scalarKey: scalarKey, scriptKey: scriptKey, attempted: &attempted
    ) {
      return directFace
    }

    let indexed = ensureDirectoryIndexBuilt()
    let candidates = Self.rankFallbackCandidates(
      from: indexed, script: resolvedScript, locale: locale, weight: weight
    )
    let maxProbes = 24
    var probes = 0
    for candidate in candidates where probes < maxProbes {
      let source = FaceSourceKey(path: candidate.path, faceIndex: candidate.metadata.faceIndex)
      guard attempted.insert(source).inserted else { continue }
      probes += 1
      if let face = loadFaceIfMapsScalar(
        atPath: candidate.path, faceIndex: candidate.metadata.faceIndex, scalar: scalar
      ) {
        recordFallbackBinding(scalarKey: scalarKey, scriptKey: scriptKey, source: source)
        return face
      }
    }

    recordFallbackNegativeMiss(scalarKey)
    return nil
  }

  /// Executes a queued `SystemFontLoadRequest` synchronously (intended for `@concurrent` callers).
  package func resolveAndLoad(_ request: SystemFontLoadRequest) -> SFNTFontFace? {
    switch request {
    case .family(let name, let weight, let style):
      return resolveAndLoad(family: name, weight: weight, style: style)
    case .scriptFallback(let scalarValue, let script, let locale, let weight):
      guard let scalar = Unicode.Scalar(scalarValue) else { return nil }
      return resolveAndLoadFallback(
        forScalar: scalar, script: script, locale: locale, weight: weight
      )
    }
  }
}
