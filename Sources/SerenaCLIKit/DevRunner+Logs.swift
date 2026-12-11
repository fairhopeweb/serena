private import SerenaCore
private import SerenaInspector
private import SerenaTesting
private import Synchronization

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

/// Tail snapshot of `<packagePath>/.serena/dev.log`.
public struct DevLogTail: Sendable, Equatable {
  public let logPath: String
  public let exists: Bool
  public let lines: [String]
  public let truncated: Bool

  public init(logPath: String, exists: Bool, lines: [String], truncated: Bool) {
    self.logPath = logPath
    self.exists = exists
    self.lines = lines
    self.truncated = truncated
  }
}

extension DevRunner {
  /// Maximum retained byte size for `<packagePath>/.serena/dev.log` before tail rotation.
  public static let maxDevLogBytes: Int = 1_048_576
  private static let devLogLock = Mutex<Void>(())

  /// Returns `<packagePath>/.serena/dev.log`.
  public static func devLogFilePath(forPackagePath packagePath: String) -> String {
    PackageFileSystem.joinPath(
      Self.serenaStateDirectory(forPackagePath: packagePath),
      "dev.log"
    )
  }

  /// Appends a timestamped structured log line into `<packagePath>/.serena/dev.log` with
  /// bounded size rotation (`maxDevLogBytes`).
  public static func appendDevLogLine(
    _ message: String,
    source: String = "dev",
    inPackagePath packagePath: String
  ) {
    let ts = Int64(Date().timeIntervalSince1970)
    let clean = message.hasSuffix("\n") ? message : "\(message)\n"
    Self.appendDevLogBytes(Array("[\(ts)][\(source)] \(clean)".utf8), inPackagePath: packagePath)
  }

  /// Appends raw UTF-8 bytes into `<packagePath>/.serena/dev.log` using bounded tail reads so
  /// oversized external files or FIFOs never cause OOM or blocking hangs.
  public static func appendDevLogBytes(_ bytes: [UInt8], inPackagePath packagePath: String) {
    guard !bytes.isEmpty else { return }
    Self.devLogLock.withLock { _ in
      let stateDir = Self.serenaStateDirectory(forPackagePath: packagePath)
      try? PackageFileSystem.createDirectory(at: stateDir)
      let logPath = Self.devLogFilePath(forPackagePath: packagePath)
      var combined: [UInt8]
      var wasTruncated = false
      do {
        let existing = try BoundedFileReader.readTail(
          at: logPath, maxBytes: Self.maxDevLogBytes, noFollow: true
        )
        combined = existing.bytes
        wasTruncated = existing.truncated
      } catch BoundedFileReadError.notFound {
        combined = []
      } catch {
        return
      }
      if bytes.count > Self.maxDevLogBytes {
        combined = Array(bytes.suffix(Self.maxDevLogBytes))
        wasTruncated = true
      } else {
        combined.append(contentsOf: bytes)
      }
      if wasTruncated || combined.count > Self.maxDevLogBytes {
        let keepTarget = min(combined.count, Self.maxDevLogBytes / 2)
        let cutStart = max(0, combined.count - keepTarget)
        var sliceStart = cutStart
        if let newlineIndex = combined[cutStart...].firstIndex(of: 0x0A),
          newlineIndex + 1 < combined.count
        {
          sliceStart = newlineIndex + 1
        }
        combined = Array(combined[sliceStart...])
      }
      try? POSIXFileIO.writeBytes(combined, to: logPath)
    }
  }

  /// Reads the trailing `maxLines` (clamped `1...2000`) from `logPath` via a non-blocking
  /// `lseek`-bounded regular-file read, never hanging on FIFOs or loading oversized logs into RAM.
  public static func readDevLogTail(
    at logPath: String,
    maxLines: Int = 100
  ) -> DevLogTail {
    let clampedLines = min(max(maxLines, 1), 2_000)
    let tail: (bytes: [UInt8], fileSize: Int64, truncated: Bool)
    do {
      tail = try BoundedFileReader.readTail(
        at: logPath, maxBytes: Self.maxDevLogBytes, noFollow: true
      )
    } catch {
      return DevLogTail(logPath: logPath, exists: false, lines: [], truncated: false)
    }
    var slice = tail.bytes[...]
    if tail.truncated, let firstNewline = slice.firstIndex(of: 0x0A),
      slice.index(after: firstNewline) < slice.endIndex
    {
      slice = slice[slice.index(after: firstNewline)...]
    }
    let decoded = String(decoding: slice, as: UTF8.self)
    var allLines = decoded.split(separator: "\n", omittingEmptySubsequences: false).map {
      line -> String in
      line.hasSuffix("\r") ? String(line.dropLast()) : String(line)
    }
    if allLines.last == "" {
      allLines.removeLast()
    }
    let truncated = tail.truncated || allLines.count > clampedLines
    let trailing =
      allLines.count > clampedLines ? Array(allLines.suffix(clampedLines)) : allLines
    return DevLogTail(logPath: logPath, exists: true, lines: trailing, truncated: truncated)
  }

  /// Reads the trailing `maxLines` from `<packagePath>/.serena/dev.log`.
  public static func readDevLogTail(
    inPackagePath packagePath: String,
    maxLines: Int = 100
  ) -> DevLogTail {
    Self.readDevLogTail(
      at: Self.devLogFilePath(forPackagePath: packagePath),
      maxLines: maxLines
    )
  }

  /// Updates `status`, `lastBuildStatus`, and `updatedAt` in `<packagePath>/.serena/`
  /// `dev-session.json` when a session file exists.
  internal static func updateSessionState(
    inPackagePath packagePath: String,
    status: String,
    lastBuildStatus: String? = nil
  ) {
    guard var current = try? Self.readDevSession(inPackagePath: packagePath) else { return }
    current.status = status
    if let lastBuildStatus {
      current.lastBuildStatus = lastBuildStatus
    }
    current.updatedAt = Int64(Date().timeIntervalSince1970)
    _ = try? Self.writeDevSession(current, inPackagePath: packagePath)
  }

  internal static func buildDebugProduct(
    packagePath: String,
    productName: String,
    traits: [String],
    disableDefaultTraits: Bool
  ) async throws(PackageError) -> String {
    let (buildArgs, showPathArgs) = Self.debugBuildArguments(
      packagePath: packagePath,
      productName: productName,
      traits: traits,
      disableDefaultTraits: disableDefaultTraits
    )
    _ = try await PackageCommandRunner.run("swift", arguments: buildArgs)
    let binOut = try await PackageCommandRunner.run("swift", arguments: showPathArgs)
    let binDir = binOut.stdout.trimmingASCIIWhitespace()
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

  internal static func buildInitialProduct(
    options: DevOptions,
    productName: String
  ) async throws(PackageError) -> String {
    do {
      let binaryPath = try await Self.buildDebugProduct(
        packagePath: options.packagePath,
        productName: productName,
        traits: options.traits,
        disableDefaultTraits: options.disableDefaultTraits
      )
      Self.updateSessionState(
        inPackagePath: options.packagePath, status: "running", lastBuildStatus: "succeeded"
      )
      Self.appendDevLogLine(
        "Build succeeded: \(binaryPath)", source: "build", inPackagePath: options.packagePath
      )
      return binaryPath
    } catch {
      Self.updateSessionState(
        inPackagePath: options.packagePath, status: "build_failed", lastBuildStatus: "failed"
      )
      Self.appendDevLogLine(
        "Build failed: \(error)", source: "build", inPackagePath: options.packagePath
      )
      throw error
    }
  }
}
