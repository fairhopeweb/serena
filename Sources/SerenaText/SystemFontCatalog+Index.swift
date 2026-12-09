import Synchronization

/// Fast-path lookup, lazy metadata indexing, and bounded LRU cache internals for
/// `SystemFontCatalog`.
extension SystemFontCatalog {
  internal struct CacheLookupResult: Sendable {
    let face: SFNTFontFace?
  }

  internal func checkFamilyCacheOrNegativeMiss(key: FamilyQueryKey) -> CacheLookupResult? {
    state.withLock { s in
      if s.negativeFamilyMisses.contains(key) {
        return CacheLookupResult(face: nil)
      }
      if let source = s.familyQueryToSource[key],
        let face = touchCachedFaceLocked(&s, source: source)
      {
        s.stats.faceCacheHits += 1
        return CacheLookupResult(face: face)
      }
      s.stats.faceCacheMisses += 1
      return nil
    }
  }

  internal func checkFallbackCacheOrNegativeMiss(
    scalar: Unicode.Scalar,
    scalarKey: FallbackScalarKey,
    scriptKey: FallbackQueryKey
  ) -> CacheLookupResult? {
    state.withLock { s in
      if s.negativeFallbackMisses.contains(scalarKey) {
        return CacheLookupResult(face: nil)
      }
      if let source = s.fallbackScalarToSource[scalarKey],
        let face = touchCachedFaceLocked(&s, source: source),
        face.glyphID(for: scalar) != 0
      {
        s.stats.faceCacheHits += 1
        return CacheLookupResult(face: face)
      }
      if let source = s.fallbackQueryToSource[scriptKey],
        let face = touchCachedFaceLocked(&s, source: source),
        face.glyphID(for: scalar) != 0
      {
        s.fallbackScalarToSource[scalarKey] = source
        s.stats.faceCacheHits += 1
        return CacheLookupResult(face: face)
      }
      s.stats.faceCacheMisses += 1
      return nil
    }
  }

  internal func resolveFamilyViaFontconfig(
    family: String,
    key: FamilyQueryKey,
    weight: FontWeight,
    style: FontStyle
  ) -> SFNTFontFace? {
    guard useFontconfig,
      let match = FontconfigDynamicLoader.shared.resolveFontMatch(
        family: family, weight: weight, italic: style != .normal
      ),
      POSIXFontDirectoryScanner.isReadableRegularFile(at: match.path),
      let face = loadAndCacheFace(atPath: match.path, faceIndex: match.faceIndex)
    else {
      return nil
    }
    recordFamilyBinding(
      key: key, source: FaceSourceKey(path: match.path, faceIndex: match.faceIndex)
    )
    return face
  }

  internal func resolveFamilyViaFastPath(
    normalizedFamily: String,
    key: FamilyQueryKey,
    weight: FontWeight,
    style: FontStyle
  ) -> SFNTFontFace? {
    let filenames = SystemFontFastPaths.familyCandidates(
      forNormalizedFamily: normalizedFamily, weight: weight, style: style
    )
    guard !filenames.isEmpty else { return nil }
    for filename in filenames {
      for dir in searchDirectories {
        let candidatePath = POSIXFontDirectoryScanner.joinPath(dir, filename)
        guard POSIXFontDirectoryScanner.isReadableRegularFile(at: candidatePath) else { continue }
        let faceIdx = pickBestFaceIndexInFile(
          atPath: candidatePath, weight: weight, style: style, locale: nil
        )
        if let face = loadAndCacheFace(atPath: candidatePath, faceIndex: faceIdx) {
          recordFamilyBinding(
            key: key, source: FaceSourceKey(path: candidatePath, faceIndex: faceIdx)
          )
          return face
        }
      }
    }
    return nil
  }

  internal func resolveFallbackViaFontconfig(
    scalar: Unicode.Scalar,
    locale: String?,
    scalarKey: FallbackScalarKey,
    scriptKey: FallbackQueryKey,
    attempted: inout Set<FaceSourceKey>
  ) -> SFNTFontFace? {
    guard useFontconfig,
      let match = FontconfigDynamicLoader.shared.resolveFallbackMatch(
        forScalar: scalar.value, locale: locale
      ),
      POSIXFontDirectoryScanner.isReadableRegularFile(at: match.path)
    else {
      return nil
    }
    let source = FaceSourceKey(path: match.path, faceIndex: match.faceIndex)
    attempted.insert(source)
    guard
      let face = loadFaceIfMapsScalar(
        atPath: match.path, faceIndex: match.faceIndex, scalar: scalar
      )
    else {
      return nil
    }
    recordFallbackBinding(scalarKey: scalarKey, scriptKey: scriptKey, source: source)
    return face
  }

  internal func resolveFallbackViaFastPath(
    scalar: Unicode.Scalar,
    script: FontScript,
    locale: String?,
    weight: FontWeight,
    scalarKey: FallbackScalarKey,
    scriptKey: FallbackQueryKey,
    attempted: inout Set<FaceSourceKey>
  ) -> SFNTFontFace? {
    let filenames = SystemFontFastPaths.scriptFallbackCandidates(for: script, locale: locale)
    guard !filenames.isEmpty else { return nil }
    for filename in filenames {
      for dir in searchDirectories {
        let candidatePath = POSIXFontDirectoryScanner.joinPath(dir, filename)
        guard POSIXFontDirectoryScanner.isReadableRegularFile(at: candidatePath) else { continue }
        let orderedIndices = orderedFaceIndicesInFile(
          atPath: candidatePath, weight: weight, locale: locale
        )
        for faceIdx in orderedIndices {
          let source = FaceSourceKey(path: candidatePath, faceIndex: faceIdx)
          guard attempted.insert(source).inserted else { continue }
          if let face = loadFaceIfMapsScalar(
            atPath: candidatePath, faceIndex: faceIdx, scalar: scalar
          ) {
            recordFallbackBinding(scalarKey: scalarKey, scriptKey: scriptKey, source: source)
            return face
          }
        }
      }
    }
    return nil
  }

  internal func ensureDirectoryIndexBuilt() -> [IndexedFaceRecord] {
    if let existing: [IndexedFaceRecord] = state.withLock({ s in
      s.hasScannedDirectories ? s.indexedFaces : nil
    }) {
      return existing
    }

    let files = POSIXFontDirectoryScanner.scanFontFiles(
      in: searchDirectories, limit: 2_048, maxDepth: 4, maxEntries: 8_192
    )
    var built: [IndexedFaceRecord] = []
    built.reserveCapacity(files.count)
    var inspectedFiles = 0
    for path in files {
      inspectedFiles += 1
      guard let faces = try? FontDiscovery.inspectMetadata(atPath: path) else { continue }
      for meta in faces {
        let normFam = Self.normalizeFamilyName(meta.familyName)
        let normTypo = meta.typographicFamilyName.map(Self.normalizeFamilyName)
        let normPS = meta.postScriptName.map(Self.normalizeFamilyName)
        built.append(
          IndexedFaceRecord(
            path: path,
            metadata: meta,
            normalizedFamily: normFam,
            collapsedFamily: Self.collapseToken(normFam),
            normalizedTypographicFamily: normTypo,
            collapsedTypographicFamily: normTypo.map(Self.collapseToken),
            normalizedPostScript: normPS
          )
        )
      }
    }

    return state.withLock { s in
      if s.hasScannedDirectories {
        return s.indexedFaces
      }
      s.hasScannedDirectories = true
      s.indexedFaces = built
      s.stats.hasScannedDirectories = true
      s.stats.indexedFaceCount = built.count
      s.stats.metadataFilesInspected += inspectedFiles
      return built
    }
  }
}

extension SystemFontCatalog {
  // MARK: - Bounded LRU Face Cache & Negative-Miss Bookkeeping

  internal func loadAndCacheFace(atPath path: String, faceIndex: Int) -> SFNTFontFace? {
    let source = FaceSourceKey(path: path, faceIndex: faceIndex)
    if let existing = state.withLock({ touchCachedFaceLocked(&$0, source: source) }) {
      return existing
    }
    guard let parsed = try? FontDiscovery.loadFace(atPath: path, faceIndex: faceIndex) else {
      return nil
    }
    insertCachedFace(parsed, for: source)
    return parsed
  }

  internal func loadFaceIfMapsScalar(
    atPath path: String,
    faceIndex: Int,
    scalar: Unicode.Scalar
  ) -> SFNTFontFace? {
    let source = FaceSourceKey(path: path, faceIndex: faceIndex)
    if let existing = state.withLock({ touchCachedFaceLocked(&$0, source: source) }) {
      return existing.glyphID(for: scalar) != 0 ? existing : nil
    }
    guard let parsed = try? FontDiscovery.loadFace(atPath: path, faceIndex: faceIndex) else {
      return nil
    }
    state.withLock { $0.stats.fullFaceLoads += 1 }
    guard parsed.glyphID(for: scalar) != 0 else {
      return nil
    }
    insertCachedFace(parsed, for: source, countLoad: false)
    return parsed
  }

  private func insertCachedFace(
    _ face: SFNTFontFace,
    for source: FaceSourceKey,
    countLoad: Bool = true
  ) {
    let bytes = face.estimatedByteSize
    state.withLock { s in
      if countLoad {
        s.stats.fullFaceLoads += 1
      }
      guard bytes <= maxCachedBytes else {
        return
      }
      s.tick &+= 1
      if let previous = s.facesBySource[source] {
        s.stats.cachedBytes -= previous.byteSize
      }
      s.facesBySource[source] = CachedFaceEntry(
        key: source, face: face, byteSize: bytes, lastAccessTick: s.tick
      )
      s.stats.cachedBytes += bytes
      evictIfNeededLocked(&s, preserving: source)
      s.stats.cachedFaceCount = s.facesBySource.count
    }
  }

  private func evictIfNeededLocked(_ s: inout State, preserving newest: FaceSourceKey) {
    while s.facesBySource.count > maxCachedFaces || s.stats.cachedBytes > maxCachedBytes {
      var victimKey: FaceSourceKey?
      var oldestTick = UInt64.max
      for (key, entry) in s.facesBySource where key != newest {
        if entry.lastAccessTick < oldestTick {
          oldestTick = entry.lastAccessTick
          victimKey = key
        }
      }
      guard let victim = victimKey, let removed = s.facesBySource.removeValue(forKey: victim) else {
        break
      }
      s.stats.cachedBytes = max(s.stats.cachedBytes - removed.byteSize, 0)
      s.stats.evictions += 1
      s.familyQueryToSource = s.familyQueryToSource.filter { $0.value != victim }
      s.fallbackQueryToSource = s.fallbackQueryToSource.filter { $0.value != victim }
      s.fallbackScalarToSource = s.fallbackScalarToSource.filter { $0.value != victim }
    }
  }

  internal func touchCachedFaceLocked(
    _ s: inout State,
    source: FaceSourceKey
  ) -> SFNTFontFace? {
    guard var entry = s.facesBySource[source] else { return nil }
    s.tick &+= 1
    entry.lastAccessTick = s.tick
    s.facesBySource[source] = entry
    return entry.face
  }

  internal func recordFamilyBinding(key: FamilyQueryKey, source: FaceSourceKey) {
    state.withLock { s in
      s.negativeFamilyMisses.remove(key)
      s.stats.negativeMissCount = s.negativeFamilyMisses.count + s.negativeFallbackMisses.count
      guard s.facesBySource[source] != nil else { return }
      Self.pruneDictionaryIfNeeded(&s.familyQueryToSource, limit: Self.maxScalarMappingEntries)
      s.familyQueryToSource[key] = source
    }
  }

  internal func recordFallbackBinding(
    scalarKey: FallbackScalarKey,
    scriptKey: FallbackQueryKey,
    source: FaceSourceKey
  ) {
    state.withLock { s in
      s.negativeFallbackMisses.remove(scalarKey)
      s.stats.negativeMissCount = s.negativeFamilyMisses.count + s.negativeFallbackMisses.count
      guard s.facesBySource[source] != nil else { return }
      Self.pruneDictionaryIfNeeded(&s.fallbackScalarToSource, limit: Self.maxScalarMappingEntries)
      s.fallbackScalarToSource[scalarKey] = source
      if s.fallbackQueryToSource[scriptKey] == nil {
        Self.pruneDictionaryIfNeeded(&s.fallbackQueryToSource, limit: Self.maxScalarMappingEntries)
        s.fallbackQueryToSource[scriptKey] = source
      }
    }
  }

  internal func recordFamilyNegativeMiss(_ key: FamilyQueryKey) {
    state.withLock { s in
      if !s.negativeFamilyMisses.contains(key) {
        Self.pruneNegativeMissesIfNeededLocked(&s)
        s.negativeFamilyMisses.insert(key)
      }
      s.stats.negativeMissCount = s.negativeFamilyMisses.count + s.negativeFallbackMisses.count
    }
  }

  internal func recordFallbackNegativeMiss(_ key: FallbackScalarKey) {
    state.withLock { s in
      if !s.negativeFallbackMisses.contains(key) {
        Self.pruneNegativeMissesIfNeededLocked(&s)
        s.negativeFallbackMisses.insert(key)
      }
      s.stats.negativeMissCount = s.negativeFamilyMisses.count + s.negativeFallbackMisses.count
    }
  }

  private static func pruneNegativeMissesIfNeededLocked(_ s: inout State) {
    let total = s.negativeFamilyMisses.count + s.negativeFallbackMisses.count
    guard total >= maxNegativeMissEntries else { return }
    if s.negativeFamilyMisses.count >= s.negativeFallbackMisses.count {
      let drop = max(1, s.negativeFamilyMisses.count / 4)
      for key in s.negativeFamilyMisses.prefix(drop) {
        s.negativeFamilyMisses.remove(key)
      }
    } else {
      let drop = max(1, s.negativeFallbackMisses.count / 4)
      for key in s.negativeFallbackMisses.prefix(drop) {
        s.negativeFallbackMisses.remove(key)
      }
    }
  }

  private static func pruneDictionaryIfNeeded<K: Hashable, V>(
    _ dict: inout [K: V],
    limit: Int
  ) {
    guard dict.count >= limit else { return }
    let drop = max(1, dict.count / 4)
    for key in dict.keys.prefix(drop) {
      dict.removeValue(forKey: key)
    }
  }

  internal func pickBestFaceIndexInFile(
    atPath path: String,
    weight: FontWeight,
    style: FontStyle,
    locale: String?
  ) -> Int {
    guard let metas = try? FontDiscovery.inspectMetadata(atPath: path), !metas.isEmpty else {
      return 0
    }
    state.withLock { $0.stats.metadataFilesInspected += 1 }
    if metas.count == 1 { return metas[0].faceIndex }
    let cjkTokens = locale.map { SystemFontFastPaths.preferredCJKTokens(for: $0) } ?? []
    var bestIdx = metas[0].faceIndex
    var bestScore = Int.max
    for meta in metas {
      let score =
        Self.weightStylePenalty(meta: meta, weight: weight, style: style)
        + Self.localeAffinityPenalty(meta: meta, tokens: cjkTokens)
      if score < bestScore {
        bestScore = score
        bestIdx = meta.faceIndex
      }
    }
    return bestIdx
  }

  internal func orderedFaceIndicesInFile(
    atPath path: String,
    weight: FontWeight,
    locale: String?
  ) -> [Int] {
    guard let metas = try? FontDiscovery.inspectMetadata(atPath: path), !metas.isEmpty else {
      return [0]
    }
    state.withLock { $0.stats.metadataFilesInspected += 1 }
    if metas.count == 1 { return [metas[0].faceIndex] }
    let cjkTokens = SystemFontFastPaths.preferredCJKTokens(for: locale)
    let scored = metas.map { meta in
      (
        index: meta.faceIndex,
        score: Self.weightStylePenalty(meta: meta, weight: weight, style: .normal)
          + Self.localeAffinityPenalty(meta: meta, tokens: cjkTokens)
      )
    }
    return scored.sorted { $0.score < $1.score }.map(\.index)
  }
}
