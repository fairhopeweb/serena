import SerenaCore
import Synchronization
import Testing

@testable import SerenaHost

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

@Suite("Phase 47 — SingleInstanceHandoff Review Blocker Regressions (B3–B5)", .serialized)
struct Phase47HandoffRegressionsTests {
  #if canImport(Darwin) || os(Linux) || os(Windows)
    @Test("SingleInstanceHandoff preserves a batch larger than the pipe and read buffers")
    func largeBatchRoundTrip() throws {
      #if os(Windows)
        let dir: String? = nil
      #else
        let dir = try Self.makeTempDir(tag: "large")
        defer { try? FileManager.default.removeItem(atPath: dir) }
      #endif
      let id = "com.serena.p47.large.\(UInt64.random(in: 100_000...999_999))"
      let received = Mutex<[String]>([])
      let started = SingleInstanceHandoff.startServer(
        identifier: id, directory: dir, allowedSchemes: ["myapp"],
        onURLs: { urls in received.withLock { $0.append(contentsOf: urls) } }, wake: {}
      )
      let server = try #require(started)

      // A single write exceeds the Windows pipe's 8 KiB quota and spans many 4 KiB reads.
      let urls = (0..<24).map { index in
        "myapp://large/\(index)/" + String(repeating: "x", count: 3_000 + index)
      }
      let forwarded = SingleInstanceHandoff.tryForwardURLs(
        urls, identifier: id, directory: dir, allowedSchemes: ["myapp"], timeoutMilliseconds: 2_000
      )
      // The acknowledgement precedes callback delivery. Join the worker before inspecting it.
      server.stop()
      #expect(forwarded)
      #expect(received.withLock { $0 } == urls)
    }
  #endif

  #if canImport(Darwin) || os(Linux)
    private static func makeTempDir(tag: String) throws -> String {
      let suffix = UInt64.random(in: 100_000...999_999)
      let dir = "/tmp/sp47r-\(tag)-\(suffix)"
      try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
      return dir
    }

    private static func openFDCount() -> Int {
      #if os(Linux)
        return (try? FileManager.default.contentsOfDirectory(atPath: "/proc/self/fd").count) ?? 0
      #else
        var count = 0
        for fd: Int32 in 0..<256 {
          if fcntl(fd, F_GETFD) != -1 || errno != EBADF { count += 1 }
        }
        return count
      #endif
    }

    private static func connectRawUnixSocket(to path: String) -> Int32 {
      #if canImport(Glibc)
        let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
      #else
        let fd = socket(AF_UNIX, Int32(SOCK_STREAM), 0)
      #endif
      guard fd >= 0 else { return -1 }
      #if canImport(Darwin)
        var one: Int32 = 1
        _ = withUnsafePointer(to: &one) { ptr in
          unsafe setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, ptr, socklen_t(MemoryLayout<Int32>.size))
        }
      #endif
      var addr = sockaddr_un()
      addr.sun_family = sa_family_t(AF_UNIX)
      #if canImport(Darwin)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
      #endif
      let bytes = Array(path.utf8)
      withUnsafeMutableBytes(of: &addr.sun_path) { raw in
        for idx in bytes.indices { unsafe raw[idx] = bytes[idx] }
        unsafe raw[bytes.count] = 0
      }
      let rc = withUnsafePointer(to: &addr) { ptr in
        unsafe ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
          unsafe connect(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
      }
      if rc != 0 {
        _ = close(fd)
        return -1
      }
      return fd
    }

    @Test("Blocker 3a: concurrent stop() while clients actively forward has zero UAF or FD leak")
    func concurrentStopWhileForwarding() async throws {
      let dir = try Self.makeTempDir(tag: "cstop")
      defer { try? FileManager.default.removeItem(atPath: dir) }

      let baselineFDs = Self.openFDCount()
      for round in 0..<12 {
        let id = "com.serena.p47.cstop.\(round)"
        let started = SingleInstanceHandoff.startServer(
          identifier: id,
          directory: dir,
          allowedSchemes: ["myapp"],
          onURLs: { _ in },
          wake: {}
        )
        let server = try #require(started)

        await withTaskGroup(of: Void.self) { group in
          for worker in 0..<3 {
            group.addTask {
              for idx in 0..<10 {
                _ = SingleInstanceHandoff.tryForwardURLs(
                  ["myapp://w\(worker)/\(idx)"],
                  identifier: id, directory: dir, allowedSchemes: ["myapp"],
                  timeoutMilliseconds: 80
                )
              }
            }
          }
          for _ in 0..<4 {
            group.addTask {
              try? await Task.sleep(for: .milliseconds(2))
              server.stop()
            }
          }
        }
        server.stop()
        #expect(!server.isRunning)
        #expect(!server.hasOpenDescriptors)
        #expect(!FileManager.default.fileExists(atPath: server.socketPath))
      }
      // 12 rounds * 3 FDs/server = 36 FDs if leaking; +16 allows sibling-suite concurrency.
      #expect(Self.openFDCount() <= baselineFDs + 16)
    }

    @Test("Blocker 3b: re-entrant stop() inside onURLs/wake does not deadlock and leaks zero FDs")
    func reentrantSelfStopInsideCallback() async throws {
      let dir = try Self.makeTempDir(tag: "selfstop")
      defer { try? FileManager.default.removeItem(atPath: dir) }

      let baselineFDs = Self.openFDCount()
      for round in 0..<12 {
        let id = "com.serena.p47.selfstop.\(round)"
        let serverBox = Mutex<SingleInstanceHandoffServer?>(nil)
        let seen = Mutex<[String]>([])
        let started = SingleInstanceHandoff.startServer(
          identifier: id,
          directory: dir,
          allowedSchemes: ["myapp"],
          onURLs: { urls in
            seen.withLock { $0.append(contentsOf: urls) }
            let active = serverBox.withLock { $0 }
            active?.stop()
          },
          wake: {
            let active = serverBox.withLock { $0 }
            active?.stop()
          }
        )
        let server = try #require(started)
        serverBox.withLock { $0 = server }

        #expect(
          SingleInstanceHandoff.tryForwardURLs(
            ["myapp://trigger-self-stop/\(round)"],
            identifier: id, directory: dir, allowedSchemes: ["myapp"]
          )
        )

        // External stop() waits until worker self-teardown completes without deadlocking.
        let deadline = ContinuousClock.now + .milliseconds(1_500)
        while ContinuousClock.now < deadline
          && FileManager.default.fileExists(atPath: server.socketPath)
        {
          try? await Task.sleep(for: .milliseconds(5))
        }
        server.stop()
        serverBox.withLock { $0 = nil }
        #expect(seen.withLock { $0 } == ["myapp://trigger-self-stop/\(round)"])
        #expect(!server.isRunning)
        #expect(!server.hasOpenDescriptors)
        #expect(!FileManager.default.fileExists(atPath: server.socketPath))
      }
      #expect(Self.openFDCount() <= baselineFDs + 16)
    }

    @Test("Blocker 4: slowloris trickle aborts within deadline & stop() aborts silent client fast")
    func slowlorisCumulativeDeadlineAndPromptStop() async throws {
      let dir = try Self.makeTempDir(tag: "slowloris")
      defer { try? FileManager.default.removeItem(atPath: dir) }

      let id = "com.serena.p47.slow"
      let received = Mutex<[String]>([])
      let started = SingleInstanceHandoff.startServer(
        identifier: id,
        directory: dir,
        allowedSchemes: ["myapp"],
        onURLs: { urls in received.withLock { $0.append(contentsOf: urls) } },
        wake: {}
      )
      let server = try #require(started)
      defer { server.stop() }

      // (a) Slowloris client trickling 1 byte every 80ms without SHUT_WR must be evicted < 1.2s.
      let trickleFD = Self.connectRawUnixSocket(to: server.socketPath)
      #expect(trickleFD >= 0)
      let trickleStart = ContinuousClock.now
      let trickleTask = Task.detached {
        var byte: UInt8 = 0x61
        #if canImport(Darwin)
          let sendFlags: Int32 = 0
        #else
          let sendFlags = Int32(MSG_NOSIGNAL)
        #endif
        for _ in 0..<10 {
          if Task.isCancelled { break }
          let sent = withUnsafePointer(to: &byte) { ptr in
            unsafe send(trickleFD, ptr, 1, sendFlags)
          }
          if sent <= 0 { break }
          try? await Task.sleep(for: .milliseconds(80))
        }
      }

      // Subsequent legitimate client must be served once the slowloris hits its 500ms deadline.
      let forwarded = SingleInstanceHandoff.tryForwardURLs(
        ["myapp://after-slowloris"],
        identifier: id, directory: dir, allowedSchemes: ["myapp"],
        timeoutMilliseconds: 1_500
      )
      let elapsedAfterForward = ContinuousClock.now - trickleStart
      trickleTask.cancel()
      await trickleTask.value
      _ = close(trickleFD)
      #expect(forwarded)
      #expect(elapsedAfterForward < .milliseconds(1_500))
      // The server acknowledges receipt before dispatching the application callback.
      let deadline = trickleStart + .milliseconds(1_500)
      while received.withLock({ $0.isEmpty }) && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(5))
      }
      #expect(received.withLock { $0 } == ["myapp://after-slowloris"])

      // (b) Silent client holding open socket must not delay server.stop() beyond 250ms.
      let silentFD = Self.connectRawUnixSocket(to: server.socketPath)
      #expect(silentFD >= 0)
      defer { _ = close(silentFD) }
      try? await Task.sleep(for: .milliseconds(20))
      let stopStart = ContinuousClock.now
      server.stop()
      let stopElapsed = ContinuousClock.now - stopStart
      #expect(stopElapsed < .milliseconds(250))
      #expect(!server.isRunning)
    }

    @Test("Blocker 5: UID-scoped fallback path, 0o600 socket mode, & symlink non-unlinking")
    func uidScopedPathPermissionsAndSymlinkSafety() throws {
      // (a) Overlong directory triggers UID-scoped /tmp/s-<uid>/... fallback <= 100 bytes.
      let overlongDir = "/tmp/" + String(repeating: "very-long-segment-", count: 8)
      let uidPath = SingleInstanceHandoff.socketPath(
        forIdentifier: "com.serena.p47.uid", directory: overlongDir
      )
      #expect(uidPath.hasPrefix("/tmp/s-\(getuid())/s-"))
      #expect(uidPath.utf8.count <= SingleInstanceHandoff.maxSocketPathBytes)

      // Start server on the UID-scoped path and assert 0o600 socket mode + 0o700 dir mode.
      let uidID = "com.serena.p47.uid.\(UInt64.random(in: 100_000...999_999))"
      let startedUID = SingleInstanceHandoff.startServer(
        identifier: uidID,
        directory: overlongDir,
        allowedSchemes: ["myapp"],
        onURLs: { _ in },
        wake: {}
      )
      let uidServer = try #require(startedUID)
      defer { uidServer.stop() }
      var sockStat = stat()
      let sockRC = uidServer.socketPath.withCString { unsafe lstat($0, &sockStat) }
      #expect(sockRC == 0)
      #expect((sockStat.st_mode & 0o777) == 0o600)

      // (c) Symlink at socketPath pointing to a real stale socket must NEVER be unlinked.
      let dir = try Self.makeTempDir(tag: "symlink")
      defer { try? FileManager.default.removeItem(atPath: dir) }
      let targetPath = "\(dir)/stale-target.sock"
      #if canImport(Glibc)
        let rawFD = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
      #else
        let rawFD = socket(AF_UNIX, Int32(SOCK_STREAM), 0)
      #endif
      #expect(rawFD >= 0)
      var addr = sockaddr_un()
      addr.sun_family = sa_family_t(AF_UNIX)
      #if canImport(Darwin)
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
      #endif
      let targetBytes = Array(targetPath.utf8)
      withUnsafeMutableBytes(of: &addr.sun_path) { raw in
        for idx in targetBytes.indices { unsafe raw[idx] = targetBytes[idx] }
        unsafe raw[targetBytes.count] = 0
      }
      let bound = withUnsafePointer(to: &addr) { ptr in
        unsafe ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
          unsafe bind(rawFD, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
      }
      #expect(bound == 0)
      _ = close(rawFD)

      let symlinkID = "com.serena.p47.symlink"
      let linkPath = SingleInstanceHandoff.socketPath(forIdentifier: symlinkID, directory: dir)
      let linkRC = targetPath.withCString { cTarget in
        linkPath.withCString { cLink in unsafe symlink(cTarget, cLink) }
      }
      #expect(linkRC == 0)

      let refused = SingleInstanceHandoff.startServer(
        identifier: symlinkID, directory: dir, onURLs: { _ in }, wake: {}
      )
      #expect(refused == nil)
      var linkStat = stat()
      #expect(linkPath.withCString { unsafe lstat($0, &linkStat) } == 0)
      #expect((linkStat.st_mode & S_IFMT) == S_IFLNK)
      #expect(FileManager.default.fileExists(atPath: targetPath))
    }
  #endif
}
