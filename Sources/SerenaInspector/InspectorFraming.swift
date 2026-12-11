package import NIOCore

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

/// Framing errors raised when a peer sends an oversized, non-UTF-8, or newline-injected frame.
package enum InspectorFramingError: Error, Sendable, Equatable {
  case lineTooLong(limit: Int)
  case invalidUTF8
  case embeddedNewline
}

/// Isolated `@safe` platform helpers verifying socket file type before unlinking Unix sockets.
@safe
package enum POSIXSocketSupport {
  package enum PathKind: Sendable, Equatable {
    case missing
    case socket
    case nonSocket
    case failed(Int32)
  }

  package static func inspectPath(_ path: String) -> PathKind {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      var info = stat()
      let status = path.withCString { pointer in
        unsafe lstat(pointer, &info)
      }
      if status != 0 {
        let code = errno
        return code == ENOENT ? .missing : .failed(code)
      }
      if (UInt32(info.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFSOCK) {
        return .socket
      }
      return .nonSocket
    #elseif os(Windows)
      let attrs = path.withCString(encodedAs: UTF16.self) { wide in
        unsafe GetFileAttributesW(wide)
      }
      if attrs == INVALID_FILE_ATTRIBUTES {
        let code = GetLastError()
        if code == DWORD(ERROR_FILE_NOT_FOUND) || code == DWORD(ERROR_PATH_NOT_FOUND) {
          return .missing
        }
        return .failed(Int32(truncatingIfNeeded: code))
      }
      let isReparse = (attrs & DWORD(FILE_ATTRIBUTE_REPARSE_POINT)) != 0
      let isDir = (attrs & DWORD(FILE_ATTRIBUTE_DIRECTORY)) != 0
      if isReparse && !isDir {
        var findData = WIN32_FIND_DATAW()
        let rawHandle = path.withCString(encodedAs: UTF16.self) { wide in
          unsafe FindFirstFileW(wide, &findData)
        }
        if let handle = unsafe rawHandle, unsafe handle != INVALID_HANDLE_VALUE {
          _ = unsafe FindClose(handle)
          if findData.dwReserved0 == DWORD(0x8000_0023) {
            return .socket
          }
        }
      }
      return .nonSocket
    #else
      return .missing
    #endif
  }

  package static func removeStaleSocketIfSafe(
    at path: String
  ) throws(InspectorServerError) {
    switch inspectPath(path) {
    case .missing:
      return
    case .nonSocket:
      throw .unixSocketPathNotASocket(path: path)
    case .failed(let code):
      throw .unixSocketCleanupFailed(path: path, errno: code)
    case .socket:
      #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
        let rc = path.withCString { pointer in
          unsafe unlink(pointer)
        }
        if rc != 0 {
          let code = errno
          if code != ENOENT {
            throw .unixSocketCleanupFailed(path: path, errno: code)
          }
        }
      #elseif os(Windows)
        let ok = path.withCString(encodedAs: UTF16.self) { wide in
          unsafe DeleteFileW(wide)
        }
        if !ok {
          let code = GetLastError()
          if code != DWORD(ERROR_FILE_NOT_FOUND) {
            throw .unixSocketCleanupFailed(
              path: path,
              errno: Int32(truncatingIfNeeded: code)
            )
          }
        }
      #endif
    }
  }

  package static func unlinkIfSocket(path: String) {
    guard inspectPath(path) == .socket else { return }
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      _ = path.withCString { pointer in
        unsafe unlink(pointer)
      }
    #elseif os(Windows)
      _ = path.withCString(encodedAs: UTF16.self) { wide in
        unsafe DeleteFileW(wide)
      }
    #endif
  }
}

/// Amortized O(N) newline-delimited UTF-8 byte-chunk framer (`\n` / `\r\n`) shared by
/// `SerenaInspector` and `SerenaCLIKit` MCP stdio transports.
package struct BoundedLineFramer: Sendable {
  package static let defaultMaxLineBytes: Int = 4_194_304

  package let maxLineBytes: Int
  private var storage: [UInt8] = []
  private var readHead: Int = 0
  private var scannedOffset: Int = 0

  package init(maxLineBytes: Int = defaultMaxLineBytes) {
    self.maxLineBytes = max(maxLineBytes, 1)
  }

  /// Appends incoming `bytes`, returning all completed UTF-8 lines (stripping a trailing `\r`).
  package mutating func append(_ bytes: [UInt8]) throws(InspectorFramingError) -> [String] {
    if !bytes.isEmpty { storage.append(contentsOf: bytes) }
    var lines: [String] = []
    var cursor = scannedOffset
    while cursor < storage.count {
      if storage[cursor] == 0x0A {
        lines.append(
          try Self.decodeBoundedLine(
            from: storage,
            start: readHead,
            end: cursor,
            maxLineBytes: maxLineBytes
          )
        )
        readHead = cursor + 1
      }
      cursor += 1
    }
    scannedOffset = storage.count

    let pendingLength = storage.count - readHead
    let effectivePending =
      (pendingLength > 0 && storage[storage.count - 1] == 0x0D)
      ? (pendingLength - 1)
      : pendingLength
    if effectivePending > maxLineBytes {
      throw .lineTooLong(limit: maxLineBytes)
    }
    compactIfNeeded()
    return lines
  }

  /// Flushes any trailing unterminated bytes at EOF as a final validated UTF-8 line.
  package mutating func finish() throws(InspectorFramingError) -> String? {
    defer {
      storage.removeAll(keepingCapacity: false)
      readHead = 0
      scannedOffset = 0
    }
    guard readHead < storage.count else { return nil }
    return try Self.decodeBoundedLine(
      from: storage,
      start: readHead,
      end: storage.count,
      maxLineBytes: maxLineBytes
    )
  }

  private mutating func compactIfNeeded() {
    if readHead == storage.count {
      storage.removeAll(keepingCapacity: true)
      readHead = 0
      scannedOffset = 0
    } else if readHead >= 4_096 && readHead * 2 >= storage.count {
      storage.removeFirst(readHead)
      scannedOffset -= readHead
      readHead = 0
    }
  }

  private static func decodeBoundedLine(
    from storage: [UInt8],
    start: Int,
    end: Int,
    maxLineBytes: Int
  ) throws(InspectorFramingError) -> String {
    var lineEnd = end
    if lineEnd > start && storage[lineEnd - 1] == 0x0D { lineEnd -= 1 }
    if (lineEnd - start) > maxLineBytes {
      throw .lineTooLong(limit: maxLineBytes)
    }
    guard let decoded = String(validating: storage[start..<lineEnd], as: UTF8.self) else {
      throw .invalidUTF8
    }
    return decoded
  }
}

/// Bounded O(N) newline-delimited UTF-8 frame decoder (`\n` / `\r\n`) protecting against DoS.
package struct LineFramingDecoder: ByteToMessageDecoder {
  package typealias InboundOut = String

  private let maxLineBytes: Int
  private var scannedBytes: Int = 0

  package init(maxLineBytes: Int) {
    self.maxLineBytes = max(maxLineBytes, 1)
  }

  package mutating func decode(
    context: ChannelHandlerContext,
    buffer: inout ByteBuffer
  ) throws -> DecodingState {
    let view = buffer.readableBytesView
    let startOffset = min(scannedBytes, view.count)
    let searchSlice = view.dropFirst(startOffset)
    if let newlineIndex = searchSlice.firstIndex(of: 0x0A) {
      let rawLength = view.distance(from: view.startIndex, to: newlineIndex)
      scannedBytes = 0
      let effectiveLength =
        (rawLength > 0 && view[view.index(view.startIndex, offsetBy: rawLength - 1)] == 0x0D)
        ? (rawLength - 1)
        : rawLength
      if effectiveLength > maxLineBytes {
        throw InspectorFramingError.lineTooLong(limit: maxLineBytes)
      }
      var bytes = buffer.readBytes(length: rawLength) ?? []
      buffer.moveReaderIndex(forwardBy: 1)
      if bytes.last == 0x0D {
        bytes.removeLast()
      }
      guard let line = String(validating: bytes, as: UTF8.self) else {
        throw InspectorFramingError.invalidUTF8
      }
      context.fireChannelRead(wrapInboundOut(line))
      return .continue
    }
    let effectivePending =
      (buffer.readableBytes > 0 && view.last == 0x0D)
      ? (buffer.readableBytes - 1)
      : buffer.readableBytes
    if effectivePending > maxLineBytes {
      scannedBytes = 0
      throw InspectorFramingError.lineTooLong(limit: maxLineBytes)
    }
    scannedBytes = view.count
    return .needMoreData
  }

  package mutating func decodeLast(
    context: ChannelHandlerContext,
    buffer: inout ByteBuffer,
    seenEOF: Bool
  ) throws -> DecodingState {
    while buffer.readableBytes > 0 {
      let state = try decode(context: context, buffer: &buffer)
      if state == .needMoreData {
        break
      }
    }
    scannedBytes = 0
    if buffer.readableBytes > 0 {
      let remaining = buffer.readableBytes
      var bytes = buffer.readBytes(length: remaining) ?? []
      if bytes.last == 0x0D {
        bytes.removeLast()
      }
      if bytes.count > maxLineBytes {
        throw InspectorFramingError.lineTooLong(limit: maxLineBytes)
      }
      if !bytes.isEmpty {
        guard let line = String(validating: bytes, as: UTF8.self) else {
          throw InspectorFramingError.invalidUTF8
        }
        context.fireChannelRead(wrapInboundOut(line))
      }
    }
    return .needMoreData
  }
}

/// Newline-delimited UTF-8 frame encoder rejecting embedded CR/LF frame injection.
package struct LineFramingEncoder: MessageToByteEncoder {
  package typealias OutboundIn = String

  package init() {}

  package func encode(data: String, out: inout ByteBuffer) throws {
    if data.utf8.contains(where: { $0 == 0x0A || $0 == 0x0D }) {
      throw InspectorFramingError.embeddedNewline
    }
    out.reserveCapacity(minimumWritableBytes: data.utf8.count + 1)
    out.writeString(data)
    out.writeInteger(UInt8(0x0A))
  }
}
