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

  /// Formatted CLI help text describing all `serena dev` options.
  public static let usageText: String = """
    Usage: serena dev [options] [-- <app-arguments>...]

    Build, launch, and hot-reload a Serena application during local development.

    Options:
      --product <name>         Executable product to build (default: auto-detect)
      --package-path <dir>     SwiftPM package root directory (default: .)
      --watch <path>           Path to watch for edits (repeatable; default: Sources)
      --tokens <path>          Theme token JSON file for live hot-reload
      --inspector-sock <path>  Unix socket path (default: /tmp/serena-dev-<pid>.sock)
      --poll-ms <ms>           Source scan interval in ms, clamped 50...5000 (default: 250)
      --once                   Build and run a single launch cycle without watching
      --dry-run                Print resolved dev plan without building or launching
      -h, --help               Show this help message and exit
    """

  /// Parses CLI arguments passed after `serena dev`.
  public static func parse(_ arguments: [String]) throws(PackageError) -> DevOptions {
    var options = DevOptions()
    var customWatchPaths: [String] = []
    var index = 0

    while index < arguments.count {
      let token = arguments[index]
      index += 1
      if token == "--" {
        options.passThroughArguments = Array(arguments[index...])
        break
      }
      let (flag, inlineValue) = Self.splitFlag(token)
      try Self.applyFlag(
        flag,
        inlineValue: inlineValue,
        tokens: arguments,
        index: &index,
        watchPaths: &customWatchPaths,
        into: &options
      )
    }

    if !customWatchPaths.isEmpty {
      options.watchPaths = customWatchPaths
    }
    if !options.showHelp {
      try options.validate()
    }
    return options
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

  private static func applyFlag(
    _ flag: String,
    inlineValue: String?,
    tokens: [String],
    index: inout Int,
    watchPaths: inout [String],
    into options: inout DevOptions
  ) throws(PackageError) {
    switch flag {
    case "--help", "-h":
      try Self.rejectInlineValue(flag: flag, inlineValue: inlineValue)
      options.showHelp = true
    case "--once":
      try Self.rejectInlineValue(flag: flag, inlineValue: inlineValue)
      options.once = true
    case "--dry-run":
      try Self.rejectInlineValue(flag: flag, inlineValue: inlineValue)
      options.dryRun = true
    case "--product":
      options.product = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
    case "--package-path":
      options.packagePath = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
    case "--watch":
      let path = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
      watchPaths.append(path)
    case "--tokens":
      options.tokensPath = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
    case "--inspector-sock":
      options.inspectorSocketPath = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
    case "--poll-ms":
      let raw = try Self.consumeValue(
        flag: flag, inlineValue: inlineValue, tokens: tokens, index: &index
      )
      guard let parsed = Int(raw) else {
        throw .invalidConfiguration("Invalid --poll-ms '\(raw)'; expected an integer")
      }
      options.pollIntervalMs = Self.clampPollInterval(parsed)
    default:
      if flag.hasPrefix("-") {
        throw .unknownFlag(flag)
      }
      throw .unexpectedArgument(flag)
    }
  }

  private static func splitFlag(_ token: String) -> (flag: String, inlineValue: String?) {
    guard token.hasPrefix("--"), let eqIndex = token.firstIndex(of: "=") else {
      return (token, nil)
    }
    return (String(token[..<eqIndex]), String(token[token.index(after: eqIndex)...]))
  }

  private static func consumeValue(
    flag: String,
    inlineValue: String?,
    tokens: [String],
    index: inout Int
  ) throws(PackageError) -> String {
    let raw: String
    if let inlineValue {
      raw = inlineValue
    } else {
      guard index < tokens.count else {
        throw .missingValue(flag: flag)
      }
      raw = tokens[index]
      index += 1
    }
    guard !raw.isEmpty else {
      throw .emptyValue(flag: flag)
    }
    return raw
  }

  private static func rejectInlineValue(
    flag: String,
    inlineValue: String?
  ) throws(PackageError) {
    if inlineValue != nil {
      throw .unknownFlag("\(flag)=...")
    }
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
