#if !os(WASI) && canImport(SystemPackage) && !os(Windows)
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
#elseif os(Windows)
  private import WinSDK
#endif

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

/// Result of an atomic file replacement or rename syscall.
package enum CoreFileReplaceResult: Sendable, Equatable {
  case ok
  case failed(operation: String, reason: String)
}

/// Stable single-FD regular-file identity metadata for TOCTOU-checked cache reads.
package struct CoreFileIdentity: Hashable, Sendable {
  package let mtimeSec: Int64
  package let mtimeNsec: Int64
  package let fileSize: UInt64

  package init(mtimeSec: Int64, mtimeNsec: Int64, fileSize: UInt64) {
    self.mtimeSec = mtimeSec
    self.mtimeNsec = mtimeNsec
    self.fileSize = fileSize
  }
}

/// Outcome of a single-FD bounded regular-file load with identity caching.
package enum CoreIdentityFileLoadOutcome<Cached: Sendable>: Sendable {
  case cached(Cached)
  case read(bytes: [UInt8], metadata: CoreFileIdentity, afterMetadata: CoreFileIdentity?)
}

/// `@safe` leaf isolating POSIX and Win32 atomic file replacement, cleanup, PID, and single-FD
/// identity checks so `SerenaUI` stays free of `unsafe` and C stdlib imports.
@safe
package enum CoreAtomicFileIO {
  /// Returns the current process identifier (`0` on platforms without OS PIDs).
  package static func currentProcessID() -> Int32 {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      return Int32(getpid())
    #elseif os(Windows)
      return Int32(bitPattern: GetCurrentProcessId())
    #else
      return 0
    #endif
  }

  /// Atomically replaces `targetPath` with `tempPath` (applying `0o600` mode on POSIX when
  /// `restrictPermissions` is `true`).
  package static func atomicReplace(
    tempPath: String,
    targetPath: String,
    restrictPermissions: Bool = true
  ) -> CoreFileReplaceResult {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      if restrictPermissions {
        let status = tempPath.withCString { cPath in unsafe chmod(cPath, 0o600) }
        guard status == 0 else { return .failed(operation: "chmod", reason: "errno \(errno)") }
      }
      let rc: Int32 = tempPath.withCString { src in
        targetPath.withCString { dst in
          unsafe rename(src, dst)
        }
      }
      if rc != 0 {
        return .failed(operation: "rename", reason: "errno \(errno)")
      }
      return .ok
    #elseif os(Windows)
      let moved: Bool = tempPath.withCString(encodedAs: UTF16.self) { srcWide in
        targetPath.withCString(encodedAs: UTF16.self) { dstWide in
          unsafe MoveFileExW(
            srcWide,
            dstWide,
            DWORD(MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)
          )
        }
      }
      if !moved {
        return .failed(operation: "MoveFileExW", reason: "win32 error \(GetLastError())")
      }
      return .ok
    #else
      do {
        if FileManager.default.fileExists(atPath: targetPath) {
          try FileManager.default.removeItem(atPath: targetPath)
        }
        try FileManager.default.moveItem(atPath: tempPath, toPath: targetPath)
        return .ok
      } catch {
        return .failed(operation: "replace", reason: "\(error)")
      }
    #endif
  }

  /// Best-effort atomic rename without changing permissions (e.g. quarantining corrupt files).
  package static func renameReplacingBestEffort(from sourcePath: String, to destPath: String) {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      _ = sourcePath.withCString { src in
        destPath.withCString { dst in
          unsafe rename(src, dst)
        }
      }
    #elseif os(Windows)
      _ = sourcePath.withCString(encodedAs: UTF16.self) { srcWide in
        destPath.withCString(encodedAs: UTF16.self) { dstWide in
          unsafe MoveFileExW(srcWide, dstWide, DWORD(MOVEFILE_REPLACE_EXISTING))
        }
      }
    #else
      try? FileManager.default.removeItem(atPath: destPath)
      try? FileManager.default.moveItem(atPath: sourcePath, toPath: destPath)
    #endif
  }

  /// Best-effort file removal ignoring missing-file errors.
  package static func removeFileBestEffort(at path: String) {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      _ = path.withCString { cPath in unsafe unlink(cPath) }
    #elseif os(Windows)
      _ = path.withCString(encodedAs: UTF16.self) { wide in
        unsafe DeleteFileW(wide)
      }
    #else
      try? FileManager.default.removeItem(atPath: path)
    #endif
  }

  /// Reads a non-empty regular file up to `maxFileBytes` on a single descriptor (on POSIX) while
  /// allowing an immediate cache hit after the initial `fstat` and returning post-read metadata for
  /// TOCTOU consistency verification.
  package static func loadRegularFileWithIdentity<Cached: Sendable>(
    at path: String,
    maxFileBytes: Int,
    lookupCached: (CoreFileIdentity) -> Cached?,
    onAfterInitialStat: (() -> Void)? = nil
  ) -> CoreIdentityFileLoadOutcome<Cached>? {
    guard maxFileBytes > 0, !path.isEmpty, !path.utf8.contains(0) else { return nil }
    #if !os(WASI) && canImport(SystemPackage) && !os(Windows)
      guard let fd = try? BoundedFileIO.openPOSIX(path: path, noFollow: false) else { return nil }
      defer { try? fd.close() }

      guard let metaBefore = statRegularFD(fd.rawValue, maxFileBytes: maxFileBytes) else {
        return nil
      }
      if let hit = lookupCached(metaBefore) { return .cached(hit) }

      onAfterInitialStat?()
      guard
        let read = try? BoundedFileIO.readPOSIX(
          fd: fd, fileSize: Int64(metaBefore.fileSize), maxBytes: maxFileBytes, tail: false
        ), !read.bytes.isEmpty
      else { return nil }
      let metaAfter = statRegularFD(fd.rawValue, maxFileBytes: maxFileBytes)
      return .read(bytes: read.bytes, metadata: metaBefore, afterMetadata: metaAfter)
    #else
      guard let metaBefore = statRegularPathFallback(path, maxFileBytes: maxFileBytes) else {
        return nil
      }
      if let hit = lookupCached(metaBefore) { return .cached(hit) }
      onAfterInitialStat?()
      guard let bytes = try? BoundedFileIO.readAll(at: path, maxBytes: maxFileBytes),
        !bytes.isEmpty
      else { return nil }
      let metaAfter = statRegularPathFallback(path, maxFileBytes: maxFileBytes)
      return .read(bytes: bytes, metadata: metaBefore, afterMetadata: metaAfter)
    #endif
  }

  #if !os(WASI) && canImport(SystemPackage) && !os(Windows)
    private static func statRegularFD(_ fd: Int32, maxFileBytes: Int) -> CoreFileIdentity? {
      var st = stat()
      guard unsafe fstat(fd, &st) == 0 else { return nil }
      guard (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else { return nil }
      guard st.st_size > 0 else { return nil }
      let size = UInt64(st.st_size)
      guard size <= UInt64(maxFileBytes) else { return nil }
      #if canImport(Darwin)
        let mtimeSec = Int64(st.st_mtimespec.tv_sec)
        let mtimeNsec = Int64(st.st_mtimespec.tv_nsec)
      #else
        let mtimeSec = Int64(st.st_mtim.tv_sec)
        let mtimeNsec = Int64(st.st_mtim.tv_nsec)
      #endif
      return CoreFileIdentity(mtimeSec: mtimeSec, mtimeNsec: mtimeNsec, fileSize: size)
    }
  #else
    private static func statRegularPathFallback(
      _ path: String,
      maxFileBytes: Int
    ) -> CoreFileIdentity? {
      guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
        (attrs[.type] as? FileAttributeType) == .typeRegular
      else {
        return nil
      }
      let size: UInt64
      if let n = attrs[.size] as? UInt64 {
        size = n
      } else if let n = attrs[.size] as? Int64, n > 0 {
        size = UInt64(n)
      } else if let n = attrs[.size] as? Int, n > 0 {
        size = UInt64(n)
      } else {
        return nil
      }
      guard size > 0 && size <= UInt64(maxFileBytes) else { return nil }
      let date = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
      let sec = Int64(date)
      let nsec = Int64((date - Double(sec)) * 1_000_000_000.0)
      return CoreFileIdentity(mtimeSec: sec, mtimeNsec: nsec, fileSize: size)
    }
  #endif
}
