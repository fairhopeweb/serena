internal import SerenaCore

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
package enum SystemFontLoadRequest: Sendable, Equatable, Hashable {
  case family(name: String, weight: FontWeight, style: FontStyle)
  case scriptFallback(scalar: UInt32, script: UnicodeScript, locale: String?, weight: FontWeight)
}

internal struct NormalizedSystemFontKey: Hashable, Sendable {
  enum Kind: Hashable, Sendable {
    case family(String, FontWeight, FontStyle)
    case scriptFallback(UInt32, UnicodeScript, String, FontWeight)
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
  let script: UnicodeScript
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
  var failedRequests: [SystemFontLoadRequest] = []
}

/// Automatic system font resolution, pending request draining, and async completion for
/// `TextSystem`.
extension TextSystem {
  internal static func handleMissingScalar(
    _ scalar: Unicode.Scalar,
    weight: FontWeight,
    context: MissingScalarContext,
    outcome: inout MissingScalarOutcome
  ) -> SFNTFontFace? {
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
      outcome.failedRequests.append(req)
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
        outcome.failedRequests.append(req)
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
    for failed in outcome.failedRequests {
      _ = FontLoadMachine.step(
        state: &fontLoadState,
        sequence: &fontLoadSequence,
        event: .recordFailed(failed)
      )
    }
    for req in outcome.queuedRequests {
      _ = FontLoadMachine.step(
        state: &fontLoadState,
        sequence: &fontLoadSequence,
        event: .enqueue(req)
      )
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

  /// Drains deduplicated pending system font requests stamped with their monotonic `Attempt`
  /// fencing tokens so stale completions after policy/catalog/locale resets are ignored.
  package mutating func drainPendingSystemFontLoads() -> [FontLoadTicket] {
    let effects = FontLoadMachine.step(
      state: &fontLoadState,
      sequence: &fontLoadSequence,
      event: .drainPending
    )
    var tickets: [FontLoadTicket] = []
    effects.forEachEffect { effect in
      if case .dispatch(let drained) = effect {
        tickets = drained
      }
    }
    return tickets
  }

  /// Registers `face` only if the drained ticket still identifies the active load in this epoch.
  /// Returns `true` when callers must re-commit, either to use a newly installed face or to
  /// resolve a sibling scalar that was waiting for a failed script fallback.
  @discardableResult
  package mutating func completeSystemFontLoad(
    _ ticket: FontLoadTicket,
    face: SFNTFontFace?
  ) -> Bool {
    let effects = FontLoadMachine.step(
      state: &fontLoadState,
      sequence: &fontLoadSequence,
      event: .complete(request: ticket.request, attempt: ticket.attempt, succeeded: face != nil)
    )
    var changed = false
    effects.forEachEffect { effect in
      switch effect {
      case .install(let req, _):
        guard let face else { return }
        switch req {
        case .family(let name, _, _):
          changed = registerResolvedFamilyFace(
            face, forNormalizedFamily: Self.normalizedFamily(name)
          )
        case .scriptFallback:
          changed = registerResolvedFallbackFace(face)
        }
      case .invalidateCachesAfterSuppressedMiss:
        invalidateTextCaches()
        changed = true
      case .ignoreStaleCompletion, .dispatch:
        break
      }
    }
    return changed
  }

  internal mutating func resolveSystemFamilyIfNeeded(for style: TextStyle) {
    guard fontResolutionPolicy != .bundledOnly else { return }
    let trimmed = Self.trimmedFamily(style.fontFamily)
    let target = trimmed.lowercased()
    guard applicationFonts[target] == nil, !Self.isBundledDefaultFamily(target) else { return }
    guard !hasRegisteredFamilyMatch(target: target, weight: style.weight, style: style.style) else {
      return
    }

    let request = SystemFontLoadRequest.family(
      name: trimmed, weight: style.weight, style: style.style
    )
    let normKey = NormalizedSystemFontKey(request)
    guard !fontLoadState.hasFailedOrResolvedFamily(normKey) else {
      return
    }

    switch fontResolutionPolicy {
    case .bundledOnly:
      return
    case .synchronous:
      if let face = systemFontCatalog.resolveAndLoad(
        family: trimmed, weight: style.weight, style: style.style
      ) {
        _ = FontLoadMachine.step(
          state: &fontLoadState,
          sequence: &fontLoadSequence,
          event: .recordResolvedFamily(request)
        )
        _ = registerResolvedFamilyFace(face, forNormalizedFamily: target)
      } else {
        _ = FontLoadMachine.step(
          state: &fontLoadState,
          sequence: &fontLoadSequence,
          event: .recordFailed(request)
        )
      }
    case .asyncNonBlocking:
      if let cached = systemFontCatalog.cachedFace(
        family: trimmed, weight: style.weight, style: style.style
      ) {
        _ = FontLoadMachine.step(
          state: &fontLoadState,
          sequence: &fontLoadSequence,
          event: .recordResolvedFamily(request)
        )
        _ = registerResolvedFamilyFace(cached, forNormalizedFamily: target)
      } else if systemFontCatalog.isKnownMissing(
        family: trimmed, weight: style.weight, style: style.style
      ) {
        _ = FontLoadMachine.step(
          state: &fontLoadState,
          sequence: &fontLoadSequence,
          event: .recordFailed(request)
        )
      } else {
        _ = FontLoadMachine.step(
          state: &fontLoadState,
          sequence: &fontLoadSequence,
          event: .enqueue(request)
        )
      }
    }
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
    _ = FontLoadMachine.step(
      state: &fontLoadState,
      sequence: &fontLoadSequence,
      event: .resetEpoch
    )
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
    _ face: SFNTFontFace,
    weight: FontWeight,
    style: FontStyle
  ) -> Bool {
    guard face.fontStyle == style else { return false }
    if let wghtAxis = face.variationAxes.first(where: { $0.tag == .weight }) {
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

  internal static func isBundledDefaultFamily(_ target: String) -> Bool {
    if target.isEmpty { return true }
    return isSansAlias(target) || isMonoAlias(target)
  }
}
