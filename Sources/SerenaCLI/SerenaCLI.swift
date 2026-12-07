private import SerenaTooling

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#elseif canImport(ucrt)
  private import ucrt
#endif

@safe
private enum CLIProcessIO {
  static func writeStderr(_ line: String) {
    let bytes = Array((line + "\n").utf8)
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      bytes.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var offset = 0
        while offset < bytes.count {
          let written = unsafe write(STDERR_FILENO, base + offset, bytes.count - offset)
          if written > 0 {
            offset += written
          } else if written < 0 && errno == EINTR {
            continue
          } else {
            break
          }
        }
      }
    #else
      print(line)
    #endif
  }

  static func terminate(code: Int32) -> Never {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      exit(code)
    #elseif canImport(ucrt)
      exit(code)
    #else
      preconditionFailure("serena exited with code \(code)")
    #endif
  }
}

/// Top-level `serena` developer CLI entrypoint.
@main
struct SerenaCLI {
  private static let versionLine = "serena 0.2.0-dev (Swift 6.4+)"

  private static let topLevelUsage = """
    Usage:
      serena [package] [options]
      swift package serena [package] [options]

    Commands:
      package    Build and package a Serena executable (default command)
      version    Print Serena CLI version information
      help       Show this help message and exit

    Examples:
      swift package serena --format app --version 1.0.0
      swift package serena package --product MyApp --dry-run

    Run 'serena package --help' for all packaging options.
    """

  static func main() async {
    let args = Array(CommandLine.arguments.dropFirst())
    let command: SerenaCLICommand
    do {
      command = try SerenaCLICommand.route(args)
    } catch {
      CLIProcessIO.writeStderr("serena: \(error.description)")
      CLIProcessIO.writeStderr("Run 'serena --help' for available commands.")
      CLIProcessIO.terminate(code: 2)
    }

    switch command {
    case .package(let packageArgs):
      await Self.runPackageCommand(packageArgs)
    case .version:
      print(Self.versionLine)
    case .help:
      print(Self.topLevelUsage)
    }
  }

  private static func runPackageCommand(_ arguments: [String]) async {
    let options: PackageOptions
    do {
      options = try PackageOptions.parse(arguments)
    } catch {
      CLIProcessIO.writeStderr("serena package: \(error.description)")
      CLIProcessIO.terminate(code: 2)
    }

    if options.showHelp {
      print(PackageOptions.usageText)
      return
    }

    do {
      let result = try await AppPackager.package(options)
      Self.printPackageSummary(result)
    } catch {
      CLIProcessIO.writeStderr("serena package: \(error.description)")
      CLIProcessIO.terminate(code: 1)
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
