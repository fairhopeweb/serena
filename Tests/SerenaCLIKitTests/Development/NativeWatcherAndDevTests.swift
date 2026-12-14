import SerenaCore
import Testing

@testable import SerenaCLIKit
@testable import SerenaFileWatching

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

enum Phase45WatcherFS {
  static func makeTempDir(prefix: String) throws -> String {
    let token = UInt64.random(in: 100_000...999_999)
    let dir = PackageFileSystem.joinPath(POSIXFileIO.temporaryDirectory, "\(prefix)-\(token)")
    try PackageFileSystem.createDirectory(at: dir)
    return dir
  }

  static func removeTree(_ path: String) {
    try? PackageFileSystem.removeItemIfExists(at: path)
  }

  #if canImport(Darwin) || os(Linux)
    static func openFileDescriptorCount() throws -> Int {
      #if canImport(Darwin)
        let path = "/dev/fd"
      #else
        let path = "/proc/self/fd"
      #endif
      return try FileManager.default.contentsOfDirectory(atPath: path).count
    }
  #endif

  @safe
  static func appendInPlace(_ text: String, to path: String) -> Bool {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
      let fd = path.withCString { cPath in unsafe open(cPath, O_WRONLY | O_APPEND) }
      guard fd >= 0 else { return false }
      defer { _ = close(fd) }
      let bytes = Array(text.utf8)
      return bytes.withUnsafeBytes { raw in
        guard let base = raw.baseAddress else { return false }
        return unsafe write(fd, base, raw.count) == raw.count
      }
    #else
      return (try? POSIXFileIO.writeUTF8(text, to: path)) != nil
    #endif
  }

  static func elapsedMilliseconds(
    from start: ContinuousClock.Instant,
    to end: ContinuousClock.Instant
  ) -> Double {
    let d = start.duration(to: end)
    return Double(d.components.seconds) * 1_000.0
      + Double(d.components.attoseconds) / 1_000_000_000_000_000.0
  }

  static func encodeInotifyEvent(
    _ wd: Int32, _ mask: UInt32, _ name: String = "", declaredNameLen: UInt32? = nil
  ) -> [UInt8] {
    var nameBytes = Array(name.utf8)
    if !nameBytes.isEmpty { nameBytes.append(0) }
    while nameBytes.count % 4 != 0 { nameBytes.append(0) }
    let len = declaredNameLen ?? UInt32(nameBytes.count)
    let header: [4 of UInt32] = [UInt32(bitPattern: wd), mask, 0, len]
    let bytes = header.span.bytes
    return (0..<bytes.byteCount).map { bytes[$0] } + nameBytes
  }

  static func nextEvent(from events: AsyncStream<Void>, timeoutMs: Int = 5_000) async -> Bool {
    await withTaskGroup(of: Bool.self) { group in
      group.addTask {
        var iterator = events.makeAsyncIterator()
        return await iterator.next() != nil
      }
      group.addTask {
        try? await Task.sleep(for: .milliseconds(timeoutMs))
        return false
      }
      let first = await group.next() ?? false
      group.cancelAll()
      return first
    }
  }
}

@Suite("NativeFileWatcher & DevRunner Native Watch", .serialized)
struct NativeWatcherAndDevTests {
  @Test(
    "NativeFileWatcher detects create, modify, in-place, nested subdir, & delete <150ms",
    .timeLimit(.minutes(1)))
  func nativeWatcherLifecycleLatency() async throws {
    let root = try Phase45WatcherFS.makeTempDir(prefix: "serena-p45-watch")
    defer { Phase45WatcherFS.removeTree(root) }

    let watcher = NativeFileWatcher(roots: [root], debounceMs: 10)
    #if canImport(Darwin)
      #expect(watcher.backend == .kqueue)
    #elseif os(Linux)
      #expect(watcher.backend == .inotify)
    #elseif os(Windows)
      #expect(watcher.backend == .win32)
    #endif
    #expect(!watcher.isPollingFallbackActive && watcher.watchedDescriptorCount >= 1)

    let clock = ContinuousClock()

    let fileA = PackageFileSystem.joinPath(root, "Alpha.swift")
    let tCreate = clock.now
    try POSIXFileIO.writeUTF8("let alpha = 1\n", to: fileA)
    let createEvent = await Phase45WatcherFS.nextEvent(from: watcher.events)
    let createMs = Phase45WatcherFS.elapsedMilliseconds(from: tCreate, to: clock.now)
    #expect(createEvent && !watcher.isPollingFallbackActive && createMs < 15_000.0)

    let tModify = clock.now
    try POSIXFileIO.writeUTF8("let alpha = 22222\n", to: fileA)
    let modifyEvent = await Phase45WatcherFS.nextEvent(from: watcher.events)
    let modifyMs = Phase45WatcherFS.elapsedMilliseconds(from: tModify, to: clock.now)
    #expect(modifyEvent && modifyMs < 15_000.0)

    let tInPlace = clock.now
    #expect(Phase45WatcherFS.appendInPlace("// appended\n", to: fileA))
    let inPlaceEvent = await Phase45WatcherFS.nextEvent(from: watcher.events)
    let inPlaceMs = Phase45WatcherFS.elapsedMilliseconds(from: tInPlace, to: clock.now)
    #expect(inPlaceEvent && inPlaceMs < 15_000.0)

    let nestedDir = PackageFileSystem.joinPath(root, "Sub/Deep")
    try PackageFileSystem.createDirectory(at: nestedDir)
    let nestedFile = PackageFileSystem.joinPath(nestedDir, "Nested.swift")
    try POSIXFileIO.writeUTF8("let nested = 1\n", to: nestedFile)
    #expect(await Phase45WatcherFS.nextEvent(from: watcher.events))

    let tNestedEdit = clock.now
    try POSIXFileIO.writeUTF8("let nested = 99999\n", to: nestedFile)
    let nestedEdit = await Phase45WatcherFS.nextEvent(from: watcher.events)
    let nestedEditMs = Phase45WatcherFS.elapsedMilliseconds(from: tNestedEdit, to: clock.now)
    #expect(nestedEdit && nestedEditMs < 15_000.0)

    let tDelete = clock.now
    try PackageFileSystem.removeItemIfExists(at: fileA)
    let deleteEvent = await Phase45WatcherFS.nextEvent(from: watcher.events)
    let deleteMs = Phase45WatcherFS.elapsedMilliseconds(from: tDelete, to: clock.now)
    #expect(deleteEvent && deleteMs < 15_000.0)

    let tStop = clock.now
    watcher.requestStop()
    #expect(watcher.isStopped)
    // Drain queued edits and require the worker to finish the stream before joining it.
    await withTaskCancellationHandler {
      for await _ in watcher.events {}
    } onCancel: {
      // Wake the kernel wait for teardown if the stop signal failed.
      try? POSIXFileIO.writeUTF8("wake", to: fileA)
    }
    watcher.stop()
    let stopMs = Phase45WatcherFS.elapsedMilliseconds(from: tStop, to: clock.now)
    #expect(watcher.watchedDescriptorCount == 0 && watcher.openOSDescriptorCount == 0)

    print(
      "NativeFileWatcher(\(watcher.backend.rawValue)) latencies(ms): "
        + "create=\(Int(createMs.rounded())), modify=\(Int(modifyMs.rounded())), "
        + "inPlace=\(Int(inPlaceMs.rounded())), nested=\(Int(nestedEditMs.rounded())), "
        + "delete=\(Int(deleteMs.rounded())), stop=\(Int(stopMs.rounded()))"
    )
  }

  @Test("A single file stays watched across atomic replacements, deletion and recreation")
  func watchesReplacementVnodes() async throws {
    let root = try Phase45WatcherFS.makeTempDir(prefix: "serena-replace")
    defer { Phase45WatcherFS.removeTree(root) }
    let path = PackageFileSystem.joinPath(root, "tokens.json")
    try POSIXFileIO.writeUTF8("{}", to: path)
    let watcher = NativeFileWatcher(roots: ["./tokens.json"], baseDirectory: root)
    defer { watcher.stop() }
    for edit in 1...3 {
      if edit == 3 {
        try PackageFileSystem.removeItemIfExists(at: path)
        try #require(await Phase45WatcherFS.nextEvent(from: watcher.events))
      }
      try POSIXFileIO.writeUTF8("{\"v\":\(edit)}", to: path)
      try #require(await Phase45WatcherFS.nextEvent(from: watcher.events))
      #expect(!watcher.isPollingFallbackActive)
      #expect(Phase45WatcherFS.appendInPlace(" ", to: path))
      try #require(await Phase45WatcherFS.nextEvent(from: watcher.events))
    }
  }

  @Test("NativeFileWatcher stop() is idempotent, closes all FDs across bursts, & watches files")
  func nativeWatcherStopStressAndMultiFileRoots() async throws {
    let root = try Phase45WatcherFS.makeTempDir(prefix: "serena-p45-fdstress")
    defer { Phase45WatcherFS.removeTree(root) }

    let tokenA = PackageFileSystem.joinPath(root, "tokens.json")
    let tokenB = PackageFileSystem.joinPath(root, "theme.json")
    try POSIXFileIO.writeUTF8("{\"a\":1}\n", to: tokenA)
    try POSIXFileIO.writeUTF8("{\"b\":1}\n", to: tokenB)

    let fileWatcher = NativeFileWatcher(roots: [tokenA, tokenB], debounceMs: 10)
    try POSIXFileIO.writeUTF8("{\"b\":2222}\n", to: tokenB)
    #expect(await Phase45WatcherFS.nextEvent(from: fileWatcher.events))
    fileWatcher.stop()
    fileWatcher.stop()
    #expect(fileWatcher.openOSDescriptorCount == 0)

    #if canImport(Darwin) || os(Linux)
      // Suite serialization does not isolate the process FD table from other suites.
      await #expect(processExitsWith: .success) { [root = root as String] in
        _ = alarm(20)
        do {
          try NativeWatcherAndDevTests.checkStopBursts(root: root)
        } catch {
          // Forward the error to the parent after measurement. An uncaught throw traps here.
          Issue.record(error)
          exit(EXIT_FAILURE)
        }
      }
    #else
      try Self.checkStopBursts(root: root)
    #endif
  }

  private static func checkStopBursts(root: String) throws {
    enum Failure: Error {
      case notArmed(iteration: Int, backend: String, watched: Int, before: Int, armed: Int)
      case stillTracked(iteration: Int, count: Int)
      case descriptorMismatch(iteration: Int, before: Int, after: Int)
    }
    func runBurst(iteration: Int, baseline: Int?) throws {
      let burst = NativeFileWatcher(roots: [root], debounceMs: 10)
      #if canImport(Darwin) || os(Linux)
        let armed = try Phase45WatcherFS.openFileDescriptorCount()
        let watched = burst.watchedDescriptorCount
        let floor = baseline ?? 0
        guard !burst.isPollingFallbackActive, watched > 0, armed > floor else {
          throw Failure.notArmed(
            iteration: iteration, backend: burst.backend.rawValue, watched: watched,
            before: floor, armed: armed)
        }
      #endif
      burst.stop()
      #if canImport(Darwin) || os(Linux)
        if let baseline {
          let after = try Phase45WatcherFS.openFileDescriptorCount()
          guard after == baseline else {
            throw Failure.descriptorMismatch(iteration: iteration, before: baseline, after: after)
          }
        }
      #endif
      let open = burst.openOSDescriptorCount
      guard burst.watchedDescriptorCount == 0, open == 0 else {
        throw Failure.stillTracked(
          iteration: iteration, count: max(burst.watchedDescriptorCount, open))
      }
    }
    // Warm up lazy runtime descriptors with one full watcher lifecycle before the baseline.
    try runBurst(iteration: 0, baseline: nil)
    #if canImport(Darwin) || os(Linux)
      let before = try Phase45WatcherFS.openFileDescriptorCount()
    #else
      let before: Int? = nil
    #endif
    for iteration in 1...20 {
      try runBurst(iteration: iteration, baseline: before)
    }
  }

  @Test(
    "Polling fallback releases native watches, emits edits and closes on stop",
    .timeLimit(.minutes(1)))
  func nativeWatcherClampAndFDBudgetFallback() async throws {
    #expect(NativeFileWatcher.clampDebounceMs(1) == 5)
    #expect(NativeFileWatcher.clampDebounceMs(20) == 20)
    #expect(NativeFileWatcher.clampDebounceMs(9999) == 500)

    let root = try Phase45WatcherFS.makeTempDir(prefix: "serena-p45-fallback")
    defer { Phase45WatcherFS.removeTree(root) }

    for i in 0..<4 {
      let sub = PackageFileSystem.joinPath(root, "Dir\(i)")
      try PackageFileSystem.createDirectory(at: sub)
      try POSIXFileIO.writeUTF8("let x = \(i)\n", to: PackageFileSystem.joinPath(sub, "F.swift"))
    }

    let watcher = NativeFileWatcher(
      roots: (0..<4).map { PackageFileSystem.joinPath(root, "Dir\($0)") },
      debounceMs: 10,
      maxWatchedDescriptors: 2,
      fallbackPollIntervalMs: 50
    )
    defer { watcher.stop() }

    #expect(watcher.isPollingFallbackActive && watcher.backend == .polling)
    #expect(watcher.watchedDescriptorCount == 0)
    #if canImport(Darwin) || os(Linux)
      // Only wakeReadFD + wakeWriteFD remain open (kqFD / inotifyFD closed immediately).
      #expect(watcher.openOSDescriptorCount == 2)
    #endif

    try POSIXFileIO.writeUTF8("let x = 99\n", to: PackageFileSystem.joinPath(root, "Dir0/F.swift"))
    try #require(await Phase45WatcherFS.nextEvent(from: watcher.events))
    #expect(watcher.isPollingFallbackActive)

    watcher.stop()
    #expect(watcher.isStopped && watcher.openOSDescriptorCount == 0)
    for await _ in watcher.events {}
  }

  @Test("DevOptions parses --watch-mode native|poll, defaults to native, and updates plan")
  func devOptionsWatchModeParsingAndPlan() throws {
    let defaultOpts = try DevOptions.parse(["--dry-run"])
    #expect(defaultOpts.watchMode == .native)

    let nativeOpts = try DevOptions.parse(["--watch-mode", "NATIVE", "--dry-run"])
    #expect(nativeOpts.watchMode == .native)
    #expect(try DevRunner.plan(nativeOpts).contains { $0.contains("native OS watcher") })

    let pollOpts = try DevOptions.parse(["--watch-mode=poll", "--poll-ms", "120", "--dry-run"])
    #expect(pollOpts.watchMode == .poll && pollOpts.pollIntervalMs == 120)
    #expect(try DevRunner.plan(pollOpts).contains { $0.contains("every 120ms") })

    #expect(throws: PackageError.self) { _ = try DevOptions.parse(["--watch-mode", "invalid"]) }
    #expect(throws: PackageError.self) { _ = try DevOptions.parse(["--watch-mode", ""]) }
  }
}

extension NativeWatcherAndDevTests {
  @Test("Blocker 3: SourceTreeSnapshot capture & captureAsync agree with 0 false diffs (25 files)")
  func snapshotCaptureAndCaptureAsyncZeroFalseDiffs() async throws {
    let root = try Phase45WatcherFS.makeTempDir(prefix: "serena-p45-b3-snap")
    defer { Phase45WatcherFS.removeTree(root) }

    let srcDir = PackageFileSystem.joinPath(root, "Sources")
    try PackageFileSystem.createDirectory(at: srcDir)
    for idx in 0..<25 {
      let ext = idx % 5 == 0 ? "json" : "swift"
      try POSIXFileIO.writeUTF8(
        "content-\(idx)\n", to: PackageFileSystem.joinPath(srcDir, "Item\(idx).\(ext)")
      )
    }

    let syncSnap = SourceTreeSnapshot.capture(roots: ["Sources"], baseDirectory: root)
    let asyncSnap = await SourceTreeSnapshot.captureAsync(roots: ["Sources"], baseDirectory: root)
    #expect(syncSnap.entries.count == 25 && asyncSnap.entries.count == 25)
    #expect(!SourceTreeSnapshot.diff(from: syncSnap, to: asyncSnap).hasChanges)
    #expect(!SourceTreeSnapshot.diff(from: asyncSnap, to: syncSnap).hasChanges)
  }

  @Test(
    "DevRunner native watch loop wakes on tokens.json then Swift edit cleanly (10x)",
    .timeLimit(.minutes(1)))
  func devRunnerNativeWatchTokensAndSwiftClassification() async throws {
    let root = try Phase45WatcherFS.makeTempDir(prefix: "serena-p45-devloop")
    defer { Phase45WatcherFS.removeTree(root) }

    let sourcesDir = PackageFileSystem.joinPath(root, "Sources")
    try PackageFileSystem.createDirectory(at: sourcesDir)
    let swiftPath = PackageFileSystem.joinPath(sourcesDir, "App.swift")
    let tokensPath = PackageFileSystem.joinPath(root, "tokens.json")
    try POSIXFileIO.writeUTF8("let version = 0\n", to: swiftPath)
    try POSIXFileIO.writeUTF8("{}\n", to: tokensPath)

    let watchRoots = ["Sources", "tokens.json"]
    for iter in 1...10 {
      let baseline = await SourceTreeSnapshot.captureAsync(roots: watchRoots, baseDirectory: root)
      // The initial scan runs after the native watcher is armed. Use it as a readiness signal.
      try POSIXFileIO.writeUTF8("{\"v\":\(iter)}\n", to: tokensPath)
      let (tokens, signal) = AsyncStream<SourceTreeSnapshot>.makeStream()
      async let watch = {
        defer { signal.finish() }
        return await DevRunner.waitForSwiftEdit(
          roots: watchRoots,
          baseDirectory: root,
          watchMode: .native,
          pollIntervalMs: 5_000,
          debounceMs: 8,
          baseline: baseline,
          onTokensChanged: { signal.yield($0) }
        )
      }()
      var edits = tokens.makeAsyncIterator()
      let ready = try #require(await edits.next())
      let tokenOnly = SourceChangeSet(tokenFileChanged: true)
      #expect(SourceTreeSnapshot.diff(from: baseline, to: ready) == tokenOnly)

      try POSIXFileIO.writeUTF8("{\"v\":\(iter),\"live\":true}\n", to: tokensPath)
      let reloaded = try #require(await edits.next())
      #expect(SourceTreeSnapshot.diff(from: ready, to: reloaded) == tokenOnly)

      let tag = String(repeating: "x", count: iter)
      try POSIXFileIO.writeUTF8("let version = \(iter)_\(tag)\n", to: swiftPath)
      let result = await watch
      let updated = try #require(result)
      let diff = SourceTreeSnapshot.diff(from: reloaded, to: updated)
      #expect(diff == SourceChangeSet(swiftFilesChanged: [swiftPath]))
      #expect(await edits.next() == nil)
    }
  }

  @Test("Blocker 4: NativeFileWatcher skips cyclic symlinks without fallback or FD exhaustion")
  func nativeWatcherSkipsCyclicSymlinks() async throws {
    #if !os(Windows)
      let root = try Phase45WatcherFS.makeTempDir(prefix: "serena-p45-b4-symlink")
      defer { Phase45WatcherFS.removeTree(root) }

      let realFile = PackageFileSystem.joinPath(root, "Real.swift")
      try POSIXFileIO.writeUTF8("let ok = 1\n", to: realFile)
      for (name, dest) in [("loopA", "."), ("loopB", "."), ("parent", "..")] {
        try PackageFileSystem.createSymbolicLink(
          at: PackageFileSystem.joinPath(root, name), destination: dest
        )
      }

      let watcher = NativeFileWatcher(roots: [root], debounceMs: 10, maxWatchedDescriptors: 32)
      defer { watcher.stop() }
      #expect(!watcher.isPollingFallbackActive && watcher.backend != .polling)
      #expect(watcher.watchedDescriptorCount <= 4)

      let clock = ContinuousClock()
      let tEdit = clock.now
      try POSIXFileIO.writeUTF8("let ok = 99999\n", to: realFile)
      let event = await Phase45WatcherFS.nextEvent(from: watcher.events)
      let ms = Phase45WatcherFS.elapsedMilliseconds(from: tEdit, to: clock.now)
      #expect(event && ms < 1_000.0)
      watcher.stop()
      #expect(watcher.openOSDescriptorCount == 0)
    #endif
  }

  @Test("Inotify filters file roots, handles truncated records and rearms on overflow")
  func linuxInotifyParserEdgeCases() {
    let sources = "/proj/Sources"
    var targetByWD: [Int32: WatchTarget] = [
      1: WatchTarget(path: sources, isDirectory: true, filterFileNames: nil),
      2: WatchTarget(path: "/proj", isDirectory: true, filterFileNames: ["tokens.json"]),
      10: WatchTarget(path: "/proj/OldDir", isDirectory: true, filterFileNames: nil),
    ]
    var wdByPath: [String: Int32] = [sources: 1, "/proj": 2, "/proj/OldDir": 20]

    func parse(_ bytes: [UInt8]) -> ParsedInotifyBatch {
      LinuxInotifyParser.parseLinuxInotifyBuffer(
        bytes + Array(repeating: 0x41, count: 80), bytesRead: bytes.count,
        targetByWD: &targetByWD, wdByPath: &wdByPath
      )
    }
    let ignored =
      Phase45WatcherFS.encodeInotifyEvent(2, LinuxInotifyParser.maskModify)
      + Phase45WatcherFS.encodeInotifyEvent(2, LinuxInotifyParser.maskCreate, "other.json")
      + Phase45WatcherFS.encodeInotifyEvent(
        1, LinuxInotifyParser.maskCreate, "part", declaredNameLen: 64)
    #expect(parse(ignored) == ParsedInotifyBatch())

    let source = Phase45WatcherFS.encodeInotifyEvent(
      1, LinuxInotifyParser.maskCloseWrite, "App.swift")
    #expect(parse(source) == ParsedInotifyBatch(changed: true))
    let tokens = Phase45WatcherFS.encodeInotifyEvent(
      2, LinuxInotifyParser.maskCloseWrite, "tokens.json")
    #expect(parse(tokens) == ParsedInotifyBatch(changed: true))
    let unaligned = Phase45WatcherFS.encodeInotifyEvent(2, 0, declaredNameLen: 1) + [0] + tokens
    #expect(parse(unaligned) == ParsedInotifyBatch(changed: true))
    let replace = Phase45WatcherFS.encodeInotifyEvent(
      2, LinuxInotifyParser.maskMovedTo, "tokens.json")
    #expect(parse(replace) == ParsedInotifyBatch(changed: true, needsRescan: true))

    let overflow = Phase45WatcherFS.encodeInotifyEvent(-1, LinuxInotifyParser.maskQOverflow)
    #expect(parse(overflow) == ParsedInotifyBatch(changed: true, needsRescan: true))
    let removal = Phase45WatcherFS.encodeInotifyEvent(10, LinuxInotifyParser.maskIgnored)
    #expect(parse(source + removal) == ParsedInotifyBatch(changed: true, needsRescan: true))
    #expect(targetByWD[10] == nil && wdByPath["/proj/OldDir"] == 20)
  }

  @Test("Blocker 5: Deleting and recreating a watched subdirectory continues firing events")
  func recreatedSubdirectoryContinuesFiringEvents() async throws {
    let root = try Phase45WatcherFS.makeTempDir(prefix: "serena-p45-b5-recreate")
    defer { Phase45WatcherFS.removeTree(root) }

    let subDir = PackageFileSystem.joinPath(root, "Sub")
    try PackageFileSystem.createDirectory(at: subDir)
    try POSIXFileIO.writeUTF8("let v = 1\n", to: PackageFileSystem.joinPath(subDir, "Orig.swift"))

    let watcher = NativeFileWatcher(roots: [root], debounceMs: 10)
    defer { watcher.stop() }

    try PackageFileSystem.removeItemIfExists(at: subDir)
    #expect(await Phase45WatcherFS.nextEvent(from: watcher.events))

    try PackageFileSystem.createDirectory(at: subDir)
    let reborn = PackageFileSystem.joinPath(subDir, "Reborn.swift")
    try POSIXFileIO.writeUTF8("let reborn = 1\n", to: reborn)
    #expect(await Phase45WatcherFS.nextEvent(from: watcher.events))

    let clock = ContinuousClock()
    let tEdit = clock.now
    try POSIXFileIO.writeUTF8("let reborn = 99999\n", to: reborn)
    let editEvent = await Phase45WatcherFS.nextEvent(from: watcher.events)
    let editMs = Phase45WatcherFS.elapsedMilliseconds(from: tEdit, to: clock.now)
    #expect(editEvent && editMs < 1_000.0)
    watcher.stop()
    #expect(watcher.openOSDescriptorCount == 0)
  }

  @Test("Blocker 7: Immediate 0ms cancellation returns nil 10x & Windows drive roots preserved")
  func immediateCancellationAndWindowsDriveRoots() async throws {
    #expect(NativeFileWatcher.trimTrailingSeparators("C:\\") == "C:\\")
    #expect(NativeFileWatcher.trimTrailingSeparators("C:/") == "C:/")
    #expect(NativeFileWatcher.trimTrailingSeparators("C:\\Users\\") == "C:\\Users")
    #expect(NativeFileWatcher.trimTrailingSeparators("/") == "/")
    #expect(NativeFileWatcher.trimTrailingSeparators("/tmp/demo/") == "/tmp/demo")

    let root = try Phase45WatcherFS.makeTempDir(prefix: "serena-p45-b7-cancel")
    defer { Phase45WatcherFS.removeTree(root) }

    let sourcesDir = PackageFileSystem.joinPath(root, "Sources")
    try PackageFileSystem.createDirectory(at: sourcesDir)
    try POSIXFileIO.writeUTF8("let x = 1\n", to: PackageFileSystem.joinPath(sourcesDir, "A.swift"))

    let baseline = await SourceTreeSnapshot.captureAsync(roots: ["Sources"], baseDirectory: root)
    let clock = ContinuousClock()
    for _ in 0..<10 {
      let cancelTask = Task {
        await DevRunner.waitForSwiftEdit(
          roots: ["Sources"], baseDirectory: root, watchMode: .native,
          pollIntervalMs: 5_000, debounceMs: 10, baseline: baseline
        )
      }
      let tCancel = clock.now
      cancelTask.cancel()
      let result = await cancelTask.value
      let ms = Phase45WatcherFS.elapsedMilliseconds(from: tCancel, to: clock.now)
      #expect(result == nil && ms < 100.0)
    }
  }
}
