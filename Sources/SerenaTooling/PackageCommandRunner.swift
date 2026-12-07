private import Subprocess

#if canImport(System)
  private import System
#else
  private import SystemPackage
#endif

/// Captured output returned by `PackageCommandRunner`.
internal struct PackageCommandOutput: Sendable {
  internal let stdout: String
  internal let stderr: String
  internal let succeeded: Bool
  internal let statusDescription: String
}

/// Thin `Subprocess` 1.0 command executor mapping missing tools and non-zero exits to
/// `PackageError`.
internal enum PackageCommandRunner {
  internal static let defaultOutputLimit: Int = 8 * 1_024 * 1_024
  internal static let defaultErrorLimit: Int = 1 * 1_024 * 1_024

  internal static func isAvailable(_ executableName: String) async -> Bool {
    (try? await Executable.name(executableName).resolveExecutablePath(in: .inherit)) != nil
  }

  internal static func run(
    _ executableName: String,
    arguments: [String],
    workingDirectory: String? = nil,
    environmentOverrides: [String: String] = [:],
    outputLimit: Int = defaultOutputLimit,
    errorLimit: Int = defaultErrorLimit
  ) async throws(PackageError) -> PackageCommandOutput {
    let output = try await Self.runAllowingFailure(
      executableName,
      arguments: arguments,
      workingDirectory: workingDirectory,
      environmentOverrides: environmentOverrides,
      outputLimit: outputLimit,
      errorLimit: errorLimit
    )
    guard output.succeeded else {
      let commandLabel = ([executableName] + arguments).joined(separator: " ")
      let stderr = Self.trimASCIIWhitespace(output.stderr)
      let stdout = Self.trimASCIIWhitespace(output.stdout)
      let detail = stderr.isEmpty ? stdout : stderr
      throw .commandFailed(
        command: commandLabel,
        status: output.statusDescription,
        stderr: detail
      )
    }
    return output
  }

  internal static func runAllowingFailure(
    _ executableName: String,
    arguments: [String],
    workingDirectory: String? = nil,
    environmentOverrides: [String: String] = [:],
    outputLimit: Int = defaultOutputLimit,
    errorLimit: Int = defaultErrorLimit
  ) async throws(PackageError) -> PackageCommandOutput {
    let resolved = try await Self.resolveExecutable(executableName)
    let workDir = workingDirectory.map { FilePath($0) }
    let commandLabel = ([executableName] + arguments).joined(separator: " ")
    let environment = Self.buildEnvironment(overrides: environmentOverrides)

    do {
      let result = try await Subprocess.run(
        resolved,
        arguments: Arguments(arguments),
        environment: environment,
        workingDirectory: workDir,
        output: .string(limit: outputLimit),
        error: .string(limit: errorLimit)
      )
      return PackageCommandOutput(
        stdout: result.standardOutput,
        stderr: result.standardError,
        succeeded: result.terminationStatus.isSuccess,
        statusDescription: result.terminationStatus.description
      )
    } catch let error as SubprocessError {
      if error.code == .executableNotFound {
        throw .toolNotFound(executableName)
      }
      throw .commandFailed(
        command: commandLabel,
        status: "launch-error",
        stderr: error.description
      )
    } catch {
      throw .commandFailed(
        command: commandLabel,
        status: "launch-error",
        stderr: String(describing: error)
      )
    }
  }

  private static func buildEnvironment(overrides: [String: String]) -> Environment {
    guard !overrides.isEmpty else {
      return .inherit
    }
    var mapped: [Environment.Key: String?] = [:]
    mapped.reserveCapacity(overrides.count)
    for (key, value) in overrides {
      mapped[Environment.Key(stringLiteral: key)] = value
    }
    return Environment.inherit.updating(mapped)
  }

  private static func resolveExecutable(
    _ executableName: String
  ) async throws(PackageError) -> Executable {
    let candidate = Executable.name(executableName)
    do {
      let resolvedPath = try await candidate.resolveExecutablePath(in: .inherit)
      return .path(resolvedPath)
    } catch {
      if error.code == .executableNotFound {
        throw .toolNotFound(executableName)
      }
      throw .commandFailed(
        command: executableName,
        status: "resolve-error",
        stderr: error.description
      )
    }
  }

  internal static func trimASCIIWhitespace(_ text: String) -> String {
    let bytes = Array(text.utf8)
    var start = 0
    var end = bytes.count
    while start < end && Self.isASCIIWhitespace(bytes[start]) {
      start += 1
    }
    while end > start && Self.isASCIIWhitespace(bytes[end - 1]) {
      end -= 1
    }
    return String(decoding: bytes[start..<end], as: UTF8.self)
  }

  private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
    byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
  }
}
