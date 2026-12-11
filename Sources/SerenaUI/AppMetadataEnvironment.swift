public import SerenaCore
internal import SerenaRuntime

// MARK: - AppMetadata & AppStorageProvider Environment Keys

private struct AppMetadataKey: EnvironmentKey {
  static let defaultValue = AppMetadata.resolveDefault()
}

private struct AppStorageProviderKey: EnvironmentKey {
  static let defaultValue: any AppStorageProvider = MemoryAppStorageProvider()
}

/// Weak wrapper allowing `SerenaAppHost` to flush view-scoped `.appStorageProvider(_:)`
/// instances on `.background` and teardown without retaining deallocated providers.
internal struct WeakAppStorageProviderBox: Sendable {
  internal weak var provider: (any AppStorageProvider)?

  internal init(_ provider: any AppStorageProvider) {
    self.provider = provider
  }
}

extension SubtreeCacheStore {
  internal func registerAppStorageProvider(_ provider: any AppStorageProvider) {
    let id = ObjectIdentifier(provider)
    if let existing = scopedAppStorageProviders[id], existing.provider === provider {
      return
    }
    if scopedAppStorageProviders.count >= 32 {
      scopedAppStorageProviders = scopedAppStorageProviders.filter { $0.value.provider != nil }
    }
    scopedAppStorageProviders[id] = WeakAppStorageProviderBox(provider)
  }

  internal func liveScopedAppStorageProviders() -> [any AppStorageProvider] {
    guard !scopedAppStorageProviders.isEmpty else { return [] }
    var providers: [any AppStorageProvider] = []
    providers.reserveCapacity(scopedAppStorageProviders.count)
    var staleIDs: [ObjectIdentifier] = []
    for (id, box) in scopedAppStorageProviders {
      if let live = box.provider {
        providers.append(live)
      } else {
        staleIDs.append(id)
      }
    }
    for id in staleIDs {
      scopedAppStorageProviders.removeValue(forKey: id)
    }
    return providers
  }
}

extension EnvironmentValues {
  internal static var appStorageProviderKeyID: EnvironmentKeyID {
    .custom(ObjectIdentifier(AppStorageProviderKey.self))
  }

  /// Current scene lifecycle phase (`.active`, `.inactive`, `.background`).
  public var scenePhase: ScenePhase {
    get {
      Self.activeRecorder?.record(.scenePhase) { .scenePhase(storage.scenePhase) }
      return storage.scenePhase
    }
    set {
      Self.activeWriteTracker?.record(.scenePhase)
      guard storage.scenePhase != newValue else { return }
      ensureUnique().scenePhase = newValue
    }
  }

  /// Current device form-factor class (`.desktop`, `.tablet`, `.phone`, `.tv`).
  public var deviceClass: DeviceClass {
    get {
      Self.activeRecorder?.record(.deviceClass) { .deviceClass(storage.deviceClass) }
      return storage.deviceClass
    }
    set {
      Self.activeWriteTracker?.record(.deviceClass)
      guard storage.deviceClass != newValue else { return }
      ensureUnique().deviceClass = newValue
    }
  }

  internal var rawScenePhase: ScenePhase { storage.scenePhase }
  internal var rawDeviceClass: DeviceClass { storage.deviceClass }

  /// Runtime application metadata (identifier, displayName, version, build, URL schemes).
  public var appMetadata: AppMetadata {
    get { self[AppMetadataKey.self] }
    set { self[AppMetadataKey.self] = newValue }
  }

  /// Active persistent preference backend backing `@AppStorage` in this subtree.
  public var appStorageProvider: any AppStorageProvider {
    get { self[AppStorageProviderKey.self] }
    set { self[AppStorageProviderKey.self] = newValue }
  }

  internal var rawAppStorageProviderIfSet: (any AppStorageProvider)? {
    storage.custom[ObjectIdentifier(AppStorageProviderKey.self)]?.value as? any AppStorageProvider
  }
}

extension SerenaAppHost {
  /// Flushes the host's active `AppStorageProvider` and any live view-scoped providers once each.
  public func flushAppStorage() {
    flushAppStorage(additionalProviders: [])
  }

  internal func handleScenePhaseChange(_ phase: ScenePhase) {
    guard environment.scenePhase != phase else { return }
    environment.scenePhase = phase
    subtreeCache.tracker.markRootDirty()
    if phase == .background {
      flushAppStorage()
      pendingBackgroundStorageFlush = true
    } else {
      pendingBackgroundStorageFlush = false
    }
    notifyWakeNeeded()
  }

  internal func reconcileLifecycleAndBackgroundStorage(liveNodeIDs: Set<NodeID>) {
    guard pendingBackgroundStorageFlush else {
      lifecycle.reconcileAfterCommit(liveNodeIDs: liveNodeIDs, session: session)
      return
    }
    pendingBackgroundStorageFlush = false
    let collector = AppStorageWriteCollector()
    AppStorageStore.$activeWriteCollector.withValue(collector) {
      lifecycle.reconcileAfterCommit(liveNodeIDs: liveNodeIDs, session: session)
    }
    guard environment.scenePhase == .background else { return }
    let writtenProviders = collector.takeProviders()
    if !writtenProviders.isEmpty || hasPendingFileAppStorageWrites() {
      flushAppStorage(additionalProviders: writtenProviders)
    }
  }

  private func flushAppStorage(additionalProviders: [any AppStorageProvider]) {
    var flushed: Set<ObjectIdentifier> = []
    let rootProvider = environment.appStorageProvider
    flushed.insert(ObjectIdentifier(rootProvider))
    try? rootProvider.flush()
    for provider in subtreeCache.liveScopedAppStorageProviders() {
      if flushed.insert(ObjectIdentifier(provider)).inserted {
        try? provider.flush()
      }
    }
    for provider in additionalProviders {
      if flushed.insert(ObjectIdentifier(provider)).inserted {
        try? provider.flush()
      }
    }
  }

  private func hasPendingFileAppStorageWrites() -> Bool {
    if let file = environment.appStorageProvider as? FileAppStorageProvider,
      file.hasPendingWrites
    {
      return true
    }
    for provider in subtreeCache.liveScopedAppStorageProviders() {
      if let file = provider as? FileAppStorageProvider, file.hasPendingWrites {
        return true
      }
    }
    return false
  }
}

// MARK: - View & Scene Modifiers

extension View {
  /// Injects explicit `AppMetadata` into descendant views via `@Environment(\.appMetadata)`.
  public func appMetadata(
    _ metadata: AppMetadata,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    environment(\.appMetadata, metadata, fileID: fileID, line: line, column: column)
  }

  /// Injects an `AppStorageProvider` into descendant views for `@AppStorage` reads and writes.
  public func appStorageProvider(
    _ provider: any AppStorageProvider,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    environment(\.appStorageProvider, provider, fileID: fileID, line: line, column: column)
  }
}

extension Scene {
  /// Injects explicit `AppMetadata` into every window and named scene in this subtree.
  public func appMetadata(_ metadata: AppMetadata) -> some Scene {
    environment(\.appMetadata, metadata)
  }

  /// Injects an `AppStorageProvider` into every window and named scene in this subtree.
  public func appStorageProvider(_ provider: any AppStorageProvider) -> some Scene {
    environment(\.appStorageProvider, provider)
  }
}
