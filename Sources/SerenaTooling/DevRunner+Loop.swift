public import Logging
private import SerenaCore
private import SerenaInspector
internal import ServiceLifecycle
private import Subprocess

#if canImport(System)
  private import System
#else
  private import SystemPackage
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
    let (buildArgs, _) = Self.debugBuildArguments(
      packagePath: options.packagePath,
      productName: productLabel,
      traits: options.traits,
      disableDefaultTraits: options.disableDefaultTraits
    )
    let sessionPath = Self.devSessionFilePath(forPackagePath: options.packagePath)

    var steps: [String] = [
      "Resolve executable product: \(productLabel)",
      "Build debug product: swift \(buildArgs.joined(separator: " "))",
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
    steps.append(
      "Remove inspector socket '\(options.inspectorSocketPath)' and session file "
        + "'\(sessionPath)' on exit"
    )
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
    if let tcpPort = options.inspectorTCPPort {
      let endpoint = InspectorServer.formatLoopbackEndpoint(
        host: options.inspectorTCPHost ?? "127.0.0.1",
        port: tcpPort
      )
      args.append(contentsOf: ["--inspector-tcp", endpoint])
    }
    if let resolvedTokensPath {
      args.append(contentsOf: ["--hot-tokens", resolvedTokensPath])
    }
    args.append(contentsOf: options.passThroughArguments)
    return args
  }

  /// Executes the live build, launch, and hot-reload loop inside `ServiceGroup` until exit or
  /// graceful shutdown signal.
  public static func run(
    _ options: DevOptions,
    logger: Logger? = nil
  ) async throws(PackageError) -> Int32 {
    try options.validate()
    if options.dryRun {
      return 0
    }

    let runGroup: @Sendable () async throws(PackageError) -> Int32 = {
      let service = DevRunnerService(options: options)
      let serviceGroup = ServiceGroup(
        services: [service],
        gracefulShutdownSignals: LifecycleSignals.gracefulShutdown
      )
      do {
        try await serviceGroup.run()
      } catch let error as PackageError {
        throw error
      } catch is CancellationError {
        return 0
      } catch {
        throw .commandFailed(
          command: options.product ?? "serena-dev",
          status: "dev-loop-error",
          stderr: String(describing: error)
        )
      }
      return service.exitCode
    }

    let baseMetadata: Logger.Metadata =
      options.product.map { ["product": "\($0)"] } ?? [:]
    if var explicit = logger {
      explicit[metadataKey: "serena.component"] = "dev"
      for (key, value) in baseMetadata {
        explicit[metadataKey: key] = value
      }
      return try await withLogger(explicit) { _ async throws(PackageError) in
        try await runGroup()
      }
    }
    return try await SerenaLogging.withComponent("dev", metadata: baseMetadata) {
      _ async throws(PackageError) in
      try await runGroup()
    }
  }
}

extension DevRunner {
  internal static func executeSession(options: DevOptions) async throws(PackageError) -> Int32 {
    let productName: String
    if let explicit = options.product {
      productName = explicit
    } else {
      productName = try await AppPackager.detectSingleExecutableProduct(in: options.packagePath)
    }

    return try await withLogger(
      mergingMetadata: [
        "product": "\(productName)",
        "inspector_socket": "\(options.inspectorSocketPath)",
      ]
    ) { logger async throws(PackageError) in
      let resolvedTokens = Self.resolveTokensPath(for: options)
      let launchArgs = Self.childLaunchArguments(
        options: options,
        resolvedTokensPath: resolvedTokens
      )
      let watchRoots = Self.effectiveWatchRoots(
        options: options,
        resolvedTokensPath: resolvedTokens
      )

      let socketParent = PackageFileSystem.parentDirectory(of: options.inspectorSocketPath)
      try PackageFileSystem.createDirectory(at: socketParent)
      PackageFileSystem.removeSocketIfPresent(at: options.inspectorSocketPath)

      let normalizedPackage = DevOptions.normalizedPackagePath(options.packagePath)
      let session = DevSessionMetadata(
        socketPath: options.inspectorSocketPath,
        product: productName,
        packagePath: normalizedPackage,
        pid: POSIXFileIO.currentProcessID(),
        tcpHost: options.inspectorTCPHost,
        tcpPort: options.inspectorTCPPort,
        appName: productName,
        status: "building",
        lastBuildStatus: "building"
      )
      _ = try Self.writeDevSession(session, inPackagePath: options.packagePath)
      Self.appendDevLogLine(
        "Starting dev session for \(productName) (sock=\(options.inspectorSocketPath))",
        source: "dev",
        inPackagePath: options.packagePath
      )
      defer {
        PackageFileSystem.removeSocketIfPresent(at: options.inspectorSocketPath)
        Self.removeDevSession(inPackagePath: options.packagePath)
      }

      logger.info("Inspector socket configured")
      let binaryPath = try await Self.buildInitialProduct(
        options: options,
        productName: productName
      )

      if options.once {
        return try await Self.runSingleLaunch(
          binaryPath: binaryPath,
          arguments: launchArgs,
          workingDirectory: options.packagePath,
          inspectorSocketPath: options.inspectorSocketPath,
          inspectorTCPHost: options.inspectorTCPHost,
          inspectorTCPPort: options.inspectorTCPPort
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

  private static func runSingleLaunch(
    binaryPath: String,
    arguments: [String],
    workingDirectory: String,
    inspectorSocketPath: String,
    inspectorTCPHost: String?,
    inspectorTCPPort: Int?
  ) async throws(PackageError) -> Int32 {
    do {
      let result = try await Subprocess.run(
        .path(FilePath(binaryPath)),
        arguments: Arguments(arguments),
        environment: Self.childEnvironment(
          inspectorSocketPath: inspectorSocketPath,
          inspectorTCPHost: inspectorTCPHost,
          inspectorTCPPort: inspectorTCPPort
        ),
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
    var snapshot = await SourceTreeSnapshot.captureAsync(
      roots: watchRoots,
      baseDirectory: options.packagePath
    )

    while !Task.isCancelled {
      PackageFileSystem.removeSocketIfPresent(at: options.inspectorSocketPath)
      let outcome = try await Self.runManagedChild(
        binaryPath: currentBinary,
        arguments: launchArgs,
        workingDirectory: options.packagePath,
        inspectorSocketPath: options.inspectorSocketPath,
        inspectorTCPHost: options.inspectorTCPHost,
        inspectorTCPPort: options.inspectorTCPPort,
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
          options: options,
          productName: productName,
          watchRoots: watchRoots,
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
    options: DevOptions,
    productName: String,
    watchRoots: [String],
    snapshot: inout SourceTreeSnapshot
  ) async -> String? {
    while !Task.isCancelled {
      Self.updateSessionState(
        inPackagePath: options.packagePath, status: "rebuilding", lastBuildStatus: "building"
      )
      Self.appendDevLogLine(
        "Rebuilding \(productName)", source: "build", inPackagePath: options.packagePath
      )
      Logger.current.info("Rebuilding product", metadata: ["product": "\(productName)"])
      do {
        let built = try await Self.buildDebugProduct(
          packagePath: options.packagePath,
          productName: productName,
          traits: options.traits,
          disableDefaultTraits: options.disableDefaultTraits
        )
        Self.updateSessionState(
          inPackagePath: options.packagePath, status: "running", lastBuildStatus: "succeeded"
        )
        Self.appendDevLogLine(
          "Rebuild succeeded: \(built)", source: "build", inPackagePath: options.packagePath
        )
        return built
      } catch {
        if Task.isCancelled {
          return nil
        }
        Self.updateSessionState(
          inPackagePath: options.packagePath, status: "build_failed", lastBuildStatus: "failed"
        )
        Self.appendDevLogLine(
          "Rebuild failed: \(error)", source: "build", inPackagePath: options.packagePath
        )
        Logger.current.error(
          "Build failed; waiting for next Swift edit",
          error: error,
          metadata: ["product": "\(productName)"]
        )
        guard
          let updated = await Self.waitForSwiftEdit(
            roots: watchRoots,
            baseDirectory: options.packagePath,
            pollIntervalMs: options.pollIntervalMs,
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
    inspectorTCPHost: String?,
    inspectorTCPPort: Int?,
    watchRoots: [String],
    pollIntervalMs: Int,
    baseline: SourceTreeSnapshot
  ) async throws(PackageError) -> CycleOutcome {
    do {
      let result = try await Subprocess.run(
        .path(FilePath(binaryPath)),
        arguments: Arguments(arguments),
        environment: Self.childEnvironment(
          inspectorSocketPath: inspectorSocketPath,
          inspectorTCPHost: inspectorTCPHost,
          inspectorTCPPort: inspectorTCPPort
        ),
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
          await Self.forwardChildOutput(execution, packagePath: baseDirectory)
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
    _ execution: Execution<NoInput, SequenceOutput, SequenceOutput>,
    packagePath: String
  ) async {
    await withTaskGroup(of: Void.self) { group in
      group.addTask {
        do {
          for try await chunk in execution.standardOutput {
            DevStreamIO.writeStdout(chunk)
            Self.appendDevLogBytes(DevStreamIO.copyBytes(chunk), inPackagePath: packagePath)
          }
        } catch {}
      }
      group.addTask {
        do {
          for try await chunk in execution.standardError {
            DevStreamIO.writeStderr(chunk)
            Self.appendDevLogBytes(DevStreamIO.copyBytes(chunk), inPackagePath: packagePath)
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
      let scanned = await SourceTreeSnapshot.captureAsync(
        roots: roots,
        baseDirectory: baseDirectory
      )
      let delta = SourceTreeSnapshot.diff(from: current, to: scanned)
      if delta.requiresRebuild {
        Logger.current.info(
          "Detected Swift file edits; restarting",
          metadata: ["changed_files": "\(delta.swiftFilesChanged.count)"]
        )
        return scanned
      }
      if delta.tokenFileChanged {
        current = scanned
        Logger.current.info("Theme tokens updated; hot-reloading in place")
      }
    }
    return nil
  }
}
