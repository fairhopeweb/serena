public import ArgumentParser
private import SerenaInspector
private import SystemPackage
private import _NIOFileSystem

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

/// Filesystem watch backend used by `serena dev` and `DevRunner`.
public enum DevWatchMode: String, Sendable, Equatable, CaseIterable {
  case native
  case poll
}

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
      "Unix socket path (default: <package-path>/.serena/dev.sock).",
      valueName: "path"
    )
  )
  public var inspectorSocketPath: String?

  @Option(
    name: .customLong("inspector-tcp"),
    help: ArgumentHelp(
      "Optional loopback TCP endpoint (PORT or loopback host:PORT) for live inspector RPCs.",
      valueName: "endpoint"
    )
  )
  public var inspectorTCPPort: String?

  @Option(
    name: .customLong("watch-mode"),
    help: ArgumentHelp(
      "Watch backend: 'native' (OS kernel watcher, default) or 'poll'.",
      valueName: "mode"
    )
  )
  public var watchMode: String?

  @Option(
    name: .customLong("poll-ms"),
    help: ArgumentHelp(
      "Source scan interval in ms for poll/fallback mode, clamped 50...5000 (default: 250).",
      valueName: "ms"
    )
  )
  public var pollIntervalMs: String?

  @Option(
    name: .customLong("traits"),
    parsing: .singleValue,
    help: ArgumentHelp(
      "Comma-separated SwiftPM package traits to enable (repeatable).",
      valueName: "list"
    )
  )
  public var traits: [String] = []

  @Flag(
    name: .customLong("disable-default-traits"),
    help: "Pass --disable-default-traits to SwiftPM debug builds."
  )
  public var disableDefaultTraits: Bool = false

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
    let resolvedProduct = try Self.nonEmpty(product, flag: "--product")
    let resolvedPackage = try Self.nonEmpty(packagePath, flag: "--package-path") ?? "."
    var resolvedWatch = ["Sources"]
    if !watchPaths.isEmpty {
      resolvedWatch = []
      resolvedWatch.reserveCapacity(watchPaths.count)
      for path in watchPaths {
        guard !path.isEmpty else {
          throw .emptyValue(flag: "--watch")
        }
        resolvedWatch.append(path)
      }
    }
    let resolvedTokens = try Self.nonEmpty(tokensPath, flag: "--tokens")
    let resolvedSocket = try Self.nonEmpty(inspectorSocketPath, flag: "--inspector-sock")
    let resolvedTCPHost: String?
    let resolvedTCPPort: Int?
    if let rawTCP = try Self.nonEmpty(inspectorTCPPort, flag: "--inspector-tcp") {
      do {
        let (host, port) = try InspectorTransport.parseLoopbackTCP(rawTCP, allowZeroPort: true)
        resolvedTCPHost = host
        resolvedTCPPort = port
      } catch {
        throw .invalidConfiguration("Invalid --inspector-tcp '\(rawTCP)': \(error)")
      }
    } else {
      resolvedTCPHost = nil
      resolvedTCPPort = nil
    }
    let resolvedWatchMode: DevWatchMode
    if let rawMode = try Self.nonEmpty(watchMode, flag: "--watch-mode") {
      guard let parsed = DevWatchMode(rawValue: rawMode.lowercased()) else {
        throw .invalidConfiguration(
          "Invalid --watch-mode '\(rawMode)'; expected 'native' or 'poll'"
        )
      }
      resolvedWatchMode = parsed
    } else {
      resolvedWatchMode = .native
    }
    let resolvedPoll: Int
    if let rawPoll = try Self.nonEmpty(pollIntervalMs, flag: "--poll-ms") {
      guard let parsed = Int(rawPoll) else {
        throw .invalidConfiguration("Invalid --poll-ms '\(rawPoll)'; expected an integer")
      }
      resolvedPoll = DevOptions.clampPollInterval(parsed)
    } else {
      resolvedPoll = DevOptions.defaultPollIntervalMs
    }
    let resolvedTraits = traits.isEmpty ? [] : try PackageOptions.parseTraitsList(traits)

    let options = DevOptions(
      product: resolvedProduct,
      packagePath: resolvedPackage,
      watchPaths: resolvedWatch,
      tokensPath: resolvedTokens,
      inspectorSocketPath: resolvedSocket,
      inspectorTCPHost: resolvedTCPHost,
      inspectorTCPPort: resolvedTCPPort,
      watchMode: resolvedWatchMode,
      pollIntervalMs: resolvedPoll,
      traits: resolvedTraits,
      disableDefaultTraits: disableDefaultTraits,
      passThroughArguments: passThroughArguments,
      once: once,
      dryRun: dryRun
    )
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
  public static let maxUnixSocketPathBytes: Int = 100

  public var product: String?
  public var packagePath: String
  public var watchPaths: [String]
  public var tokensPath: String?
  public var inspectorSocketPath: String
  public var inspectorTCPHost: String?
  public var inspectorTCPPort: Int?
  public var watchMode: DevWatchMode
  public var pollIntervalMs: Int
  public var traits: [String]
  public var disableDefaultTraits: Bool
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
    inspectorTCPHost: String? = nil,
    inspectorTCPPort: Int? = nil,
    watchMode: DevWatchMode = .native,
    pollIntervalMs: Int = defaultPollIntervalMs,
    traits: [String] = [],
    disableDefaultTraits: Bool = false,
    passThroughArguments: [String] = [],
    once: Bool = false,
    dryRun: Bool = false,
    showHelp: Bool = false
  ) {
    self.product = product
    self.packagePath = packagePath
    self.watchPaths = watchPaths.isEmpty ? ["Sources"] : watchPaths
    self.tokensPath = tokensPath
    self.inspectorSocketPath =
      inspectorSocketPath ?? Self.defaultInspectorSocketPath(forPackagePath: packagePath)
    self.inspectorTCPHost = inspectorTCPHost
    self.inspectorTCPPort = inspectorTCPPort
    self.watchMode = watchMode
    self.pollIntervalMs = Self.clampPollInterval(pollIntervalMs)
    self.traits = traits
    self.disableDefaultTraits = disableDefaultTraits
    self.passThroughArguments = passThroughArguments
    self.once = once
    self.dryRun = dryRun
    self.showHelp = showHelp
  }

  /// Returns a workspace-local `<packagePath>/.serena/dev.sock` path (staying inside SwiftPM's
  /// package sandbox), falling back to `/tmp/serena-dev-<hash>.sock` whenever the Unix socket
  /// path would exceed 100 UTF-8 bytes.
  public static func defaultInspectorSocketPath(
    forPackagePath packagePath: String = "."
  ) -> String {
    let normalizedRoot = Self.normalizedPackagePath(packagePath)
    let candidate = PackageFileSystem.joinPath(
      PackageFileSystem.joinPath(normalizedRoot, ".serena"),
      "dev.sock"
    )
    if candidate.utf8.count <= Self.maxUnixSocketPathBytes {
      return candidate
    }
    let hash = Self.fnv1a64Hex(normalizedRoot)
    #if os(Windows)
      return PackageFileSystem.joinPath(
        POSIXFileIO.temporaryDirectory,
        "serena-dev-\(hash).sock"
      )
    #else
      return "/tmp/serena-dev-\(hash).sock"
    #endif
  }

  internal static func normalizedPackagePath(_ packagePath: String) -> String {
    let path = URL(fileURLWithPath: packagePath).standardizedFileURL.path
    if path.count > 1 && path.hasSuffix("/") {
      return String(path.dropLast())
    }
    return path
  }

  private static func fnv1a64Hex(_ input: String) -> String {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in input.utf8 {
      hash ^= UInt64(byte)
      hash &*= 0x0000_0100_0000_01b3
    }
    let hex = String(hash, radix: 16, uppercase: false)
    if hex.count >= 16 {
      return hex
    }
    return String(repeating: "0", count: 16 - hex.count) + hex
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
    ".serena",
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

  /// Scans `roots` asynchronously via `_NIOFileSystem` off Swift's cooperative thread pool.
  public static func captureAsync(
    roots: [String],
    baseDirectory: String = "."
  ) async -> SourceTreeSnapshot {
    var collected: [String: POSIXFileStat] = [:]
    for root in roots {
      if Task.isCancelled {
        break
      }
      let resolved = Self.resolveRootPath(root, baseDirectory: baseDirectory)
      await Self.scanPathAsync(resolved, depth: 0, into: &collected)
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
      guard !Self.statsMatch(previous.entries[path], current.entries[path]) else {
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

  private static func statsMatch(_ lhs: POSIXFileStat?, _ rhs: POSIXFileStat?) -> Bool {
    switch (lhs, rhs) {
    case (let a?, let b?):
      return a.size == b.size
        && a.modificationTime.isFinite
        && b.modificationTime.isFinite
        && abs(a.modificationTime - b.modificationTime) <= 1e-6
    case (nil, nil):
      return true
    default:
      return false
    }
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

  private static func scanPathAsync(
    _ path: String,
    depth: Int,
    into entries: inout [String: POSIXFileStat]
  ) async {
    guard depth < 32, !Task.isCancelled, POSIXFileIO.isValidPath(path) else {
      return
    }
    let baseName = PackageFileSystem.lastPathComponent(of: path)
    if Self.ignoredDirectories.contains(baseName) {
      return
    }
    guard
      let info = try? await FileSystem.shared.info(
        forFileAt: FilePath(path),
        infoAboutSymbolicLink: false
      )
    else {
      return
    }
    if info.type == .regular {
      let lowered = baseName.lowercased()
      if lowered.hasSuffix(".swift") || lowered.hasSuffix(".json") {
        let mtime =
          Double(info.lastDataModificationTime.seconds)
          + Double(info.lastDataModificationTime.nanoseconds) * 1e-9
        entries[path] = POSIXFileStat(modificationTime: mtime, size: info.size)
      }
      return
    }
    guard info.type == .directory else {
      return
    }
    let children: [String] =
      (try? await FileSystem.shared.withDirectoryHandle(atPath: FilePath(path)) { dir in
        var names: [String] = []
        for try await entry in dir.listContents(recursive: false) {
          let name = entry.name.string
          if !Self.ignoredDirectories.contains(name) {
            names.append(name)
          }
        }
        return names.sorted()
      }) ?? []
    for child in children {
      await Self.scanPathAsync(
        PackageFileSystem.joinPath(path, child),
        depth: depth + 1,
        into: &entries
      )
    }
  }
}
