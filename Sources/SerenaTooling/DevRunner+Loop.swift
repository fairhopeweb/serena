private import Subprocess
private import UnixSignals

#if canImport(System)
  private import System
#else
  private import SystemPackage
#endif

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#endif

/// Live incremental build-and-restart development runner powering `serena dev`.
public struct DevRunner: Sendable {
  private enum CycleOutcome: Sendable {
    case exited(Int32)
    case restartRequested(SourceTreeSnapshot)
    case shutdownRequested
  }

  private enum MonitorEvent: Sendable {
    case childPipesClosed
    case swiftFilesChanged(SourceTreeSnapshot)
    case cancelled
  }

  public init() {}

  /// Builds a human-readable execution plan for `serena dev --dry-run`.
  public static func plan(_ options: DevOptions) throws(PackageError) -> [String] {
    try options.validate()
    let productLabel =
      options.product
      ?? "<auto-detect single executable product in '\(options.packagePath)'>"
    let resolvedTokens = Self.resolveTokensPath(for: options)
    let launchArgs = Self.childLaunchArguments(options: options, resolvedTokensPath: resolvedTokens)
    let argText = launchArgs.joined(separator: " ")
    let watchList = options.watchPaths.joined(separator: ", ")

    var steps: [String] = [
      "Resolve executable product: \(productLabel)",
      "Build debug product: swift build --package-path \(options.packagePath)"
        + " --product \(productLabel)",
      "Launch child process: <bin>/\(productLabel) \(argText)",
    ]
    if options.once {
      steps.append("Run single launch cycle (--once) and propagate child exit code")
    } else {
      steps.append(
        "Watch [\(watchList)] every \(options.pollIntervalMs)ms "
          + "(live JSON tokens hot-reload in place; .swift edits rebuild and restart via SIGTERM)"
      )
    }
    steps.append("Remove inspector socket '\(options.inspectorSocketPath)' on exit")
    return steps
  }

  /// Builds CLI arguments forwarded to the launched Serena application binary.
  public static func childLaunchArguments(
    options: DevOptions,
    resolvedTokensPath: String?
  ) -> [String] {
    var args: [String] = []
    if !options.passThroughArguments.contains("--headless") {
      args.append("--window")
    }
    args.append(contentsOf: ["--inspector-sock", options.inspectorSocketPath])
    if let resolvedTokensPath {
      args.append(contentsOf: ["--hot-tokens", resolvedTokensPath])
    }
    args.append(contentsOf: options.passThroughArguments)
    return args
  }

  /// Executes the live build, launch, and hot-reload loop until exit or termination signal.
  public static func run(_ options: DevOptions) async throws(PackageError) -> Int32 {
    try options.validate()
    if options.dryRun {
      return 0
    }

    let productName: String
    if let explicit = options.product {
      productName = explicit
    } else {
      productName = try await AppPackager.detectSingleExecutableProduct(in: options.packagePath)
    }

    let resolvedTokens = Self.resolveTokensPath(for: options)
    let launchArgs = Self.childLaunchArguments(options: options, resolvedTokensPath: resolvedTokens)
    let watchRoots = Self.effectiveWatchRoots(options: options, resolvedTokensPath: resolvedTokens)

    PackageFileSystem.removeSocketIfPresent(at: options.inspectorSocketPath)
    defer {
      PackageFileSystem.removeSocketIfPresent(at: options.inspectorSocketPath)
    }

    DevStreamIO.writeStatus("[serena dev] inspector socket: \(options.inspectorSocketPath)")
    let binaryPath = try await Self.buildDebugProduct(
      packagePath: options.packagePath,
      productName: productName
    )

    return try await Self.runWithSignalTrapping(productName: productName) {
      if options.once {
        return try await Self.runSingleLaunch(
          binaryPath: binaryPath,
          arguments: launchArgs,
          workingDirectory: options.packagePath,
          inspectorSocketPath: options.inspectorSocketPath
        )
      }
      return try await Self.watchAndRestartLoop(
        initialBinaryPath: binaryPath,
        productName: productName,
        launchArgs: launchArgs,
        watchRoots: watchRoots,
        options: options
      )
    }
  }
}

extension DevRunner {
  internal static func resolveTokensPath(for options: DevOptions) -> String? {
    if let explicit = options.tokensPath {
      return explicit
    }
    let candidate = PackageFileSystem.joinPath(options.packagePath, "tokens.json")
    return PackageFileSystem.isRegularFile(at: candidate) ? "tokens.json" : nil
  }

  internal static func effectiveWatchRoots(
    options: DevOptions,
    resolvedTokensPath: String?
  ) -> [String] {
    var roots = options.watchPaths
    if let tokens = resolvedTokensPath, !roots.contains(tokens) {
      roots.append(tokens)
    }
    return roots
  }

  private static func childEnvironment(inspectorSocketPath: String) -> Environment {
    Environment.inherit.updating([
      Environment.Key(stringLiteral: "SERENA_INSPECTOR_SOCK"): inspectorSocketPath
    ])
  }

  private static func makeGracefulPlatformOptions() -> PlatformOptions {
    var platform = PlatformOptions()
    platform.teardownSequence = [
      .gracefulShutDown(allowedDurationToNextStep: .seconds(3))
    ]
    return platform
  }

  private static func buildDebugProduct(
    packagePath: String,
    productName: String
  ) async throws(PackageError) -> String {
    _ = try await PackageCommandRunner.run(
      "swift",
      arguments: ["build", "--package-path", packagePath, "--product", productName]
    )
    let binOut = try await PackageCommandRunner.run(
      "swift",
      arguments: ["build", "--package-path", packagePath, "--show-bin-path"]
    )
    let binDir = PackageCommandRunner.trimASCIIWhitespace(binOut.stdout)
    #if os(Windows)
      let execName =
        productName.lowercased().hasSuffix(".exe") ? productName : "\(productName).exe"
    #else
      let execName = productName
    #endif
    let binaryPath = PackageFileSystem.joinPath(binDir, execName)
    guard PackageFileSystem.isRegularFile(at: binaryPath) else {
      throw .binaryNotFound(path: binaryPath)
    }
    return binaryPath
  }

  private static func runWithSignalTrapping(
    productName: String,
    body: @escaping @Sendable () async throws -> Int32
  ) async throws(PackageError) -> Int32 {
    do {
      return try await withThrowingTaskGroup(of: Int32?.self) { group in
        group.addTask {
          let signals = await UnixSignalsSequence(trapping: .sigint, .sigterm)
          for await _ in signals {
            return 0
          }
          return nil
        }
        group.addTask {
          try await body()
        }
        while let result = try await group.next() {
          if let code = result {
            group.cancelAll()
            return code
          }
        }
        return 0
      }
    } catch let error as PackageError {
      throw error
    } catch is CancellationError {
      return 0
    } catch {
      throw .commandFailed(
        command: productName,
        status: "dev-loop-error",
        stderr: String(describing: error)
      )
    }
  }

  private static func runSingleLaunch(
    binaryPath: String,
    arguments: [String],
    workingDirectory: String,
    inspectorSocketPath: String
  ) async throws(PackageError) -> Int32 {
    do {
      let result = try await Subprocess.run(
        .path(FilePath(binaryPath)),
        arguments: Arguments(arguments),
        environment: Self.childEnvironment(inspectorSocketPath: inspectorSocketPath),
        workingDirectory: FilePath(workingDirectory),
        platformOptions: Self.makeGracefulPlatformOptions(),
        input: .none,
        output: .currentStandardOutput,
        error: .currentStandardError
      )
      return Self.exitCode(from: result.terminationStatus)
    } catch is CancellationError {
      return 0
    } catch {
      throw .commandFailed(
        command: binaryPath,
        status: "launch-error",
        stderr: String(describing: error)
      )
    }
  }

  private static func watchAndRestartLoop(
    initialBinaryPath: String,
    productName: String,
    launchArgs: [String],
    watchRoots: [String],
    options: DevOptions
  ) async throws(PackageError) -> Int32 {
    var currentBinary = initialBinaryPath
    var snapshot = SourceTreeSnapshot.capture(roots: watchRoots, baseDirectory: options.packagePath)

    while !Task.isCancelled {
      PackageFileSystem.removeSocketIfPresent(at: options.inspectorSocketPath)
      let outcome = try await Self.runManagedChild(
        binaryPath: currentBinary,
        arguments: launchArgs,
        workingDirectory: options.packagePath,
        inspectorSocketPath: options.inspectorSocketPath,
        watchRoots: watchRoots,
        pollIntervalMs: options.pollIntervalMs,
        baseline: snapshot
      )
      switch outcome {
      case .exited(let code):
        return code
      case .shutdownRequested:
        return 0
      case .restartRequested(let nextSnapshot):
        snapshot = nextSnapshot
        let rebuilt = await Self.rebuildWaitingForSuccess(
          packagePath: options.packagePath,
          productName: productName,
          watchRoots: watchRoots,
          pollIntervalMs: options.pollIntervalMs,
          snapshot: &snapshot
        )
        guard let nextBinary = rebuilt else {
          return 0
        }
        currentBinary = nextBinary
      }
    }
    return 0
  }

  private static func rebuildWaitingForSuccess(
    packagePath: String,
    productName: String,
    watchRoots: [String],
    pollIntervalMs: Int,
    snapshot: inout SourceTreeSnapshot
  ) async -> String? {
    while !Task.isCancelled {
      DevStreamIO.writeStatus("[serena dev] rebuilding '\(productName)'...")
      do {
        return try await Self.buildDebugProduct(packagePath: packagePath, productName: productName)
      } catch {
        DevStreamIO.writeStatus("[serena dev] build failed: \(error.description)")
        DevStreamIO.writeStatus("[serena dev] waiting for next Swift edit...")
        guard
          let updated = await Self.waitForSwiftEdit(
            roots: watchRoots,
            baseDirectory: packagePath,
            pollIntervalMs: pollIntervalMs,
            baseline: snapshot
          )
        else {
          return nil
        }
        snapshot = updated
      }
    }
    return nil
  }
}

extension DevRunner {
  private static func runManagedChild(
    binaryPath: String,
    arguments: [String],
    workingDirectory: String,
    inspectorSocketPath: String,
    watchRoots: [String],
    pollIntervalMs: Int,
    baseline: SourceTreeSnapshot
  ) async throws(PackageError) -> CycleOutcome {
    do {
      let result = try await Subprocess.run(
        .path(FilePath(binaryPath)),
        arguments: Arguments(arguments),
        environment: Self.childEnvironment(inspectorSocketPath: inspectorSocketPath),
        workingDirectory: FilePath(workingDirectory),
        platformOptions: Self.makeGracefulPlatformOptions(),
        input: .none,
        output: .sequence,
        error: .sequence
      ) { execution in
        await Self.monitorChild(
          execution: execution,
          watchRoots: watchRoots,
          baseDirectory: workingDirectory,
          pollIntervalMs: pollIntervalMs,
          baseline: baseline
        )
      }
      switch result.closureResult {
      case .childPipesClosed:
        return .exited(Self.exitCode(from: result.terminationStatus))
      case .swiftFilesChanged(let nextSnapshot):
        return .restartRequested(nextSnapshot)
      case .cancelled:
        return .shutdownRequested
      }
    } catch is CancellationError {
      return .shutdownRequested
    } catch {
      throw .commandFailed(
        command: binaryPath,
        status: "launch-error",
        stderr: String(describing: error)
      )
    }
  }

  private static func monitorChild(
    execution: Execution<NoInput, SequenceOutput, SequenceOutput>,
    watchRoots: [String],
    baseDirectory: String,
    pollIntervalMs: Int,
    baseline: SourceTreeSnapshot
  ) async -> MonitorEvent {
    let event: MonitorEvent
    if Task.isCancelled {
      event = .cancelled
    } else {
      let firstEvent = await withTaskGroup(of: MonitorEvent.self) { group in
        group.addTask {
          await Self.forwardChildOutput(execution)
          return Task.isCancelled ? .cancelled : .childPipesClosed
        }
        group.addTask {
          guard
            let next = await Self.waitForSwiftEdit(
              roots: watchRoots,
              baseDirectory: baseDirectory,
              pollIntervalMs: pollIntervalMs,
              baseline: baseline
            )
          else {
            return .cancelled
          }
          return .swiftFilesChanged(next)
        }
        let winner = await group.next() ?? .cancelled
        group.cancelAll()
        return winner
      }
      event = Task.isCancelled ? .cancelled : firstEvent
    }
    switch event {
    case .swiftFilesChanged, .cancelled:
      await execution.teardown(using: [
        .gracefulShutDown(allowedDurationToNextStep: .seconds(3))
      ])
    case .childPipesClosed:
      break
    }
    return event
  }

  private static func forwardChildOutput(
    _ execution: Execution<NoInput, SequenceOutput, SequenceOutput>
  ) async {
    await withTaskGroup(of: Void.self) { group in
      group.addTask {
        do {
          for try await chunk in execution.standardOutput {
            DevStreamIO.writeStdout(chunk)
          }
        } catch {}
      }
      group.addTask {
        do {
          for try await chunk in execution.standardError {
            DevStreamIO.writeStderr(chunk)
          }
        } catch {}
      }
    }
  }

  private static func waitForSwiftEdit(
    roots: [String],
    baseDirectory: String,
    pollIntervalMs: Int,
    baseline: SourceTreeSnapshot
  ) async -> SourceTreeSnapshot? {
    var current = baseline
    while !Task.isCancelled {
      do {
        try await Task.sleep(for: .milliseconds(pollIntervalMs))
      } catch {
        return nil
      }
      let scanned = SourceTreeSnapshot.capture(roots: roots, baseDirectory: baseDirectory)
      let delta = SourceTreeSnapshot.diff(from: current, to: scanned)
      if delta.requiresRebuild {
        DevStreamIO.writeStatus(
          "[serena dev] detected \(delta.swiftFilesChanged.count) Swift file edit(s)"
        )
        return scanned
      }
      if delta.tokenFileChanged {
        current = scanned
        DevStreamIO.writeStatus("[serena dev] theme tokens updated (live hot-reload)")
      }
    }
    return nil
  }

  private static func exitCode(from status: TerminationStatus) -> Int32 {
    switch status {
    case .exited(let code):
      return Int32(truncatingIfNeeded: code)
    #if !os(Windows)
      case .signaled(let signal):
        return 128 + Int32(truncatingIfNeeded: signal)
    #endif
    }
  }
}

@safe
private enum DevStreamIO {
  static func writeStdout(_ chunk: SubprocessOutputSequence.Buffer) {
    let bytes = Self.extractBytes(chunk)
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      Self.writeBytes(bytes, to: STDOUT_FILENO)
    #else
      print(String(decoding: bytes, as: UTF8.self), terminator: "")
    #endif
  }

  static func writeStderr(_ chunk: SubprocessOutputSequence.Buffer) {
    let bytes = Self.extractBytes(chunk)
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      Self.writeBytes(bytes, to: STDERR_FILENO)
    #else
      print(String(decoding: bytes, as: UTF8.self), terminator: "")
    #endif
  }

  static func writeStatus(_ message: String) {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      let bytes = Array((message + "\n").utf8)
      Self.writeBytes(bytes, to: STDERR_FILENO)
    #else
      print(message)
    #endif
  }

  private static func extractBytes(_ chunk: SubprocessOutputSequence.Buffer) -> [UInt8] {
    unsafe chunk.withUnsafeBytes { raw in
      unsafe Array(raw)
    }
  }

  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    private static func writeBytes(_ bytes: [UInt8], to fd: Int32) {
      guard !bytes.isEmpty else { return }
      var offset = 0
      while offset < bytes.count {
        let written: Int = bytes.withUnsafeBytes { raw in
          guard let base = raw.baseAddress else { return 0 }
          return unsafe write(fd, base.advanced(by: offset), bytes.count - offset)
        }
        if written > 0 {
          offset += written
        } else if written < 0 && errno == EINTR {
          continue
        } else {
          break
        }
      }
    }
  #endif
}
