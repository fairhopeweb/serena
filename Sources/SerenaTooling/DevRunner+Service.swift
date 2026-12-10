private import Logging
internal import ServiceLifecycle
internal import Subprocess
internal import Synchronization

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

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

/// Workspace-local `.serena/dev-session.json` descriptor written by `DevRunner` while active.
public struct DevSessionMetadata: Codable, Sendable, Equatable {
  public let socketPath: String
  public let product: String
  public let packagePath: String
  public let pid: Int32
  public let startedAtUnixSeconds: Int64

  public init(
    socketPath: String,
    product: String,
    packagePath: String,
    pid: Int32,
    startedAtUnixSeconds: Int64? = nil
  ) {
    self.socketPath = socketPath
    self.product = product
    self.packagePath = packagePath
    self.pid = pid
    self.startedAtUnixSeconds = startedAtUnixSeconds ?? Int64(Date().timeIntervalSince1970)
  }
}

extension DevRunner {
  /// Returns `<packagePath>/.serena`, the workspace-local state directory used by `serena dev`.
  public static func serenaStateDirectory(forPackagePath packagePath: String) -> String {
    PackageFileSystem.joinPath(packagePath, ".serena")
  }

  /// Returns `<packagePath>/.serena/dev-session.json`.
  public static func devSessionFilePath(forPackagePath packagePath: String) -> String {
    PackageFileSystem.joinPath(
      Self.serenaStateDirectory(forPackagePath: packagePath),
      "dev-session.json"
    )
  }

  /// Writes `session` atomically to `<packagePath>/.serena/dev-session.json`, creating `.serena/`
  /// when needed, and returns the written file path.
  @discardableResult
  public static func writeDevSession(
    _ session: DevSessionMetadata,
    inPackagePath packagePath: String
  ) throws(PackageError) -> String {
    let stateDir = Self.serenaStateDirectory(forPackagePath: packagePath)
    try PackageFileSystem.createDirectory(at: stateDir)
    let sessionPath = Self.devSessionFilePath(forPackagePath: packagePath)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data: Data
    do {
      data = try encoder.encode(session)
    } catch {
      throw .fileOperationFailed(
        operation: "encode-dev-session",
        path: sessionPath,
        reason: String(describing: error)
      )
    }
    var bytes = Array(data)
    bytes.append(0x0A)
    try PackageFileSystem.writeBytes(bytes, to: sessionPath)
    return sessionPath
  }

  /// Reads `<packagePath>/.serena/dev-session.json` if present; returns `nil` when absent.
  public static func readDevSession(
    inPackagePath packagePath: String
  ) throws(PackageError) -> DevSessionMetadata? {
    let sessionPath = Self.devSessionFilePath(forPackagePath: packagePath)
    guard PackageFileSystem.isRegularFile(at: sessionPath) else {
      return nil
    }
    let bytes = try PackageFileSystem.readBytes(at: sessionPath)
    do {
      return try JSONDecoder().decode(DevSessionMetadata.self, from: Data(bytes))
    } catch {
      throw .manifestParseFailed(reason: "invalid dev-session.json: \(error)")
    }
  }

  /// Removes `<packagePath>/.serena/dev-session.json` if it exists.
  public static func removeDevSession(inPackagePath packagePath: String) {
    let sessionPath = Self.devSessionFilePath(forPackagePath: packagePath)
    if PackageFileSystem.isRegularFile(at: sessionPath) {
      try? PackageFileSystem.removeItemIfExists(at: sessionPath)
    }
  }

  /// Builds the `swift build` and `--show-bin-path` argument arrays for `serena dev`.
  internal static func debugBuildArguments(
    packagePath: String,
    productName: String,
    traits: [String],
    disableDefaultTraits: Bool
  ) -> (buildArgs: [String], showPathArgs: [String]) {
    let traitArgs = PackageOptions.swiftBuildTraitArguments(
      traits: traits,
      disableDefaultTraits: disableDefaultTraits
    )
    var buildArgs = ["build", "--package-path", packagePath]
    buildArgs.append(contentsOf: traitArgs)
    buildArgs.append(contentsOf: ["--product", productName])

    var showPathArgs = ["build", "--package-path", packagePath]
    showPathArgs.append(contentsOf: traitArgs)
    showPathArgs.append("--show-bin-path")
    return (buildArgs, showPathArgs)
  }
}

/// `ServiceLifecycle.Service` driving the `serena dev` incremental build, launch, and hot-reload
/// loop with cooperative graceful shutdown cancellation.
internal final class DevRunnerService: Service, Sendable {
  private let options: DevOptions
  private let exitCodeStorage = Mutex<Int32>(0)

  internal init(options: DevOptions) {
    self.options = options
  }

  internal var exitCode: Int32 {
    exitCodeStorage.withLock { $0 }
  }

  internal func run() async throws {
    let options = self.options
    try await cancelWhenGracefulShutdown { [self] in
      do {
        let code = try await DevRunner.executeSession(options: options)
        self.exitCodeStorage.withLock { $0 = code }
      } catch is CancellationError {
        self.exitCodeStorage.withLock { $0 = 0 }
      } catch let error as PackageError where Task.isCancelled {
        Logger.current.debug("Dev runner stopped during shutdown", error: error)
        self.exitCodeStorage.withLock { $0 = 0 }
      }
    }
  }
}

/// Cross-platform zero-copy child stdout/stderr passthrough writer for `DevRunner`.
@safe
internal enum DevStreamIO {
  internal static func writeStdout(_ chunk: SubprocessOutputSequence.Buffer) {
    let span = chunk.bytes
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      Self.writeSpan(span, to: STDOUT_FILENO)
    #elseif os(Windows)
      Self.writeWindowsSpan(span, stdHandle: STD_OUTPUT_HANDLE)
    #endif
  }

  internal static func writeStderr(_ chunk: SubprocessOutputSequence.Buffer) {
    let span = chunk.bytes
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      Self.writeSpan(span, to: STDERR_FILENO)
    #elseif os(Windows)
      Self.writeWindowsSpan(span, stdHandle: STD_ERROR_HANDLE)
    #endif
  }

  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    private static func writeSpan(_ span: RawSpan, to fd: Int32) {
      let byteCount = span.byteCount
      guard byteCount > 0 else { return }
      span.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var offset = 0
        while offset < byteCount {
          let written = unsafe write(fd, base.advanced(by: offset), byteCount - offset)
          if written > 0 {
            offset += written
          } else if written < 0 && errno == EINTR {
            continue
          } else {
            break
          }
        }
      }
    }
  #elseif os(Windows)
    private static func writeWindowsSpan(_ span: RawSpan, stdHandle: DWORD) {
      let byteCount = span.byteCount
      guard byteCount > 0 else { return }
      let rawHandle = unsafe GetStdHandle(stdHandle)
      guard let handle = unsafe rawHandle, unsafe handle != INVALID_HANDLE_VALUE else { return }
      span.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return }
        var offset = 0
        while offset < byteCount {
          var stepWritten: DWORD = 0
          let remaining = byteCount - offset
          let ptr = unsafe base.advanced(by: offset)
          let ok = unsafe WriteFile(handle, ptr, DWORD(remaining), &stepWritten, nil)
          guard ok && stepWritten > 0 else { break }
          offset += Int(stepWritten)
        }
      }
    }
  #endif
}
