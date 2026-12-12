import SerenaCore
import SerenaInspector
import Synchronization
import Testing

@testable import SerenaCLIKit

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Android)
  import Android
#elseif os(Windows)
  import WinSDK
#endif

@Suite("MCP stdio framing, backpressure and cancellation")
struct MCPStdioTests {
  @Test("MCP CLI service group accepts stdin EOF but propagates input failures")
  func stdioGroupCompletion() async throws {
    let failure = PackageError.fileOperationFailed(operation: "read", path: "stdin", reason: "test")
    for error in [nil, failure] {
      let (stream, input) = AsyncThrowingStream.makeStream(of: String.self)
      let replies = Mutex<[String]>([])
      let bridge = MCPServerBridge(
        transport: ReconnectingMCPInspectorTransport(socketPath: "unused.sock"),
        makeLineStream: { stream },
        writeLine: { line in replies.withLock { $0.append(line) } }
      )
      input.yield(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#)
      input.finish(throwing: error)
      if let error {
        await #expect(throws: error) { try await bridge.runStdioGroup() }
      } else {
        try await bridge.runStdioGroup()
      }
      let reply = try #require(replies.withLock { $0.first })
      #expect(try JSONRPCResponse.parse(reply).id == .int(1))
    }
  }

  @Test("Chunk reads wait for the whole preceding batch, without dropping pipelined requests")
  func pullBackpressure() async throws {
    var reads = 0
    var handled = 0
    try await MCPStdioSession.pumpChunks(maxLineBytes: 4) {
      #expect(handled == reads * 128)
      guard reads < 16 else { return [] }
      let base = reads * 128
      reads += 1
      return Array((base..<(base + 128)).map { "\($0)\n" }.joined().utf8)
    } process: { line in
      await Task.yield()
      #expect(line == String(handled))
      handled += 1
    }
    #expect(handled == 2_048)
  }

  @Test("Scanner survives compaction, split UTF-8 and CRLF, and validates the EOF tail")
  func scanner() throws {
    var framer = BoundedLineFramer(maxLineBytes: 4)
    let lines = try framer.append(Array(repeating: 10, count: 4_096) + [0xC3])
    #expect(lines.count == 4_096)
    #expect(try framer.append([0xA9, 0xC3, 0xA9, 13]).isEmpty)
    #expect(try framer.append([10, 13]) == ["éé"])
    #expect(try framer.finish() == "")
    #expect(try framer.finish() == nil)
    #expect(try framer.append([0xC3]).isEmpty)
    #expect(throws: InspectorFramingError.invalidUTF8) { try framer.finish() }
    #expect(throws: InspectorFramingError.lineTooLong(limit: 4)) {
      try framer.append(Array("1234\rx".utf8))
    }
  }

  #if !os(Windows)
    // Darwin updates unrelated F_GETFL bits on a successful pipe write.
    private func nonblockingFlag(_ fd: Int32) throws -> Int32 {
      let flags = fcntl(fd, F_GETFL, 0)
      try #require(flags >= 0)
      return flags & O_NONBLOCK
    }

    @Test(
      "Mixed directions deliver the EOF tail and restore the borrowed descriptors' flags",
      arguments: [false, true]
    )
    func mixedRoundTrip(nonblocking: Bool) async throws {
      let root = try RegressionFS.makeTempDir(prefix: "serena-mixed-mcp")
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }
      let file = try RegressionFS.openPath("\(root)/lines", flags: O_RDWR | O_CREAT, mode: 0o600)
      defer { _ = close(file) }
      let input = try RegressionFS.makePipe()
      defer { _ = close(input.readFD) }
      if nonblocking { try #require(fcntl(input.readFD, F_SETFL, O_NONBLOCK) == 0) }
      let inputFlags = try nonblockingFlag(input.readFD)
      try RegressionFS.writeAll(Array("1234\r\nlast\n\r".utf8), to: input.writeFD)
      _ = close(input.writeFD)
      try await MCPStdioSession.run(inputFD: input.readFD, outputFD: file, maxLineBytes: 4) {
        "[\($0)]"
      }
      #expect(try nonblockingFlag(input.readFD) == inputFlags)
      try #require(lseek(file, 0, SEEK_SET) == 0)
      let output = try RegressionFS.makePipe()
      defer { _ = close(output.readFD) }
      if nonblocking { try #require(fcntl(output.writeFD, F_SETFL, O_NONBLOCK) == 0) }
      let outputFlags = try nonblockingFlag(output.writeFD)
      #if canImport(Darwin)
        let noSigPipe = fcntl(output.writeFD, F_GETNOSIGPIPE, 0)
      #endif
      try await MCPStdioSession.run(inputFD: file, outputFD: output.writeFD) { $0 }
      #if canImport(Darwin)
        #expect(fcntl(output.writeFD, F_GETNOSIGPIPE, 0) == noSigPipe)
      #endif
      #expect(RegressionFS.isDescriptorOpen(file))
      #expect(try nonblockingFlag(output.writeFD) == outputFlags)
      _ = close(output.writeFD)
      #expect(RegressionFS.readAvailable(from: output.readFD) == "[1234]\n[last]\n[]\n")
    }

    @Test("Framing failure restores both pipe descriptors")
    func failedDecoder() async throws {
      let input = try RegressionFS.makePipe()
      defer { _ = close(input.readFD) }
      let output = try RegressionFS.makePipe()
      defer {
        _ = close(output.readFD)
        _ = close(output.writeFD)
      }
      let inputFlags = try nonblockingFlag(input.readFD)
      let outputFlags = try nonblockingFlag(output.writeFD)
      try RegressionFS.writeAll([0xFF, 10], to: input.writeFD)
      _ = close(input.writeFD)
      await #expect(throws: InspectorFramingError.invalidUTF8) {
        try await MCPStdioSession.run(inputFD: input.readFD, outputFD: output.writeFD) { $0 }
      }
      #expect(try nonblockingFlag(input.readFD) == inputFlags)
      #expect(try nonblockingFlag(output.writeFD) == outputFlags)
    }

    @Test("A backpressured final reply is fully flushed before EOF shuts down output")
    func delayedReader() async throws {
      let root = try RegressionFS.makeTempDir(prefix: "serena-flush-mcp")
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }
      let path = "\(root)/lines"
      try POSIXFileIO.writeUTF8("request", to: path)
      let input = try RegressionFS.openPath(path, flags: O_RDONLY)
      defer { _ = close(input) }
      let output = try RegressionFS.makePipe()
      defer {
        _ = close(output.readFD)
        _ = close(output.writeFD)
      }
      try #require(fcntl(output.readFD, F_SETFL, O_NONBLOCK) == 0)
      let reply = String(repeating: "x", count: 1_048_576)
      let task = Task {
        try await MCPStdioSession.run(inputFD: input, outputFD: output.writeFD) { _ in reply }
      }
      defer { task.cancel() }
      let deadline = ContinuousClock.now + .seconds(5)
      var received = ""
      while !received.hasSuffix("\n"), ContinuousClock.now < deadline {
        let chunk = RegressionFS.readAvailable(from: output.readFD)
        if chunk.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        received += chunk
      }
      try #require(received.utf8.count == reply.utf8.count + 1)
      try await task.value
      #expect(received.dropLast() == reply)
    }

    @Test("A reader closing its pipe is normal termination for redirected input")
    func brokenOutput() async throws {
      let root = try RegressionFS.makeTempDir(prefix: "serena-broken-mcp")
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }
      let path = "\(root)/lines"
      try POSIXFileIO.writeUTF8("request", to: path)
      let input = try RegressionFS.openPath(path, flags: O_RDONLY)
      defer { _ = close(input) }
      let output = try RegressionFS.makePipe()
      defer { _ = close(output.writeFD) }
      _ = close(output.readFD)
      let flags = try nonblockingFlag(output.writeFD)
      try await MCPStdioSession.run(inputFD: input, outputFD: output.writeFD) { $0 }
      #expect(try nonblockingFlag(output.writeFD) == flags)
    }
  #endif

  @Test("Cancel while peer holds input open or refuses to read output", arguments: [false, true])
  func cancelStalledPeer(stalledWrite: Bool) async throws {
    #if os(Windows)
      let input = try WindowsPipe()
      let output = try WindowsPipe()
      defer {
        input.closeBoth()
        output.closeBoth()
      }
      try input.sendRequest()
      try await Self.checkCancellation(stalledWrite: stalledWrite) { handleLine in
        try await MCPStdioSession.runWindows(
          inputBits: input.readBits, outputBits: output.writeBits, handleLine: handleLine
        )
      }
    #else
      let root = try RegressionFS.makeTempDir(prefix: "serena-stalled-mcp")
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }
      let path = "\(root)/lines"
      try POSIXFileIO.writeUTF8("request\n", to: path)
      let file = try RegressionFS.openPath(path, flags: O_RDWR)
      defer { _ = close(file) }
      let pipe = try RegressionFS.makePipe()
      defer {
        _ = close(pipe.readFD)
        _ = close(pipe.writeFD)
      }
      let pipeFD = stalledWrite ? pipe.writeFD : pipe.readFD
      let flags = try nonblockingFlag(pipeFD)
      if !stalledWrite { try RegressionFS.writeAll(Array("request\n".utf8), to: pipe.writeFD) }
      try await Self.checkCancellation(stalledWrite: stalledWrite) { handleLine in
        try await MCPStdioSession.run(
          inputFD: stalledWrite ? file : pipe.readFD,
          outputFD: stalledWrite ? pipe.writeFD : file,
          handleLine: handleLine
        )
      }
      #expect(RegressionFS.isDescriptorOpen(file))
      #expect(try nonblockingFlag(pipeFD) == flags)
    #endif
  }

  private static func checkCancellation(
    stalledWrite: Bool,
    run: @escaping @Sendable (@Sendable (String) async -> String?) async throws -> Void
  ) async throws {
    let started = Mutex(false)
    let finished = Mutex(false)
    let response = stalledWrite ? String(repeating: "x", count: 1_048_576) : nil
    let task = Task {
      defer { finished.withLock { $0 = true } }
      try await run { line in
        #expect(line == "request")
        started.withLock { $0 = true }
        return response
      }
    }
    defer { task.cancel() }
    try await waitFor(started)
    try await Task.sleep(for: .milliseconds(100))
    #expect(!finished.withLock { $0 })
    task.cancel()
    // Fail before releasing the peer, but always let the fixture unwind on timeout.
    try await waitFor(finished)
    do {
      try await task.value
    } catch is CancellationError {}
  }

  private static func waitFor(_ flag: borrowing Mutex<Bool>) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !flag.withLock({ $0 }), ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    try #require(flag.withLock { $0 })
  }
}

#if os(Windows)
  @safe
  private struct WindowsPipe: Sendable {
    let readBits: UInt
    let writeBits: UInt

    init() throws {
      var input: HANDLE?
      var output: HANDLE?
      let ok = unsafe CreatePipe(&input, &output, nil, 4_096)
      try #require(ok)
      readBits = UInt(bitPattern: input)
      writeBits = UInt(bitPattern: output)
    }

    func sendRequest() throws {
      var count: DWORD = 0
      let ok = Array("request\n".utf8).withUnsafeBytes { raw in
        unsafe WriteFile(
          HANDLE(bitPattern: writeBits), raw.baseAddress, DWORD(raw.count), &count, nil)
      }
      try #require(ok && count == 8)
    }

    func closeBoth() {
      _ = unsafe CloseHandle(HANDLE(bitPattern: readBits))
      _ = unsafe CloseHandle(HANDLE(bitPattern: writeBits))
    }
  }
#endif
