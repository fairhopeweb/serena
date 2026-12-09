internal import SerenaLayout
public import SerenaText

/// System font policy, catalog configuration, and async font completion for `AppSession`.
extension AppSession {
  /// Registers an additional font face on the owned `TextSystem` and dirties retained text nodes
  /// so the next commit re-measures text leaves against the updated font set.
  public func registerFont(_ face: any FontFace) {
    textSystem.registerFont(face)
    invalidateFontDependentState()
  }

  /// Registers a fallback font face on the owned `TextSystem` and invalidates retained text state.
  public func registerFallbackFont(_ face: any FontFace) {
    textSystem.registerFallbackFont(face)
    invalidateFontDependentState()
  }

  internal func invalidateFontDependentState() {
    reconcileEpoch &+= 1
    for nodeID in previousTextByNodeID.keys {
      if let layoutID = layoutIDByNodeID[nodeID] {
        layoutStore.markDirty(layoutID)
      }
    }
    for layoutID in textByLayoutID.keys {
      layoutStore.markDirty(layoutID)
    }
    previousTextByNodeID.removeAll(keepingCapacity: true)
    emittedTextCacheByNodeID.removeAll(keepingCapacity: true)
    collectSubtreeCache.removeAll(keepingCapacity: true)
    lastEmittedDirectVisibleIDs.removeAll(keepingCapacity: true)
    lastEmittedCachedSubtreeRoots.removeAll(keepingCapacity: true)
    lastEmittedCollectEntries.removeAll(keepingCapacity: true)
    lastPipelineAppliedCommitID = 0
  }

  /// Controls whether `AppSession` stays hermetic (`.bundledOnly`), resolves OS fonts inline
  /// (`.synchronous`), or schedules non-blocking background loads (`.asyncNonBlocking`).
  public var fontResolutionPolicy: FontResolutionPolicy {
    get { textSystem.fontResolutionPolicy }
    set {
      guard textSystem.fontResolutionPolicy != newValue else { return }
      textSystem.fontResolutionPolicy = newValue
      invalidateFontDependentState()
    }
  }

  /// Shared or isolated `SystemFontCatalog` backing automatic OS font resolution.
  public var systemFontCatalog: SystemFontCatalog {
    get { textSystem.systemFontCatalog }
    set {
      guard textSystem.systemFontCatalog !== newValue else { return }
      textSystem.systemFontCatalog = newValue
      invalidateFontDependentState()
    }
  }

  /// Optional BCP-47 locale tag (such as `"ja"` or `"zh-Hant"`) guiding CJK fallback ordering.
  public var preferredLocale: String? {
    get { textSystem.preferredLocale }
    set {
      guard textSystem.preferredLocale != newValue else { return }
      textSystem.preferredLocale = newValue
      invalidateFontDependentState()
    }
  }

  /// Drains deduplicated pending `SystemFontLoadRequest`s queued during layout/text emission under
  /// `FontResolutionPolicy.asyncNonBlocking`.
  public func drainPendingSystemFontRequests() -> [SystemFontLoadRequest] {
    textSystem.drainPendingSystemFontRequests()
  }

  /// Installs a resolved `SFNTFontFace` (or records a negative miss when `nil`) for `request` and
  /// invalidates retained layout, emitted text, and subtree caches when a new face is installed.
  @discardableResult
  public func completeSystemFontRequest(
    _ request: SystemFontLoadRequest,
    face: SFNTFontFace?
  ) -> Bool {
    let installed = textSystem.completeSystemFontRequest(request, face: face)
    if installed {
      invalidateFontDependentState()
    }
    return installed
  }
}
