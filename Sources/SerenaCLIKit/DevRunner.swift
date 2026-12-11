package import ArgumentParser
private import SerenaFileWatching
private import SerenaInspector
package import SerenaTesting

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

/// Filesystem watch backend used by `serena dev` and `DevRunner`.
package enum DevWatchMode: String, Sendable, Equatable, CaseIterable, ExpressibleByArgument {
  case native
  case poll

  package init?(argument: String) {
    self.init(rawValue: argument.lowercased())
  }
}

/// `ArgumentParser` option group for `serena dev`.
package struct DevCLIOptions: ParsableArguments, Sendable {
  @Option(
    name: .customLong("product"),
    help: ArgumentHelp("Executable product to build (default: auto-detect).", valueName: "name")
  )
  package var product: String?

  @Option(
    name: .customLong("package-path"),
    help: ArgumentHelp("SwiftPM package root directory (default: .).", valueName: "dir")
  )
  package var packagePath: String?

  @Option(
    name: .customLong("watch"),
    parsing: .singleValue,
    help: ArgumentHelp("Path to watch for edits (repeatable; default: Sources).", valueName: "path")
  )
  package var watchPaths: [String] = []

  @Option(
    name: .customLong("tokens"),
    help: ArgumentHelp("Theme token JSON file for live hot-reload.", valueName: "path")
  )
  package var tokensPath: String?

  @Option(
    name: .customLong("inspector-sock"),
    help: ArgumentHelp(
      "Unix socket path (default: <package-path>/.serena/dev.sock).",
      valueName: "path"
    )
  )
  package var inspectorSocketPath: String?

  @Option(
    name: .customLong("inspector-tcp"),
    help: ArgumentHelp(
      "Optional loopback TCP endpoint (PORT or loopback host:PORT) for live inspector RPCs.",
      valueName: "endpoint"
    ),
    transform: Self.parseLoopbackTCP
  )
  package var inspectorTCP: (host: String, port: Int)?

  @Option(
    name: .customLong("watch-mode"),
    help: ArgumentHelp(
      "Watch backend: 'native' (OS kernel watcher, default) or 'poll'.",
      valueName: "mode"
    )
  )
  package var watchMode: DevWatchMode?

  @Option(
    name: .customLong("poll-ms"),
    help: ArgumentHelp(
      "Source scan interval in ms for poll/fallback mode, clamped 50...5000 (default: 250).",
      valueName: "ms"
    )
  )
  package var pollIntervalMs: Int?

  @Option(
    name: .customLong("traits"),
    parsing: .singleValue,
    help: ArgumentHelp(
      "Comma-separated SwiftPM package traits to enable (repeatable).",
      valueName: "list"
    )
  )
  package var traits: [String] = []

  @Flag(
    name: .customLong("disable-default-traits"),
    help: "Pass --disable-default-traits to SwiftPM debug builds."
  )
  package var disableDefaultTraits: Bool = false

  @Flag(
    name: .customLong("once"),
    help: "Build and run a single launch cycle without watching."
  )
  package var once: Bool = false

  @Flag(
    name: .customLong("dry-run"),
    help: "Print resolved dev plan without building or launching."
  )
  package var dryRun: Bool = false

  @Argument(
    parsing: .postTerminator,
    help: "Application arguments forwarded after '--'."
  )
  package var passThroughArguments: [String] = []

  package init() {}

  /// Validates and converts these parsed flags into a `DevOptions` value.
  package func toDevOptions() throws(PackageError) -> DevOptions {
    let resolvedProduct = try Self.nonEmpty(product, flag: "--product")
    let resolvedPackage = try Self.nonEmpty(packagePath, flag: "--package-path") ?? "."
    guard !watchPaths.contains("") else { throw .emptyValue(flag: "--watch") }
    let resolvedTokens = try Self.nonEmpty(tokensPath, flag: "--tokens")
    let resolvedSocket = try Self.nonEmpty(inspectorSocketPath, flag: "--inspector-sock")
    let resolvedTraits = traits.isEmpty ? [] : try PackageOptions.parseTraitsList(traits)

    let options = DevOptions(
      product: resolvedProduct,
      packagePath: resolvedPackage,
      watchPaths: watchPaths,
      tokensPath: resolvedTokens,
      inspectorSocketPath: resolvedSocket,
      inspectorTCPHost: inspectorTCP?.host,
      inspectorTCPPort: inspectorTCP?.port,
      watchMode: watchMode ?? .native,
      pollIntervalMs: pollIntervalMs ?? NativeFileWatcher.defaultPollIntervalMs,
      traits: resolvedTraits,
      disableDefaultTraits: disableDefaultTraits,
      passThroughArguments: passThroughArguments,
      once: once,
      dryRun: dryRun
    )
    try options.validate()
    return options
  }

  internal static func parseLoopbackTCP(
    _ value: String
  ) throws(PackageError) -> (host: String, port: Int) {
    guard !value.isEmpty else { throw .emptyValue(flag: "--inspector-tcp") }
    do {
      return try InspectorTransport.parseLoopbackTCP(value, allowZeroPort: true)
    } catch {
      throw .invalidConfiguration("Invalid --inspector-tcp '\(value)': \(error)")
    }
  }
}

extension DevCLIOptions: CLIOptionGroup {
  internal static let diagnostics = CLIOptionDiagnostics(
    options: [
      "--product", "--package-path", "--watch", "--tokens", "--inspector-sock",
      "--inspector-tcp", "--watch-mode", "--poll-ms", "--traits",
    ],
    flags: ["--disable-default-traits", "--once", "--dry-run"],
    passthrough: true,
    parseTCP: DevCLIOptions.parseLoopbackTCP
  )
}

/// Configuration for `serena dev` and `DevRunner`.
package struct DevOptions: Sendable, Equatable {
  package static let maxUnixSocketPathBytes: Int = 100

  package var product: String?
  package var packagePath: String
  package var watchPaths: [String]
  package var tokensPath: String?
  package var inspectorSocketPath: String
  package var inspectorTCPHost: String?
  package var inspectorTCPPort: Int?
  package var watchMode: DevWatchMode
  package var pollIntervalMs: Int
  package var traits: [String]
  package var disableDefaultTraits: Bool
  package var passThroughArguments: [String]
  package var once: Bool
  package var dryRun: Bool
  package var showHelp: Bool

  package init(
    product: String? = nil,
    packagePath: String = ".",
    watchPaths: [String] = ["Sources"],
    tokensPath: String? = nil,
    inspectorSocketPath: String? = nil,
    inspectorTCPHost: String? = nil,
    inspectorTCPPort: Int? = nil,
    watchMode: DevWatchMode = .native,
    pollIntervalMs: Int = NativeFileWatcher.defaultPollIntervalMs,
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
    self.pollIntervalMs = NativeFileWatcher.clampPollInterval(pollIntervalMs)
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
  package static func defaultInspectorSocketPath(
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

  /// Parses CLI arguments via `DevCLIOptions` (`ArgumentParser`) and validates all fields.
  package static func parse(_ arguments: [String]) throws(PackageError) -> DevOptions {
    guard let parsed = try DevCLIOptions.parseOptions(arguments) else {
      return DevOptions(showHelp: true)
    }
    return try parsed.toDevOptions()
  }
}

/// Partitioned filesystem delta classifying live token edits separately from Swift source edits.
package struct SourceChangeSet: Sendable, Equatable {
  package let tokenFileChanged: Bool
  package let swiftFilesChanged: [String]

  package init(tokenFileChanged: Bool = false, swiftFilesChanged: [String] = []) {
    self.tokenFileChanged = tokenFileChanged
    self.swiftFilesChanged = swiftFilesChanged
  }

  package var hasChanges: Bool {
    tokenFileChanged || !swiftFilesChanged.isEmpty
  }

  package var requiresRebuild: Bool {
    !swiftFilesChanged.isEmpty
  }
}

/// Recursive `.swift` and `.json` snapshot of file identity, modification time and size.
package struct SourceTreeSnapshot: Sendable, Equatable {
  package static let ignoredDirectories: Set<String> = [
    ".build",
    ".git",
    ".serena",
    ".serena-dist",
    ".swiftpm",
  ]

  package let entries: [String: POSIXFileStat]

  package init(entries: [String: POSIXFileStat] = [:]) {
    self.entries = entries
  }

  /// Scans `roots` recursively for `.swift` and `.json` regular files, ignoring build and VCS dirs.
  package static func capture(
    roots: [String],
    baseDirectory: String = "."
  ) -> SourceTreeSnapshot {
    var collected: [String: POSIXFileStat] = [:]
    var visited: Set<String> = []
    for root in roots {
      if Task.isCancelled { break }
      let resolved = WatchPath.resolveRoot(root, baseDirectory: baseDirectory)
      Self.scanPath(resolved, depth: 0, visited: &visited, into: &collected)
    }
    return SourceTreeSnapshot(entries: collected)
  }

  /// Scans `roots` on the concurrent executor with cooperative cancellation during traversal.
  @concurrent
  package static func captureAsync(
    roots: [String],
    baseDirectory: String = "."
  ) async -> SourceTreeSnapshot {
    capture(roots: roots, baseDirectory: baseDirectory)
  }

  /// Computes a deterministic `SourceChangeSet` comparing `previous` against `current`.
  package static func diff(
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
      return a.device == b.device && a.fileNumber == b.fileNumber && a.size == b.size
        && a.modificationTime.isFinite
        && b.modificationTime.isFinite
        && abs(a.modificationTime - b.modificationTime) <= 1e-6
    case (nil, nil):
      return true
    default:
      return false
    }
  }

  private static func scanPath(
    _ path: String,
    depth: Int,
    visited: inout Set<String>,
    into entries: inout [String: POSIXFileStat]
  ) {
    guard depth < 32, !Task.isCancelled else { return }
    let baseName = WatchPath.lastPathComponent(of: path)
    if Self.ignoredDirectories.contains(baseName) {
      return
    }
    if WatchPath.isRegularFile(at: path) {
      let lowered = baseName.lowercased()
      if lowered.hasSuffix(".swift") || lowered.hasSuffix(".json"),
        let stamp = POSIXFileIO.fileStat(at: path)
      {
        entries[path] = stamp
      }
      return
    }
    guard depth == 0 || !WatchPath.isSymbolicLink(at: path),
      WatchPath.isDirectory(at: path),
      visited.insert(WatchPath.canonicalPath(for: path)).inserted,
      let children = try? WatchPath.contentsOfDirectory(at: path)
    else {
      return
    }
    for child in children where !Self.ignoredDirectories.contains(child) {
      if Task.isCancelled { break }
      Self.scanPath(
        WatchPath.joinPath(path, child), depth: depth + 1, visited: &visited, into: &entries
      )
    }
  }
}
