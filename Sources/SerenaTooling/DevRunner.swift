public import ArgumentParser

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#elseif os(Windows)
  private import WinSDK
#endif

/// `ArgumentParser` option group for `serena dev`.
public struct DevCLIOptions: ParsableArguments, Sendable {
  @Option(
    name: .customLong("product"),
    help: ArgumentHelp("Executable product to build (default: auto-detect).", valueName: "name")
  )
  public var product: String?

  @Option(
    name: .customLong("package-path"),
    help: ArgumentHelp("SwiftPM package root directory (default: .).", valueName: "dir")
  )
  public var packagePath: String?

  @Option(
    name: .customLong("watch"),
    parsing: .singleValue,
    help: ArgumentHelp("Path to watch for edits (repeatable; default: Sources).", valueName: "path")
  )
  public var watchPaths: [String] = []

  @Option(
    name: .customLong("tokens"),
    help: ArgumentHelp("Theme token JSON file for live hot-reload.", valueName: "path")
  )
  public var tokensPath: String?

  @Option(
    name: .customLong("inspector-sock"),
    help: ArgumentHelp(
      "Unix socket path (default: <tmp>/serena-dev-<pid>.sock).",
      valueName: "path"
    )
  )
  public var inspectorSocketPath: String?

  @Option(
    name: .customLong("poll-ms"),
    help: ArgumentHelp(
      "Source scan interval in ms, clamped 50...5000 (default: 250).",
      valueName: "ms"
    )
  )
  public var pollIntervalMs: String?

  @Flag(
    name: .customLong("once"),
    help: "Build and run a single launch cycle without watching."
  )
  public var once: Bool = false

  @Flag(
    name: .customLong("dry-run"),
    help: "Print resolved dev plan without building or launching."
  )
  public var dryRun: Bool = false

  @Argument(
    parsing: .postTerminator,
    help: "Application arguments forwarded after '--'."
  )
  public var passThroughArguments: [String] = []

  public init() {}

  /// Validates and converts these parsed flags into a `DevOptions` value.
  public func toDevOptions() throws(PackageError) -> DevOptions {
    var options = DevOptions()
    options.product = try Self.nonEmpty(product, flag: "--product")
    if let rawPackage = try Self.nonEmpty(packagePath, flag: "--package-path") {
      options.packagePath = rawPackage
    }
    if !watchPaths.isEmpty {
      var validatedWatch: [String] = []
      validatedWatch.reserveCapacity(watchPaths.count)
      for path in watchPaths {
        guard !path.isEmpty else {
          throw .emptyValue(flag: "--watch")
        }
        validatedWatch.append(path)
      }
      options.watchPaths = validatedWatch
    }
    options.tokensPath = try Self.nonEmpty(tokensPath, flag: "--tokens")
    if let rawSocket = try Self.nonEmpty(inspectorSocketPath, flag: "--inspector-sock") {
      options.inspectorSocketPath = rawSocket
    }
    if let rawPoll = try Self.nonEmpty(pollIntervalMs, flag: "--poll-ms") {
      guard let parsed = Int(rawPoll) else {
        throw .invalidConfiguration("Invalid --poll-ms '\(rawPoll)'; expected an integer")
      }
      options.pollIntervalMs = DevOptions.clampPollInterval(parsed)
    }
    options.passThroughArguments = passThroughArguments
    options.once = once
    options.dryRun = dryRun
    try options.validate()
    return options
  }

  private static func nonEmpty(
    _ value: String?,
    flag: String
  ) throws(PackageError) -> String? {
    guard let value else { return nil }
    guard !value.isEmpty else {
      throw .emptyValue(flag: flag)
    }
    return value
  }
}

/// Configuration for `serena dev` and `DevRunner`.
public struct DevOptions: Sendable, Equatable {
  public static let minPollIntervalMs: Int = 50
  public static let maxPollIntervalMs: Int = 5_000
  public static let defaultPollIntervalMs: Int = 250

  public var product: String?
  public var packagePath: String
  public var watchPaths: [String]
  public var tokensPath: String?
  public var inspectorSocketPath: String
  public var pollIntervalMs: Int
  public var passThroughArguments: [String]
  public var once: Bool
  public var dryRun: Bool
  public var showHelp: Bool

  public init(
    product: String? = nil,
    packagePath: String = ".",
    watchPaths: [String] = ["Sources"],
    tokensPath: String? = nil,
    inspectorSocketPath: String? = nil,
    pollIntervalMs: Int = defaultPollIntervalMs,
    passThroughArguments: [String] = [],
    once: Bool = false,
    dryRun: Bool = false,
    showHelp: Bool = false
  ) {
    self.product = product
    self.packagePath = packagePath
    self.watchPaths = watchPaths.isEmpty ? ["Sources"] : watchPaths
    self.tokensPath = tokensPath
    self.inspectorSocketPath = inspectorSocketPath ?? Self.defaultInspectorSocketPath()
    self.pollIntervalMs = Self.clampPollInterval(pollIntervalMs)
    self.passThroughArguments = passThroughArguments
    self.once = once
    self.dryRun = dryRun
    self.showHelp = showHelp
  }

  /// Returns a process-unique Unix domain socket path for the live dev inspector.
  public static func defaultInspectorSocketPath() -> String {
    PackageFileSystem.joinPath(
      POSIXFileIO.temporaryDirectory,
      "serena-dev-\(POSIXFileIO.currentProcessID()).sock"
    )
  }

  /// Clamps `milliseconds` into `50...5000`.
  public static func clampPollInterval(_ milliseconds: Int) -> Int {
    min(max(milliseconds, Self.minPollIntervalMs), Self.maxPollIntervalMs)
  }

  /// Parses CLI arguments via `DevCLIOptions` (`ArgumentParser`) and validates all fields.
  public static func parse(_ arguments: [String]) throws(PackageError) -> DevOptions {
    let parsed: DevCLIOptions
    do {
      parsed = try DevCLIOptions.parse(arguments)
    } catch {
      if error is CleanExit || DevCLIOptions.exitCode(for: error).isSuccess {
        return DevOptions(showHelp: true)
      }
      throw ArgumentParserErrorMapper.packageError(from: error, type: DevCLIOptions.self)
    }
    return try parsed.toDevOptions()
  }

  /// Validates configured identifiers, paths, and poll interval.
  public func validate() throws(PackageError) {
    if let product {
      try PackageOptions.validateSafeName(product, field: "product name")
    }
    try PackageOptions.validateFilePath(packagePath, field: "package")
    guard !watchPaths.isEmpty else {
      throw .invalidConfiguration("At least one --watch path is required")
    }
    for path in watchPaths {
      try PackageOptions.validateFilePath(path, field: "watch")
    }
    if let tokensPath {
      try PackageOptions.validateFilePath(tokensPath, field: "tokens")
    }
    try PackageOptions.validateFilePath(inspectorSocketPath, field: "inspector socket")
  }
}

/// Partitioned filesystem delta classifying live token edits separately from Swift source edits.
public struct SourceChangeSet: Sendable, Equatable {
  public let tokenFileChanged: Bool
  public let swiftFilesChanged: [String]

  public init(tokenFileChanged: Bool = false, swiftFilesChanged: [String] = []) {
    self.tokenFileChanged = tokenFileChanged
    self.swiftFilesChanged = swiftFilesChanged
  }

  public var hasChanges: Bool {
    tokenFileChanged || !swiftFilesChanged.isEmpty
  }

  public var requiresRebuild: Bool {
    !swiftFilesChanged.isEmpty
  }
}

/// Pure-POSIX recursive `.swift` and `.json` modification-time and size snapshot.
public struct SourceTreeSnapshot: Sendable, Equatable {
  public static let ignoredDirectories: Set<String> = [
    ".build",
    ".git",
    ".serena-dist",
    ".swiftpm",
  ]

  public let entries: [String: POSIXFileStat]

  public init(entries: [String: POSIXFileStat] = [:]) {
    self.entries = entries
  }

  /// Scans `roots` recursively for `.swift` and `.json` regular files, ignoring build and VCS dirs.
  public static func capture(
    roots: [String],
    baseDirectory: String = "."
  ) -> SourceTreeSnapshot {
    var collected: [String: POSIXFileStat] = [:]
    for root in roots {
      let resolved = Self.resolveRootPath(root, baseDirectory: baseDirectory)
      Self.scanPath(resolved, depth: 0, into: &collected)
    }
    return SourceTreeSnapshot(entries: collected)
  }

  /// Computes a deterministic `SourceChangeSet` comparing `previous` against `current`.
  public static func diff(
    from previous: SourceTreeSnapshot,
    to current: SourceTreeSnapshot
  ) -> SourceChangeSet {
    var allPaths = Set(previous.entries.keys)
    allPaths.formUnion(current.entries.keys)

    var tokenChanged = false
    var changedSwiftFiles: [String] = []
    for path in allPaths.sorted() {
      guard previous.entries[path] != current.entries[path] else {
        continue
      }
      let lowered = path.lowercased()
      if lowered.hasSuffix(".swift") {
        changedSwiftFiles.append(path)
      } else if lowered.hasSuffix(".json") {
        tokenChanged = true
      }
    }
    return SourceChangeSet(tokenFileChanged: tokenChanged, swiftFilesChanged: changedSwiftFiles)
  }

  private static func resolveRootPath(_ root: String, baseDirectory: String) -> String {
    if Self.isAbsolutePath(root) {
      return root
    }
    var trimmed = root
    while trimmed.hasPrefix("./") {
      trimmed = String(trimmed.dropFirst(2))
    }
    if trimmed.isEmpty || trimmed == "." {
      return baseDirectory
    }
    return PackageFileSystem.joinPath(baseDirectory, trimmed)
  }

  private static func isAbsolutePath(_ path: String) -> Bool {
    if path.hasPrefix("/") || path.hasPrefix("\\") {
      return true
    }
    let bytes = Array(path.utf8)
    if bytes.count >= 2 && bytes[1] == 0x3A {
      let first = bytes[0]
      return (first >= 0x41 && first <= 0x5A) || (first >= 0x61 && first <= 0x7A)
    }
    return false
  }

  private static func scanPath(
    _ path: String,
    depth: Int,
    into entries: inout [String: POSIXFileStat]
  ) {
    guard depth < 32 else { return }
    let baseName = PackageFileSystem.lastPathComponent(of: path)
    if Self.ignoredDirectories.contains(baseName) {
      return
    }
    if PackageFileSystem.isRegularFile(at: path) {
      let lowered = baseName.lowercased()
      if lowered.hasSuffix(".swift") || lowered.hasSuffix(".json"),
        let stamp = PackageFileSystem.fileModificationSnapshot(at: path)
      {
        entries[path] = stamp
      }
      return
    }
    guard PackageFileSystem.isDirectory(at: path),
      let children = try? PackageFileSystem.contentsOfDirectory(at: path)
    else {
      return
    }
    for child in children {
      if Self.ignoredDirectories.contains(child) {
        continue
      }
      Self.scanPath(PackageFileSystem.joinPath(path, child), depth: depth + 1, into: &entries)
    }
  }
}

extension AppPackager {
  /// Detects the sole executable product in `packagePath` via `swift package dump-package`.
  public static func detectSingleExecutableProduct(
    in packagePath: String
  ) async throws(PackageError) -> String {
    let dump = try await PackageCommandRunner.run(
      "swift",
      arguments: ["package", "--package-path", packagePath, "dump-package"]
    )
    let executables = try Self.parseExecutableProducts(fromDumpPackageJSON: dump.stdout)
    if executables.isEmpty {
      throw .noExecutableProduct(packagePath: packagePath)
    }
    if executables.count > 1 {
      throw .ambiguousExecutableProducts(products: executables)
    }
    let detected = executables[0]
    try PackageOptions.validateSafeName(detected, field: "product name")
    return detected
  }
}

extension PackageFileSystem {
  /// Returns high-resolution modification time and byte size for `path`, or `nil` if unavailable.
  internal static func fileModificationSnapshot(at path: String) -> POSIXFileStat? {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      return POSIXFileIO.fileStat(at: path)
    #elseif os(Windows)
      return Self.windowsFileModificationSnapshot(at: path)
    #else
      return nil
    #endif
  }

  /// Removes a stale Unix domain socket file at `path` without touching regular files or dirs.
  internal static func removeSocketIfPresent(at path: String) {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      guard POSIXFileIO.isValidPath(path) else { return }
      var info = stat()
      let status = path.withCString { cPath in
        unsafe lstat(cPath, &info)
      }
      if status == 0 && (UInt32(info.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFSOCK) {
        POSIXFileIO.removeIfExists(at: path)
      }
    #elseif os(Windows)
      guard POSIXFileIO.isValidPath(path) else { return }
      let attrs = path.withCString(encodedAs: UTF16.self) { wide in
        unsafe GetFileAttributesW(wide)
      }
      guard attrs != INVALID_FILE_ATTRIBUTES,
        (attrs & DWORD(FILE_ATTRIBUTE_REPARSE_POINT)) != 0,
        (attrs & DWORD(FILE_ATTRIBUTE_DIRECTORY)) == 0
      else {
        return
      }
      var findData = WIN32_FIND_DATAW()
      let rawHandle = path.withCString(encodedAs: UTF16.self) { wide in
        unsafe FindFirstFileW(wide, &findData)
      }
      if let handle = unsafe rawHandle, unsafe handle != INVALID_HANDLE_VALUE {
        _ = unsafe FindClose(handle)
        if findData.dwReserved0 == DWORD(0x8000_0023) {
          POSIXFileIO.removeIfExists(at: path)
        }
      }
    #endif
  }

  #if os(Windows)
    private static func windowsFileModificationSnapshot(at path: String) -> POSIXFileStat? {
      POSIXFileIO.fileStat(at: path)
    }
  #endif
}
