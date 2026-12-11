public import SerenaHostSPI
private import Synchronization

/// Honest `FileDialogDriver` for platforms without a native file-dialog implementation.
package struct UnsupportedFileDialogDriver: FileDialogDriver, Sendable {
  package let reason: String

  package init(reason: String = "Native file dialogs are not supported on this platform") {
    self.reason = reason
  }

  package func showOpenPanel(_: OpenDialogSpec) async -> FileDialogResult {
    .unavailable(reason)
  }

  package func showSavePanel(_: SaveDialogSpec) async -> FileDialogResult {
    .unavailable(reason)
  }
}

/// Deterministic mock `FileDialogDriver` for headless tests across all platforms.
package final class MockFileDialogDriver: FileDialogDriver, Sendable {
  private struct Storage: Sendable {
    var openQueue: [FileDialogResult] = []
    var saveQueue: [FileDialogResult] = []
    var defaultOpenResult: FileDialogResult = .cancelled
    var defaultSaveResult: FileDialogResult = .cancelled
    var recordedOpenSpecs: [OpenDialogSpec] = []
    var recordedSaveSpecs: [SaveDialogSpec] = []
  }

  private let storage = Mutex(Storage())

  package init(
    defaultOpenResult: FileDialogResult = .cancelled,
    defaultSaveResult: FileDialogResult = .cancelled
  ) {
    storage.withLock { current in
      current.defaultOpenResult = defaultOpenResult
      current.defaultSaveResult = defaultSaveResult
    }
  }

  package var recordedOpenSpecs: [OpenDialogSpec] { storage.withLock { $0.recordedOpenSpecs } }
  package var recordedSaveSpecs: [SaveDialogSpec] { storage.withLock { $0.recordedSaveSpecs } }

  package func enqueueOpenResult(_ result: FileDialogResult) {
    storage.withLock { $0.openQueue.append(result) }
  }

  package func enqueueSaveResult(_ result: FileDialogResult) {
    storage.withLock { $0.saveQueue.append(result) }
  }

  package func showOpenPanel(_ spec: OpenDialogSpec) async -> FileDialogResult {
    storage.withLock { current in
      current.recordedOpenSpecs.append(spec)
      if !current.openQueue.isEmpty {
        return current.openQueue.removeFirst()
      }
      return current.defaultOpenResult
    }
  }

  package func showSavePanel(_ spec: SaveDialogSpec) async -> FileDialogResult {
    storage.withLock { current in
      current.recordedSaveSpecs.append(spec)
      if !current.saveQueue.isEmpty {
        return current.saveQueue.removeFirst()
      }
      return current.defaultSaveResult
    }
  }
}

/// High-level cross-platform native file dialog coordinator.
public final class FileDialogCenter: Sendable {
  package let driver: any FileDialogDriver

  package init(driver: any FileDialogDriver = DesktopShellDriverRegistry.makeFileDialogDriver()) {
    self.driver = driver
  }

  package func open(_ spec: OpenDialogSpec) async -> FileDialogResult {
    await driver.showOpenPanel(spec)
  }

  package func save(_ spec: SaveDialogSpec) async -> FileDialogResult {
    await driver.showSavePanel(spec)
  }

  public func openFiles(
    title: String? = nil,
    allowedExtensions: [String] = [],
    allowsMultipleSelection: Bool = false,
    defaultDirectory: String? = nil
  ) async -> FileDialogResult {
    await open(
      .files(
        title: title,
        allowedExtensions: allowedExtensions,
        allowsMultipleSelection: allowsMultipleSelection,
        defaultDirectory: defaultDirectory
      )
    )
  }

  public func openFolder(
    title: String? = nil,
    defaultDirectory: String? = nil
  ) async -> FileDialogResult {
    await open(.folder(title: title, defaultDirectory: defaultDirectory))
  }

  public func saveFile(
    title: String? = nil,
    defaultFilename: String? = nil,
    allowedExtensions: [String] = [],
    defaultDirectory: String? = nil
  ) async -> FileDialogResult {
    let clean = FileDialogFilter.sanitizeExtensions(allowedExtensions)
    let filters = clean.isEmpty ? [] : [FileDialogFilter(name: "Allowed Files", extensions: clean)]
    return await save(
      SaveDialogSpec(
        title: title,
        defaultDirectory: defaultDirectory,
        defaultFilename: defaultFilename,
        filters: filters
      )
    )
  }
}
