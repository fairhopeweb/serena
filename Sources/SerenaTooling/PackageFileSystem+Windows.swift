#if os(Windows)
  private import WinSDK

  extension PackageFileSystem {
    internal static func windowsFileExists(at path: String) -> Bool {
      path.withCString(encodedAs: UTF16.self) { wide in
        unsafe GetFileAttributesW(wide) != INVALID_FILE_ATTRIBUTES
      }
    }

    internal static func windowsIsRegularFile(at path: String) -> Bool {
      let attrs = path.withCString(encodedAs: UTF16.self) { wide in
        unsafe GetFileAttributesW(wide)
      }
      return attrs != INVALID_FILE_ATTRIBUTES && (attrs & DWORD(FILE_ATTRIBUTE_DIRECTORY)) == 0
    }

    internal static func windowsIsDirectory(at path: String) -> Bool {
      let attrs = path.withCString(encodedAs: UTF16.self) { wide in
        unsafe GetFileAttributesW(wide)
      }
      return attrs != INVALID_FILE_ATTRIBUTES && (attrs & DWORD(FILE_ATTRIBUTE_DIRECTORY)) != 0
    }

    internal static func windowsFileSize(at path: String) -> Int64 {
      var data = WIN32_FILE_ATTRIBUTE_DATA()
      let ok = path.withCString(encodedAs: UTF16.self) { wide in
        unsafe GetFileAttributesExW(wide, GetFileExInfoStandard, &data)
      }
      guard ok else { return 0 }
      return (Int64(data.nFileSizeHigh) << 32) | Int64(data.nFileSizeLow)
    }

    internal static func windowsEnvironmentVariable(_ name: String) -> String? {
      guard !name.isEmpty && !name.utf8.contains(0) else { return nil }
      return name.withCString(encodedAs: UTF16.self) { wideName in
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

    internal static func windowsCreateDirectory(at path: String) throws(PackageError) {
      if Self.windowsIsDirectory(at: path) {
        return
      }
      let normalized = Self.normalizeWindowsSeparators(path)
      let segments = normalized.split(separator: "\\", omittingEmptySubsequences: true)
      var current = normalized.hasPrefix("\\\\") ? "\\\\" : ""
      for segment in segments {
        if current.isEmpty {
          current = String(segment)
        } else if current.hasSuffix("\\") {
          current += String(segment)
        } else {
          current += "\\\(segment)"
        }
        if current.count == 2 && current.hasSuffix(":") {
          continue
        }
        let ok = current.withCString(encodedAs: UTF16.self) { wide in
          unsafe CreateDirectoryW(wide, nil)
        }
        if !ok {
          let err = GetLastError()
          if err != DWORD(ERROR_ALREADY_EXISTS) || !Self.windowsIsDirectory(at: current) {
            throw .fileOperationFailed(operation: "mkdir", path: current, reason: "win32 \(err)")
          }
        }
      }
    }

    internal static func windowsContentsOfDirectory(at path: String) throws(PackageError)
      -> [String]
    {
      let pattern = Self.normalizeWindowsSeparators(path) + "\\*"
      var findData = WIN32_FIND_DATAW()
      let rawHandle = pattern.withCString(encodedAs: UTF16.self) { wide in
        unsafe FindFirstFileW(wide, &findData)
      }
      guard let handle = unsafe rawHandle, unsafe handle != INVALID_HANDLE_VALUE else {
        throw .fileOperationFailed(
          operation: "FindFirstFileW",
          path: path,
          reason: "win32 \(GetLastError())"
        )
      }
      defer {
        _ = unsafe FindClose(handle)
      }
      var entries: [String] = []
      while true {
        let name = Self.decodeFindFileName(&findData)
        if !name.isEmpty && name != "." && name != ".." {
          entries.append(name)
        }
        if !(unsafe FindNextFileW(handle, &findData)) {
          let err = GetLastError()
          if err != DWORD(ERROR_NO_MORE_FILES) {
            throw .fileOperationFailed(
              operation: "FindNextFileW",
              path: path,
              reason: "win32 \(err)"
            )
          }
          break
        }
      }
      return entries.sorted()
    }

    internal static func windowsRemoveItemIfExists(at path: String) throws(PackageError) {
      let attrs = path.withCString(encodedAs: UTF16.self) { wide in
        unsafe GetFileAttributesW(wide)
      }
      guard attrs != INVALID_FILE_ATTRIBUTES else { return }
      if (attrs & DWORD(FILE_ATTRIBUTE_DIRECTORY)) != 0 {
        for child in try Self.windowsContentsOfDirectory(at: path) {
          try Self.windowsRemoveItemIfExists(at: Self.joinPath(path, child))
        }
        let ok = path.withCString(encodedAs: UTF16.self) { wide in
          unsafe RemoveDirectoryW(wide)
        }
        if !ok {
          throw .fileOperationFailed(
            operation: "RemoveDirectoryW",
            path: path,
            reason: "win32 \(GetLastError())"
          )
        }
      } else {
        let ok = path.withCString(encodedAs: UTF16.self) { wide in
          unsafe DeleteFileW(wide)
        }
        if !ok {
          throw .fileOperationFailed(
            operation: "DeleteFileW",
            path: path,
            reason: "win32 \(GetLastError())"
          )
        }
      }
    }

    internal static func windowsCopyRegularFile(
      from source: String,
      to destination: String,
      overwrite: Bool
    ) throws(PackageError) {
      guard Self.windowsIsRegularFile(at: source) else {
        throw .fileOperationFailed(operation: "copy", path: source, reason: "expected regular file")
      }
      if Self.normalizeWindowsPathKey(source) == Self.normalizeWindowsPathKey(destination) {
        throw .fileOperationFailed(
          operation: "copy",
          path: destination,
          reason: "source and destination refer to the same file"
        )
      }
      let ok = source.withCString(encodedAs: UTF16.self) { wideSrc in
        destination.withCString(encodedAs: UTF16.self) { wideDst in
          unsafe CopyFileW(wideSrc, wideDst, !overwrite)
        }
      }
      if !ok {
        throw .fileOperationFailed(
          operation: "CopyFileW",
          path: destination,
          reason: "win32 \(GetLastError())"
        )
      }
    }

    internal static func windowsCopyItem(
      from source: String,
      to destination: String,
      overwrite: Bool
    ) throws(PackageError) {
      let srcKey = Self.normalizeWindowsPathKey(source)
      let dstKey = Self.normalizeWindowsPathKey(destination)
      if srcKey == dstKey || dstKey.hasPrefix(srcKey + "\\") {
        throw .fileOperationFailed(
          operation: "copy",
          path: destination,
          reason: "source and destination overlap"
        )
      }
      if overwrite {
        try Self.windowsRemoveItemIfExists(at: destination)
      }
      if Self.windowsIsDirectory(at: source) {
        try Self.windowsCreateDirectory(at: destination)
        for child in try Self.windowsContentsOfDirectory(at: source) {
          try Self.windowsCopyItem(
            from: Self.joinPath(source, child),
            to: Self.joinPath(destination, child),
            overwrite: true
          )
        }
      } else {
        try Self.windowsCopyRegularFile(from: source, to: destination, overwrite: overwrite)
      }
    }

    internal static func windowsReadBytes(at path: String) throws(PackageError) -> [UInt8] {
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
        throw .fileOperationFailed(
          operation: "read",
          path: path,
          reason: "win32 \(GetLastError())"
        )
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
          throw .fileOperationFailed(
            operation: "read",
            path: path,
            reason: "win32 \(GetLastError())"
          )
        }
        if bytesRead == 0 { break }
        result.append(contentsOf: scratch[0..<Int(bytesRead)])
      }
      return result
    }

    internal static func windowsWriteBytes(
      _ bytes: [UInt8],
      to path: String
    ) throws(PackageError) {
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
        throw .fileOperationFailed(
          operation: "write",
          path: path,
          reason: "win32 \(GetLastError())"
        )
      }
      defer { _ = unsafe CloseHandle(handle) }
      var writtenTotal = 0
      while writtenTotal < bytes.count {
        var stepWritten: DWORD = 0
        let remaining = bytes.count - writtenTotal
        let ok = bytes.withUnsafeBytes { raw in
          guard let base = raw.baseAddress else { return false }
          let ptr = unsafe base.advanced(by: writtenTotal)
          return unsafe WriteFile(handle, ptr, DWORD(remaining), &stepWritten, nil)
        }
        guard ok && stepWritten > 0 else {
          throw .fileOperationFailed(
            operation: "write",
            path: path,
            reason: "win32 \(GetLastError())"
          )
        }
        writtenTotal += Int(stepWritten)
      }
    }

    private static func decodeFindFileName(_ data: inout WIN32_FIND_DATAW) -> String {
      withUnsafeBytes(of: &data.cFileName) { raw in
        var units: [UInt16] = []
        let count = raw.count / 2
        units.reserveCapacity(min(count, 64))
        for i in 0..<count {
          let unit = unsafe raw.loadUnaligned(fromByteOffset: i * 2, as: UInt16.self)
          if unit == 0 { break }
          units.append(unit)
        }
        return String(decoding: units, as: UTF16.self)
      }
    }

    private static func normalizeWindowsSeparators(_ path: String) -> String {
      String(path.map { $0 == "/" ? "\\" : $0 })
    }

    private static func normalizeWindowsPathKey(_ path: String) -> String {
      var norm = Self.normalizeWindowsSeparators(path).lowercased()
      while norm.count > 1 && norm.hasSuffix("\\") {
        norm.removeLast()
      }
      return norm
    }
  }
#endif
