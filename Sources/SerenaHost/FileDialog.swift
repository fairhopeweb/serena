private import SerenaCore
private import Synchronization

/// Allowed file type group displayed in native Open/Save dialogs.
public struct FileDialogFilter: Sendable, Equatable, Hashable {
  public let name: String
  public let extensions: [String]

  public init(name: String, extensions: [String]) {
    let cleaned = name.unicodeScalars.filter { $0.value >= 0x20 && $0.value != 0x7F }
    self.name = String(String.UnicodeScalarView(cleaned)).trimmingASCIIWhitespace()
    self.extensions = Self.sanitizeExtensions(extensions)
  }

  /// Normalizes filename extensions by stripping leading dots, trimming whitespace, and dropping
  /// empty, wildcard, or control-character entries.
  public static func sanitizeExtensions(_ raw: [String]) -> [String] {
    var result: [String] = []
    result.reserveCapacity(raw.count)
    var seen: Set<String> = []
    for entry in raw {
      var trimmed = entry.trimmingASCIIWhitespace()
      while trimmed.hasPrefix(".") {
        trimmed.removeFirst()
      }
      guard !trimmed.isEmpty,
        !trimmed.contains("/"),
        !trimmed.contains("\\"),
        !trimmed.contains("*"),
        trimmed.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value != 0x7F })
      else {
        continue
      }
      let lowered = trimmed.lowercasedASCII()
      if seen.insert(lowered).inserted {
        result.append(lowered)
      }
    }
    return result
  }
}

/// Cross-platform specification for a native file or folder Open dialog.
public struct OpenDialogSpec: Sendable, Equatable, Hashable {
  public var title: String?
  public var message: String?
  public var prompt: String?
  public var defaultDirectory: String?
  public var filters: [FileDialogFilter]
  public var canChooseFiles: Bool
  public var canChooseDirectories: Bool
  public var allowsMultipleSelection: Bool

  public init(
    title: String? = nil,
    message: String? = nil,
    prompt: String? = nil,
    defaultDirectory: String? = nil,
    filters: [FileDialogFilter] = [],
    canChooseFiles: Bool = true,
    canChooseDirectories: Bool = false,
    allowsMultipleSelection: Bool = false
  ) {
    self.title = title
    self.message = message
    self.prompt = prompt
    self.defaultDirectory = defaultDirectory
    self.filters = filters
    self.canChooseFiles = canChooseFiles || !canChooseDirectories
    self.canChooseDirectories = canChooseDirectories
    self.allowsMultipleSelection = allowsMultipleSelection
  }

  /// Flat deduplicated list of allowed filename extensions across all `filters`.
  public var allAllowedExtensions: [String] {
    FileDialogFilter.sanitizeExtensions(filters.flatMap(\.extensions))
  }

  /// Convenience spec for selecting one or more files.
  public static func files(
    title: String? = nil,
    allowedExtensions: [String] = [],
    allowsMultipleSelection: Bool = false,
    defaultDirectory: String? = nil
  ) -> Self {
    let clean = FileDialogFilter.sanitizeExtensions(allowedExtensions)
    let filters = clean.isEmpty ? [] : [FileDialogFilter(name: "Allowed Files", extensions: clean)]
    return Self(
      title: title,
      defaultDirectory: defaultDirectory,
      filters: filters,
      canChooseFiles: true,
      canChooseDirectories: false,
      allowsMultipleSelection: allowsMultipleSelection
    )
  }

  /// Convenience spec for selecting a directory.
  public static func folder(
    title: String? = nil,
    defaultDirectory: String? = nil,
    allowsMultipleSelection: Bool = false
  ) -> Self {
    Self(
      title: title,
      defaultDirectory: defaultDirectory,
      canChooseFiles: false,
      canChooseDirectories: true,
      allowsMultipleSelection: allowsMultipleSelection
    )
  }
}

/// Cross-platform specification for a native file Save dialog.
public struct SaveDialogSpec: Sendable, Equatable, Hashable {
  public var title: String?
  public var message: String?
  public var prompt: String?
  public var defaultDirectory: String?
  public var defaultFilename: String?
  public var filters: [FileDialogFilter]

  public init(
    title: String? = nil,
    message: String? = nil,
    prompt: String? = nil,
    defaultDirectory: String? = nil,
    defaultFilename: String? = nil,
    filters: [FileDialogFilter] = []
  ) {
    self.title = title
    self.message = message
    self.prompt = prompt
    self.defaultDirectory = defaultDirectory
    self.defaultFilename = defaultFilename
    self.filters = filters
  }

  /// Flat deduplicated list of allowed filename extensions across all `filters`.
  public var allAllowedExtensions: [String] {
    FileDialogFilter.sanitizeExtensions(filters.flatMap(\.extensions))
  }
}

/// Result returned by a native Open or Save file dialog.
public enum FileDialogResult: Sendable, Equatable, Hashable {
  case selected([String])
  case cancelled
  case unavailable(String)

  public var paths: [String] {
    if case .selected(let items) = self { return items }
    return []
  }

  public var firstPath: String? {
    paths.first
  }

  public var isCancelled: Bool {
    self == .cancelled
  }
}

/// Platform-agnostic native file dialog driver interface.
public protocol FileDialogDriver: Sendable {
  func showOpenPanel(_ spec: OpenDialogSpec) async -> FileDialogResult
  func showSavePanel(_ spec: SaveDialogSpec) async -> FileDialogResult
}

/// Factory creating the default platform-appropriate `FileDialogDriver`.
public enum FileDialogDriverFactory {
  public static func makeDefault() -> any FileDialogDriver {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      return MacFileDialogDriver()
    #elseif os(Linux)
      return LinuxFileDialogDriver()
    #elseif os(Windows)
      return Win32FileDialogDriver()
    #else
      return UnsupportedFileDialogDriver()
    #endif
  }
}

/// Honest `FileDialogDriver` for platforms without a native file-dialog implementation.
public struct UnsupportedFileDialogDriver: FileDialogDriver, Sendable {
  public let reason: String

  public init(reason: String = "Native file dialogs are not supported on this platform") {
    self.reason = reason
  }

  public func showOpenPanel(_: OpenDialogSpec) async -> FileDialogResult {
    .unavailable(reason)
  }

  public func showSavePanel(_: SaveDialogSpec) async -> FileDialogResult {
    .unavailable(reason)
  }
}

/// Deterministic mock `FileDialogDriver` for headless tests across all platforms.
public final class MockFileDialogDriver: FileDialogDriver, Sendable {
  private struct Storage: Sendable {
    var openQueue: [FileDialogResult] = []
    var saveQueue: [FileDialogResult] = []
    var defaultOpenResult: FileDialogResult = .cancelled
    var defaultSaveResult: FileDialogResult = .cancelled
    var recordedOpenSpecs: [OpenDialogSpec] = []
    var recordedSaveSpecs: [SaveDialogSpec] = []
  }

  private let storage = Mutex(Storage())

  public init(
    defaultOpenResult: FileDialogResult = .cancelled,
    defaultSaveResult: FileDialogResult = .cancelled
  ) {
    storage.withLock { current in
      current.defaultOpenResult = defaultOpenResult
      current.defaultSaveResult = defaultSaveResult
    }
  }

  public var recordedOpenSpecs: [OpenDialogSpec] { storage.withLock { $0.recordedOpenSpecs } }
  public var recordedSaveSpecs: [SaveDialogSpec] { storage.withLock { $0.recordedSaveSpecs } }

  public func enqueueOpenResult(_ result: FileDialogResult) {
    storage.withLock { $0.openQueue.append(result) }
  }

  public func enqueueSaveResult(_ result: FileDialogResult) {
    storage.withLock { $0.saveQueue.append(result) }
  }

  public func showOpenPanel(_ spec: OpenDialogSpec) async -> FileDialogResult {
    storage.withLock { current in
      current.recordedOpenSpecs.append(spec)
      if !current.openQueue.isEmpty {
        return current.openQueue.removeFirst()
      }
      return current.defaultOpenResult
    }
  }

  public func showSavePanel(_ spec: SaveDialogSpec) async -> FileDialogResult {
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
  public let driver: any FileDialogDriver

  public init(driver: any FileDialogDriver = FileDialogDriverFactory.makeDefault()) {
    self.driver = driver
  }

  public func open(_ spec: OpenDialogSpec) async -> FileDialogResult {
    await driver.showOpenPanel(spec)
  }

  public func save(_ spec: SaveDialogSpec) async -> FileDialogResult {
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
    let filters = clean.isEmpty ? [] : [FileDialogFilter(name: "Files", extensions: clean)]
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
