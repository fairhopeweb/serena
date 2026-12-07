#if os(Windows)
  private import WinSDK

  extension POSIXFileIO {
    internal static func windowsReadBytes(at path: String) throws(FileIOError) -> [UInt8] {
      let rawHandle = path.withCString(encodedAs: UTF16.self) { wide in
        unsafe CreateFileW(
          wide,
          DWORD(GENERIC_READ),
          DWORD(FILE_SHARE_READ),
          nil,
          DWORD(OPEN_EXISTING),
          DWORD(FILE_ATTRIBUTE_NORMAL),
          nil
        )
      }
      guard let handle = unsafe rawHandle, unsafe handle != INVALID_HANDLE_VALUE else {
        throw .openFailed(path: path, errno: Int32(truncatingIfNeeded: GetLastError()))
      }
      defer { _ = unsafe CloseHandle(handle) }

      var result: [UInt8] = []
      var scratch = [UInt8](repeating: 0, count: 16_384)
      while true {
        var bytesRead: DWORD = 0
        let ok = scratch.withUnsafeMutableBytes { raw in
          unsafe ReadFile(handle, raw.baseAddress, DWORD(raw.count), &bytesRead, nil)
        }
        guard ok else {
          throw .readFailed(path: path, errno: Int32(truncatingIfNeeded: GetLastError()))
        }
        if bytesRead == 0 { break }
        result.append(contentsOf: scratch[0..<Int(bytesRead)])
      }
      return result
    }

    internal static func windowsWriteBytes(
      _ bytes: [UInt8],
      to path: String
    ) throws(FileIOError) {
      let rawHandle = path.withCString(encodedAs: UTF16.self) { wide in
        unsafe CreateFileW(
          wide,
          DWORD(GENERIC_WRITE),
          0,
          nil,
          DWORD(CREATE_ALWAYS),
          DWORD(FILE_ATTRIBUTE_NORMAL),
          nil
        )
      }
      guard let handle = unsafe rawHandle, unsafe handle != INVALID_HANDLE_VALUE else {
        throw .openFailed(path: path, errno: Int32(truncatingIfNeeded: GetLastError()))
      }
      defer { _ = unsafe CloseHandle(handle) }

      var written = 0
      while written < bytes.count {
        var stepWritten: DWORD = 0
        let remaining = bytes.count - written
        let ok = bytes.withUnsafeBytes { raw in
          guard let base = raw.baseAddress else { return false }
          let ptr = unsafe base.advanced(by: written)
          return unsafe WriteFile(handle, ptr, DWORD(remaining), &stepWritten, nil)
        }
        guard ok && stepWritten > 0 else {
          throw .writeFailed(path: path, errno: Int32(truncatingIfNeeded: GetLastError()))
        }
        written += Int(stepWritten)
      }
    }

    internal static func windowsFileExists(at path: String) -> Bool {
      path.withCString(encodedAs: UTF16.self) { wide in
        unsafe GetFileAttributesW(wide) != INVALID_FILE_ATTRIBUTES
      }
    }

    internal static func windowsIsExecutableFile(at path: String) -> Bool {
      let attrs = path.withCString(encodedAs: UTF16.self) { wide in
        unsafe GetFileAttributesW(wide)
      }
      guard attrs != INVALID_FILE_ATTRIBUTES && (attrs & DWORD(FILE_ATTRIBUTE_DIRECTORY)) == 0
      else {
        return false
      }
      let lower = path.lowercased()
      return lower.hasSuffix(".exe") || lower.hasSuffix(".bat") || lower.hasSuffix(".cmd")
        || lower.hasSuffix(".com")
    }

    internal static func windowsFileStat(at path: String) -> POSIXFileStat? {
      var data = WIN32_FILE_ATTRIBUTE_DATA()
      let ok = path.withCString(encodedAs: UTF16.self) { wide in
        unsafe GetFileAttributesExW(wide, GetFileExInfoStandard, &data)
      }
      guard ok else { return nil }
      let ticks =
        (UInt64(data.ftLastWriteTime.dwHighDateTime) << 32)
        | UInt64(data.ftLastWriteTime.dwLowDateTime)
      let unixEpochTicks: UInt64 = 116_444_736_000_000_000
      let seconds = ticks >= unixEpochTicks ? Double(ticks - unixEpochTicks) * 1e-7 : 0.0
      let size = (Int64(data.nFileSizeHigh) << 32) | Int64(data.nFileSizeLow)
      return POSIXFileStat(modificationTime: seconds, size: size)
    }

    internal static func windowsRemoveIfExists(at path: String) -> Bool {
      path.withCString(encodedAs: UTF16.self) { wide in
        unsafe DeleteFileW(wide)
      }
    }

    internal static func windowsEnvironmentVariable(_ name: String) -> String? {
      name.withCString(encodedAs: UTF16.self) { wideName in
        let required = unsafe GetEnvironmentVariableW(wideName, nil, 0)
        guard required > 0 else { return nil }
        var buffer = [WCHAR](repeating: 0, count: Int(required))
        let written = buffer.withUnsafeMutableBufferPointer { buf in
          guard let base = buf.baseAddress else { return DWORD(0) }
          return unsafe GetEnvironmentVariableW(wideName, base, DWORD(buf.count))
        }
        guard written < DWORD(buffer.count) else { return nil }
        if written == 0 && GetLastError() != 0 { return nil }
        return String(decoding: buffer[0..<Int(written)], as: UTF16.self)
      }
    }

    internal static func windowsCurrentProcessID() -> Int32 {
      Int32(truncatingIfNeeded: GetCurrentProcessId())
    }

    internal static func windowsTemporaryDirectory() -> String {
      var buffer = [WCHAR](repeating: 0, count: 512)
      let written = buffer.withUnsafeMutableBufferPointer { buf in
        guard let base = buf.baseAddress else { return DWORD(0) }
        return unsafe GetTempPathW(DWORD(buf.count), base)
      }
      if written > 0 && written < DWORD(buffer.count) {
        var path = String(decoding: buffer[0..<Int(written)], as: UTF16.self)
        while path.count > 3 && (path.hasSuffix("\\") || path.hasSuffix("/")) {
          path.removeLast()
        }
        return path
      }
      return Self.windowsEnvironmentVariable("TEMP")
        ?? Self.windowsEnvironmentVariable("TMP")
        ?? "."
    }
  }
#endif
