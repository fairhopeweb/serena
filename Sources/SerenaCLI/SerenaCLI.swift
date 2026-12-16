internal import ArgumentParser
private import Logging
internal import SerenaCLIKit
private import SerenaComparison
private import SerenaCore
internal import SerenaPerf

/// Top-level `serena` developer CLI built on `ArgumentParser` with `package` as the default
/// subcommand, global `--log-level`, and stderr-only structured `swift-log` bootstrap.
@main
struct SerenaRootCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "serena",
    abstract:
      "Build, inspect, and package Serena apps with Swift \(SerenaCLIInfo.minimumSwiftVersion)+.",
    version: SerenaCLIInfo.version,
    subcommands: [
      PackageCommand.self,
      InitCommand.self,
      DevCommand.self,
      CompareCommand.self,
      DoctorCommand.self,
      MCPCommand.self,
      VersionCommand.self,
    ],
    defaultSubcommand: PackageCommand.self
  )

  @OptionGroup
  var global: SerenaGlobalOptions
}

extension SerenaRootCommand {
  fileprivate static func configureLogging(global: SerenaGlobalOptions) {
    SerenaLogging.bootstrapStandardError(defaultLevel: global.logLevel, labelPrefix: "serena")
  }
}

/// Builds and packages a Serena executable into a standalone distribution artifact.
struct PackageCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "package",
    abstract: "Build and package a Serena executable (default command)."
  )

  @OptionGroup
  var global: SerenaGlobalOptions

  @OptionGroup
  var options: PackageCLIOptions

  mutating func validate() throws {
    do {
      _ = try options.toPackageOptions()
    } catch {
      throw ValidationError(error.description)
    }
  }

  mutating func run() async throws {
    SerenaRootCommand.configureLogging(global: global)
    let packageOptions: PackageOptions
    do {
      packageOptions = try options.toPackageOptions()
    } catch {
      throw ValidationError(error.description)
    }

    try await SerenaLogging.withComponent("package") { logger in
      do {
        let result = try await AppPackager.package(packageOptions)
        Self.printPackageSummary(result)
      } catch {
        logger.error("serena package failed", error: error)
        throw ExitCode.failure
      }
    }
  }

  private static func printPackageSummary(_ result: PackageResult) {
    if !result.dryRunPlan.isEmpty {
      print("Dry run: \(result.productName) (\(result.format.rawValue))")
      print("Artifact: \(result.artifactPath)")
      for (index, step) in result.dryRunPlan.enumerated() {
        print("  \(index + 1). \(step)")
      }
      return
    }

    print("Packaged \(result.productName) (\(result.format.rawValue))")
    print("  Artifact: \(result.artifactPath)")
    print("  Binary:   \(Self.formatByteSize(result.binarySizeBytes))")
    if !result.copiedResourceBundles.isEmpty {
      print("  Bundles:  \(result.copiedResourceBundles.joined(separator: ", "))")
    }
    if !result.embeddedLibraries.isEmpty {
      print("  Dylibs:   \(result.embeddedLibraries.joined(separator: ", "))")
    }
    let auditLabel: String
    if let report = result.auditReport {
      auditLabel = report.isPure ? "pure" : "violations (\(report.externalDependencies.count))"
    } else {
      auditLabel = "skipped"
    }
    let signLabel = result.signed ? "signed" : "unsigned"
    let verifyLabel = result.verified ? "verified" : "skipped"
    print("  Checks:   audit=\(auditLabel), sign=\(signLabel), verify=\(verifyLabel)")
    for warning in result.warnings {
      print("  Warning:  \(warning)")
    }
  }

  private static func formatByteSize(_ bytes: Int64) -> String {
    if bytes >= 1_048_576 {
      let whole = bytes / 1_048_576
      let hundredths = ((bytes % 1_048_576) * 100) / 1_048_576
      let frac = hundredths < 10 ? "0\(hundredths)" : "\(hundredths)"
      return "\(whole).\(frac) MiB (\(bytes) bytes)"
    }
    if bytes >= 1_024 {
      let whole = bytes / 1_024
      let tenths = ((bytes % 1_024) * 10) / 1_024
      return "\(whole).\(tenths) KiB (\(bytes) bytes)"
    }
    return "\(bytes) bytes"
  }
}

/// Scaffolds a new Serena desktop application project.
struct InitCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "init",
    abstract: "Scaffold a Serena application with Swift \(SerenaCLIInfo.minimumSwiftVersion)+."
  )

  @OptionGroup
  var global: SerenaGlobalOptions

  @OptionGroup
  var options: InitCLIOptions

  mutating func validate() throws {
    do {
      _ = try options.toInitOptions()
    } catch {
      throw ValidationError(error.description)
    }
  }

  mutating func run() async throws {
    SerenaRootCommand.configureLogging(global: global)
    let initOptions: InitOptions
    do {
      initOptions = try options.toInitOptions()
    } catch {
      throw ValidationError(error.description)
    }

    try SerenaLogging.withComponent("init") { logger in
      do {
        let result = try ProjectScaffolder.scaffold(initOptions)
        print("Initialized Serena project '\(result.name)' (\(result.template.rawValue))")
        print("  Directory: \(result.outputDirectory)")
        for file in result.writtenFiles {
          print("  Created:   \(file)")
        }
        print("Next steps:")
        print("  cd \(result.outputDirectory)")
        print("  swift run")
      } catch {
        logger.error("serena init failed", error: error)
        throw ExitCode.failure
      }
    }
  }
}

/// Builds, launches, and hot-reloads a Serena application during local development.
struct DevCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "dev",
    abstract: "Build, launch, and hot-reload a Serena app during local development."
  )

  @OptionGroup
  var global: SerenaGlobalOptions

  @OptionGroup
  var options: DevCLIOptions

  mutating func validate() throws {
    do {
      _ = try options.toDevOptions()
    } catch {
      throw ValidationError(error.description)
    }
  }

  mutating func run() async throws {
    SerenaRootCommand.configureLogging(global: global)
    let devOptions: DevOptions
    do {
      devOptions = try options.toDevOptions()
    } catch {
      throw ValidationError(error.description)
    }

    try await SerenaLogging.withComponent("dev") { logger in
      if devOptions.dryRun {
        do {
          let steps = try DevRunner.plan(devOptions)
          print("Dry run: serena dev (\(devOptions.packagePath))")
          for (index, step) in steps.enumerated() {
            print("  \(index + 1). \(step)")
          }
          return
        } catch {
          logger.error("serena dev dry-run failed", error: error)
          throw ExitCode.failure
        }
      }

      do {
        let exitCode = try await DevRunner.run(devOptions)
        if exitCode != 0 {
          throw ExitCode(exitCode)
        }
      } catch let exitCode as ExitCode {
        throw exitCode
      } catch {
        logger.error("serena dev failed", error: error)
        throw ExitCode.failure
      }
    }
  }
}

/// Bridges a live Serena inspector over stdio Model Context Protocol (MCP) using workspace
/// `.serena/dev-session.json` auto-discovery, Unix domain sockets, or loopback TCP.
struct MCPCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "mcp",
    abstract: "Bridge a live Serena inspector over stdio MCP (auto-discovery, UDS, or TCP)."
  )

  @OptionGroup
  var global: SerenaGlobalOptions

  @OptionGroup
  var options: MCPCLIOptions

  mutating func validate() throws {
    do {
      _ = try options.toMCPOptions()
    } catch {
      throw ValidationError(error.description)
    }
  }

  mutating func run() async throws {
    SerenaRootCommand.configureLogging(global: global)
    let mcpOptions: MCPOptions
    do {
      mcpOptions = try options.toMCPOptions()
    } catch {
      throw ValidationError(error.description)
    }

    try await SerenaLogging.withComponent("mcp") { logger in
      do {
        try await MCPServerBridge.runStdio(options: mcpOptions)
      } catch {
        logger.error("serena mcp failed", error: error)
        throw ExitCode.failure
      }
    }
  }
}

/// Checks prerequisites without building or launching the selected project.
struct DoctorCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "doctor",
    abstract: "Check the Swift toolchain, project, desktop runtime settings, and packaging tools.",
    discussion: "Evaluates Package.swift with swift package dump-package. "
      + "Exits 1 when a requirement fails. Does not open a window or initialize a GPU."
  )

  @OptionGroup
  var global: SerenaGlobalOptions

  @Option(help: "Swift package directory.")
  var packagePath = "."

  @Option(help: "Serena manifest path (default: discover serena.json in the package).")
  var manifest: String?

  @Option(help: "Check prerequisites for this distribution format.")
  var format: PackageFormat = .hostDefault

  @Flag(help: "Print a single JSON report to stdout, including on diagnostic failure.")
  var json = false

  mutating func run() async throws {
    SerenaRootCommand.configureLogging(global: global)
    let report = await Doctor.run(packagePath: packagePath, manifestPath: manifest, format: format)
    print(try report.rendered(json: json))
    if !report.ok { throw ExitCode.failure }
  }
}

/// Runs two benchmark executables as one paired regression experiment.
struct CompareCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "compare",
    abstract: "Compare benchmark executables in randomized pairs and fail on regression.",
    discussion: "Each executable must print serena-bench JSON or a JSON object of numeric costs. "
      + "The gate uses per-benchmark p50Ms or all named costs. Lower values are better."
  )

  @OptionGroup
  var global: SerenaGlobalOptions

  @OptionGroup
  var options: BenchRunOptions

  mutating func validate() throws {
    try options.validateComparison()
  }

  mutating func run() async throws {
    SerenaRootCommand.configureLogging(global: global)
    try await options.runComparison()
  }
}

/// Prints the installed `serena` CLI version string.
struct VersionCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "version",
    abstract: "Print the serena CLI version."
  )

  @OptionGroup
  var global: SerenaGlobalOptions

  mutating func run() async throws {
    SerenaRootCommand.configureLogging(global: global)
    print(SerenaCLIInfo.version)
  }
}
