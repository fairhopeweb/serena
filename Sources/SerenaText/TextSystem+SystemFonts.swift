/// Controls how `TextSystem` resolves missing explicit OS font families and script/emoji fallbacks.
@frozen
public enum FontResolutionPolicy: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  /// Hermetic mode: never queries `SystemFontCatalog` or touches OS font directories.
  case bundledOnly = 0
  /// Resolves and parses missing families and script/emoji fallbacks synchronously on first miss.
  case synchronous = 1
  /// Checks `SystemFontCatalog`'s in-memory cache synchronously (`O(1)`, zero disk I/O), rendering
  /// immediately with a fallback and enqueuing deduplicated `SystemFontLoadRequest`s on cold miss.
  case asyncNonBlocking = 2
}

/// Deduplicated asynchronous system font resolution request emitted by `TextSystem` under
/// `FontResolutionPolicy.asyncNonBlocking`.
public enum SystemFontLoadRequest: Sendable, Equatable, Hashable {
  case family(name: String, weight: FontWeight, style: FontStyle)
  case scriptFallback(scalar: UInt32, script: FontScript, locale: String?, weight: FontWeight)
}

internal struct NormalizedSystemFontKey: Hashable, Sendable {
  enum Kind: Hashable, Sendable {
    case family(String, FontWeight, FontStyle)
    case scriptFallback(UInt32, FontScript, String, FontWeight)
  }

  let kind: Kind

  init(_ request: SystemFontLoadRequest) {
    switch request {
    case .family(let name, let weight, let style):
      self.kind = .family(Self.normalize(name), weight, style)
    case .scriptFallback(let scalar, let script, let locale, let weight):
      self.kind = .scriptFallback(scalar, script, SystemFontCatalog.normalizeLocale(locale), weight)
    }
  }

  static func normalize(_ raw: String) -> String {
    let trimmed = raw.drop(while: \.isWhitespace).reversed().drop(while: \.isWhitespace).reversed()
    return String(trimmed).lowercased()
  }
}

internal struct InFlightScriptKey: Hashable, Sendable {
  let script: FontScript
  let locale: String
  let weight: FontWeight
}

internal struct MissingScalarContext {
  let policy: FontResolutionPolicy
  let catalog: SystemFontCatalog
  let locale: String?
  let knownFailed: Set<NormalizedSystemFontKey>
}

internal struct MissingScalarOutcome {
  var discoveredFallbacks: [SFNTFontFace] = []
  var queuedRequests: [SystemFontLoadRequest] = []
  var failedKeys: [NormalizedSystemFontKey] = []
}

/// Automatic system font resolution, pending request draining, and async completion for
/// `TextSystem`.
extension TextSystem {
  internal static let maxTrackedRequestKeys: Int = 4_096

  internal static func handleMissingScalar(
    _ scalar: Unicode.Scalar,
    weight: FontWeight,
    context: MissingScalarContext,
    outcome: inout MissingScalarOutcome
  ) -> (any FontFace)? {
    let script = UnicodeScriptClassifier.classify(scalar)
    let req = SystemFontLoadRequest.scriptFallback(
      scalar: scalar.value, script: script, locale: context.locale, weight: weight
    )
    let normKey = NormalizedSystemFontKey(req)
    guard !context.knownFailed.contains(normKey) else { return nil }
    for existing in outcome.discoveredFallbacks where existing.glyphID(for: scalar) != 0 {
      return existing
    }
    switch context.policy {
    case .bundledOnly:
      return nil
    case .synchronous:
      if let loaded = context.catalog.resolveAndLoadFallback(
        forScalar: scalar, script: script, locale: context.locale, weight: weight
      ) {
        outcome.discoveredFallbacks.append(loaded)
        return loaded
      }
      outcome.failedKeys.append(normKey)
      return nil
    case .asyncNonBlocking:
      if let cached = context.catalog.cachedFallbackFace(
        forScalar: scalar, script: script, locale: context.locale, weight: weight
      ) {
        outcome.discoveredFallbacks.append(cached)
        return cached
      }
      if context.catalog.isKnownMissingFallback(
        forScalar: scalar, script: script, locale: context.locale, weight: weight
      ) {
        outcome.failedKeys.append(normKey)
      } else {
        outcome.queuedRequests.append(req)
      }
      return nil
    }
  }

  internal mutating func applyMissingScalarOutcome(
    _ outcome: MissingScalarOutcome,
    baseKey: ShapeCacheKey
  ) -> ShapeCacheKey {
    for failed in outcome.failedKeys {
      recordFailedRequestKey(failed)
    }
    for req in outcome.queuedRequests {
      enqueueSystemFontRequest(req, normalizedKey: NormalizedSystemFontKey(req))
    }
    var effectiveKey = baseKey
    if !outcome.discoveredFallbacks.isEmpty {
      var didChange = false
      for fb in outcome.discoveredFallbacks {
        if registerResolvedFallbackFace(fb) {
          didChange = true
        }
      }
      if didChange {
        effectiveKey.registryGeneration = registryGeneration
      }
    }
    return effectiveKey
  }

  /// Drains deduplicated pending `SystemFontLoadRequest`s queued under `.asyncNonBlocking` and
  /// marks them in flight so subsequent commits do not re-enqueue duplicates before completion.
  public mutating func drainPendingSystemFontRequests() -> [SystemFontLoadRequest] {
    guard !pendingSystemFontRequests.isEmpty else { return [] }
    let drained = pendingSystemFontRequests
    pendingSystemFontRequests.removeAll(keepingCapacity: true)
    pendingRequestKeys.removeAll(keepingCapacity: true)
    pendingScriptKeys.removeAll(keepingCapacity: true)
    for request in drained {
      inFlightRequestKeys.insert(NormalizedSystemFontKey(request))
      if case .scriptFallback(_, let script, let locale, let weight) = request {
        inFlightScriptKeys.insert(
          InFlightScriptKey(
            script: script, locale: SystemFontCatalog.normalizeLocale(locale), weight: weight
          )
        )
      }
    }
    return drained
  }

  /// Completes a drained `SystemFontLoadRequest`, registering `face` (when non-nil), bumping
  /// `registryGeneration` and invalidating text caches only when state changed, or recording a
  /// negative miss when `nil`.
  ///
  /// Returns `true` if a new font face or family alias was installed and callers should re-commit.
  @discardableResult
  public mutating func completeSystemFontRequest(
    _ request: SystemFontLoadRequest,
    face: SFNTFontFace?
  ) -> Bool {
    let normKey = NormalizedSystemFontKey(request)
    inFlightRequestKeys.remove(normKey)
    pendingRequestKeys.remove(normKey)
    var scriptKey: InFlightScriptKey?
    if case .scriptFallback(_, let script, let locale, let weight) = request {
      let key = InFlightScriptKey(
        script: script, locale: SystemFontCatalog.normalizeLocale(locale), weight: weight
      )
      inFlightScriptKeys.remove(key)
      pendingScriptKeys.remove(key)
      scriptKey = key
    }

    guard let face else {
      recordFailedRequestKey(normKey)
      if let scriptKey, suppressedScriptKeys.remove(scriptKey) != nil {
        invalidateTextCaches()
      }
      return false
    }

    if let scriptKey {
      suppressedScriptKeys.remove(scriptKey)
    }
    switch request {
    case .family(let name, _, _):
      recordResolvedFamilyKey(normKey)
      return registerResolvedFamilyFace(face, forNormalizedFamily: Self.normalizedFamily(name))
    case .scriptFallback:
      return registerResolvedFallbackFace(face)
    }
  }

  internal mutating func resolveSystemFamilyIfNeeded(for style: TextStyle) {
    guard fontResolutionPolicy != .bundledOnly else { return }
    let trimmed = Self.trimmedFamily(style.fontFamily)
    let target = trimmed.lowercased()
    guard !Self.isBundledDefaultFamily(target, useBundledFonts: useBundledFonts) else { return }
    guard !hasRegisteredFamilyMatch(target: target, weight: style.weight, style: style.style) else {
      return
    }

    let request = SystemFontLoadRequest.family(
      name: trimmed, weight: style.weight, style: style.style
    )
    let normKey = NormalizedSystemFontKey(request)
    guard !failedRequestKeys.contains(normKey),
      !resolvedFamilyRequestKeys.contains(normKey)
    else {
      return
    }

    switch fontResolutionPolicy {
    case .bundledOnly:
      return
    case .synchronous:
      if let face = systemFontCatalog.resolveAndLoad(
        family: trimmed, weight: style.weight, style: style.style
      ) {
        recordResolvedFamilyKey(normKey)
        _ = registerResolvedFamilyFace(face, forNormalizedFamily: target)
      } else {
        recordFailedRequestKey(normKey)
      }
    case .asyncNonBlocking:
      if let cached = systemFontCatalog.cachedFace(
        family: trimmed, weight: style.weight, style: style.style
      ) {
        recordResolvedFamilyKey(normKey)
        _ = registerResolvedFamilyFace(cached, forNormalizedFamily: target)
      } else if systemFontCatalog.isKnownMissing(
        family: trimmed, weight: style.weight, style: style.style
      ) {
        recordFailedRequestKey(normKey)
      } else {
        enqueueSystemFontRequest(request, normalizedKey: normKey)
      }
    }
  }

  internal mutating func enqueueSystemFontRequest(
    _ request: SystemFontLoadRequest,
    normalizedKey: NormalizedSystemFontKey
  ) {
    guard !failedRequestKeys.contains(normalizedKey),
      !inFlightRequestKeys.contains(normalizedKey),
      !pendingRequestKeys.contains(normalizedKey)
    else {
      return
    }
    if case .scriptFallback(_, let script, let locale, let weight) = request {
      let scriptKey = InFlightScriptKey(
        script: script, locale: SystemFontCatalog.normalizeLocale(locale), weight: weight
      )
      if inFlightScriptKeys.contains(scriptKey) || pendingScriptKeys.contains(scriptKey) {
        suppressedScriptKeys.insert(scriptKey)
        return
      }
      pendingScriptKeys.insert(scriptKey)
    }
    pendingRequestKeys.insert(normalizedKey)
    pendingSystemFontRequests.append(request)
  }

  @discardableResult
  internal mutating func registerResolvedFamilyFace(
    _ face: SFNTFontFace,
    forNormalizedFamily normalized: String
  ) -> Bool {
    var changed = false
    if facesByID[face.faceID] == nil || !fonts.contains(where: { $0.faceID == face.faceID }) {
      fonts.append(face)
      changed = true
    }
    if facesByID[face.faceID] == nil {
      changed = true
    }
    facesByID[face.faceID] = face
    registeredFaceIDs.insert(face.faceID)
    if !face.variationAxes.isEmpty {
      hasVariableFonts = true
    }
    var ids = resolvedFamilyAliases[normalized] ?? []
    if !ids.contains(face.faceID) {
      ids.append(face.faceID)
      resolvedFamilyAliases[normalized] = ids
      changed = true
    }
    if changed {
      registryGeneration &+= 1
      invalidateTextCaches()
    }
    return changed
  }

  @discardableResult
  internal mutating func registerResolvedFallbackFace(_ face: SFNTFontFace) -> Bool {
    var changed = false
    if !fallbackFonts.contains(where: { $0.faceID == face.faceID }) {
      fallbackFonts.append(face)
      changed = true
    }
    if facesByID[face.faceID] == nil {
      changed = true
    }
    facesByID[face.faceID] = face
    registeredFaceIDs.insert(face.faceID)
    if !face.variationAxes.isEmpty {
      hasVariableFonts = true
    }
    if changed {
      registryGeneration &+= 1
      invalidateTextCaches()
    }
    return changed
  }

  internal mutating func resetSystemFontRequestTracking() {
    pendingSystemFontRequests.removeAll(keepingCapacity: true)
    pendingRequestKeys.removeAll(keepingCapacity: true)
    pendingScriptKeys.removeAll(keepingCapacity: true)
    suppressedScriptKeys.removeAll(keepingCapacity: true)
    inFlightRequestKeys.removeAll(keepingCapacity: true)
    inFlightScriptKeys.removeAll(keepingCapacity: true)
    resolvedFamilyRequestKeys.removeAll(keepingCapacity: true)
    failedRequestKeys.removeAll(keepingCapacity: true)
  }

  private mutating func recordFailedRequestKey(_ key: NormalizedSystemFontKey) {
    if failedRequestKeys.count >= Self.maxTrackedRequestKeys && !failedRequestKeys.contains(key) {
      Self.pruneSetQuarter(&failedRequestKeys)
    }
    failedRequestKeys.insert(key)
  }

  private mutating func recordResolvedFamilyKey(_ key: NormalizedSystemFontKey) {
    if resolvedFamilyRequestKeys.count >= Self.maxTrackedRequestKeys
      && !resolvedFamilyRequestKeys.contains(key)
    {
      Self.pruneSetQuarter(&resolvedFamilyRequestKeys)
    }
    resolvedFamilyRequestKeys.insert(key)
  }

  private static func pruneSetQuarter<T: Hashable>(_ set: inout Set<T>) {
    let dropCount = max(1, set.count / 4)
    for key in set.prefix(dropCount) {
      set.remove(key)
    }
  }
}

extension TextSystem {
  private func hasRegisteredFamilyMatch(
    target: String,
    weight: FontWeight,
    style: FontStyle
  ) -> Bool {
    let aliasIDs = resolvedFamilyAliases[target]
    for idx in userFontStartIndex..<fonts.count {
      let face = fonts[idx]
      let matchesName =
        face.familyName.lowercased() == target
        || (aliasIDs?.contains(face.faceID) ?? false)
      guard matchesName else { continue }
      if faceMatchesWeightAndStyle(face, weight: weight, style: style) {
        return true
      }
    }
    return false
  }

  private func faceMatchesWeightAndStyle(
    _ face: any FontFace,
    weight: FontWeight,
    style: FontStyle
  ) -> Bool {
    guard face.fontStyle == style else { return false }
    if let sfnt = face as? SFNTFontFace,
      let wghtAxis = sfnt.variationAxes.first(where: { $0.tag == .weight })
    {
      let req = Float(weight.rawValue)
      let lo = min(wghtAxis.minValue, wghtAxis.maxValue)
      let hi = max(wghtAxis.minValue, wghtAxis.maxValue)
      if req >= lo && req <= hi { return true }
    }
    return abs(Int(face.weight.rawValue) - Int(weight.rawValue)) <= 50
  }

  internal static func trimmedFamily(_ raw: String) -> String {
    let trimmed = raw.drop(while: \.isWhitespace).reversed().drop(while: \.isWhitespace).reversed()
    return String(trimmed)
  }

  internal static func isBundledDefaultFamily(_ target: String, useBundledFonts: Bool) -> Bool {
    if target.isEmpty || target == "embeddedsans" || target == "embeddedmono" {
      return true
    }
    guard useBundledFonts else { return false }
    return isSansAlias(target) || isMonoAlias(target)
  }
}
