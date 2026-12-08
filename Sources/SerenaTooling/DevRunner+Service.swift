private import Logging
internal import ServiceLifecycle
internal import Subprocess
internal import Synchronization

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
