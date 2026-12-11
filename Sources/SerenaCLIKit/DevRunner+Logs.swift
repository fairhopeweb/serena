private import SerenaCore
private import SerenaTesting
private import Synchronization

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

/// Tail snapshot of `<packagePath>/.serena/dev.log`.
package struct DevLogTail: Sendable, Equatable {
  package let logPath: String
  package let exists: Bool
  package let lines: [String]
  package let truncated: Bool

  package init(logPath: String, exists: Bool, lines: [String], truncated: Bool) {
    self.logPath = logPath
    self.exists = exists
    self.lines = lines
    self.truncated = truncated
  }
}

extension DevRunner {
  /// Maximum retained byte size for `<packagePath>/.serena/dev.log` before tail rotation.
  package static let maxDevLogBytes: Int = 1_048_576
  private static let devLogLock = Mutex<Void>(())

  /// Returns `<packagePath>/.serena/dev.log`.
  package static func devLogFilePath(forPackagePath packagePath: String) -> String {
    PackageFileSystem.joinPath(
      Self.serenaStateDirectory(forPackagePath: packagePath),
      "dev.log"
    )
  }

  /// Appends a timestamped structured log line into `<packagePath>/.serena/dev.log` with
  /// bounded size rotation (`maxDevLogBytes`).
  package static func appendDevLogLine(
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
  package static func appendDevLogBytes(_ bytes: [UInt8], inPackagePath packagePath: String) {
    guard !bytes.isEmpty else { return }
    Self.devLogLock.withLock { _ in
      let stateDir = Self.serenaStateDirectory(forPackagePath: packagePath)
      try? PackageFileSystem.createDirectory(at: stateDir)
      let logPath = Self.devLogFilePath(forPackagePath: packagePath)
      var combined: [UInt8]
      var wasTruncated = false
      do {
        let existing = try BoundedFileIO.readTail(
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
  package static func readDevLogTail(
    at logPath: String,
    maxLines: Int = 100
  ) -> DevLogTail {
    let clampedLines = min(max(maxLines, 1), 2_000)
    let tail: (bytes: [UInt8], fileSize: Int64, truncated: Bool)
    do {
      tail = try BoundedFileIO.readTail(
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
    var allLines = slice.split(separator: 0x0A, omittingEmptySubsequences: false).map { line in
      String(decoding: line.last == 0x0D ? line.dropLast() : line, as: UTF8.self)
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
  package static func readDevLogTail(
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
}
