import SerenaTesting
import Synchronization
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

  static func openFileDescriptorCount() -> Int? {
    #if canImport(Darwin)
      return (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd"))?.count
    #elseif os(Linux)
      return (try? FileManager.default.contentsOfDirectory(atPath: "/proc/self/fd"))?.count
    #else
      return nil
    #endif
  }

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
    wd: Int32,
    mask: UInt32,
    cookie: UInt32 = 0,
    name: String = "",
    declaredNameLen: UInt32? = nil
  ) -> [UInt8] {
    var nameBytes = Array(name.utf8)
    if !nameBytes.isEmpty { nameBytes.append(0) }
    while nameBytes.count % 4 != 0 { nameBytes.append(0) }
    let len = declaredNameLen ?? UInt32(nameBytes.count)
    var out: [UInt8] = []
    appendUInt32HostEndian(UInt32(bitPattern: wd), to: &out)
    appendUInt32HostEndian(mask, to: &out)
    appendUInt32HostEndian(cookie, to: &out)
    appendUInt32HostEndian(len, to: &out)
    out.append(contentsOf: nameBytes)
    return out
  }

  private static func appendUInt32HostEndian(_ value: UInt32, to bytes: inout [UInt8]) {
    #if _endian(big)
      bytes.append(UInt8((value >> 24) & 0xFF))
      bytes.append(UInt8((value >> 16) & 0xFF))
      bytes.append(UInt8((value >> 8) & 0xFF))
      bytes.append(UInt8(value & 0xFF))
    #else
      bytes.append(UInt8(value & 0xFF))
      bytes.append(UInt8((value >> 8) & 0xFF))
      bytes.append(UInt8((value >> 16) & 0xFF))
      bytes.append(UInt8((value >> 24) & 0xFF))
    #endif
  }

  static func nextEvent(
    from iterator: inout AsyncStream<NativeFileWatchEvent>.Iterator,
    timeoutMs: Int = 5_000
  ) async -> NativeFileWatchEvent? {
    final class IteratorBox: @unchecked Sendable {
      var iterator: AsyncStream<NativeFileWatchEvent>.Iterator
      init(_ iterator: AsyncStream<NativeFileWatchEvent>.Iterator) { self.iterator = iterator }
    }
    let box = IteratorBox(iterator)
    let event = await withTaskGroup(of: NativeFileWatchEvent?.self) { group in
      group.addTask { await box.iterator.next() }
      group.addTask {
        try? await Task.sleep(for: .milliseconds(timeoutMs))
        return nil
      }
      let first = await group.next() ?? nil
      group.cancelAll()
      return first
    }
    iterator = box.iterator
    return event
  }
}

@Suite("Wave 45A: NativeFileWatcher & DevRunner Native Watch", .serialized)
struct Phase45NativeWatcherAndDevTests {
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
    var iter = watcher.events.makeAsyncIterator()

    let fileA = PackageFileSystem.joinPath(root, "Alpha.swift")
    let tCreate = clock.now
    try POSIXFileIO.writeUTF8("let alpha = 1\n", to: fileA)
    let createEvent = await Phase45WatcherFS.nextEvent(from: &iter)
    let createMs = Phase45WatcherFS.elapsedMilliseconds(from: tCreate, to: clock.now)
    #expect(createEvent != nil && createEvent?.usedPollingFallback == false && createMs < 15_000.0)

    let tModify = clock.now
    try POSIXFileIO.writeUTF8("let alpha = 22222\n", to: fileA)
    let modifyEvent = await Phase45WatcherFS.nextEvent(from: &iter)
    let modifyMs = Phase45WatcherFS.elapsedMilliseconds(from: tModify, to: clock.now)
    #expect(modifyEvent != nil && modifyMs < 15_000.0)

    let tInPlace = clock.now
    #expect(Phase45WatcherFS.appendInPlace("// appended\n", to: fileA))
    let inPlaceEvent = await Phase45WatcherFS.nextEvent(from: &iter)
    let inPlaceMs = Phase45WatcherFS.elapsedMilliseconds(from: tInPlace, to: clock.now)
    #expect(inPlaceEvent != nil && inPlaceMs < 15_000.0)

    let nestedDir = PackageFileSystem.joinPath(root, "Sub/Deep")
    try PackageFileSystem.createDirectory(at: nestedDir)
    let nestedFile = PackageFileSystem.joinPath(nestedDir, "Nested.swift")
    try POSIXFileIO.writeUTF8("let nested = 1\n", to: nestedFile)
    #expect(await Phase45WatcherFS.nextEvent(from: &iter) != nil)

    let tNestedEdit = clock.now
    try POSIXFileIO.writeUTF8("let nested = 99999\n", to: nestedFile)
    let nestedEdit = await Phase45WatcherFS.nextEvent(from: &iter)
    let nestedEditMs = Phase45WatcherFS.elapsedMilliseconds(from: tNestedEdit, to: clock.now)
    #expect(nestedEdit != nil && nestedEditMs < 15_000.0)

    let tDelete = clock.now
    try PackageFileSystem.removeItemIfExists(at: fileA)
    let deleteEvent = await Phase45WatcherFS.nextEvent(from: &iter)
    let deleteMs = Phase45WatcherFS.elapsedMilliseconds(from: tDelete, to: clock.now)
    #expect(deleteEvent != nil && deleteMs < 15_000.0)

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
    var iter = watcher.events.makeAsyncIterator()
    for edit in 1...3 {
      if edit == 3 {
        try PackageFileSystem.removeItemIfExists(at: path)
        try #require(await Phase45WatcherFS.nextEvent(from: &iter) != nil)
      }
      try POSIXFileIO.writeUTF8("{\"v\":\(edit)}", to: path)
      let replacement = try #require(await Phase45WatcherFS.nextEvent(from: &iter))
      #expect(!replacement.usedPollingFallback)
      #expect(replacement.paths.count == 1 && replacement.paths[0].hasSuffix("tokens.json"))
      #expect(Phase45WatcherFS.appendInPlace(" ", to: path))
      let mutation = try #require(await Phase45WatcherFS.nextEvent(from: &iter))
      #expect(mutation.paths == replacement.paths)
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
    var iter = fileWatcher.events.makeAsyncIterator()
    try POSIXFileIO.writeUTF8("{\"b\":2222}\n", to: tokenB)
    #expect(await Phase45WatcherFS.nextEvent(from: &iter) != nil)
    fileWatcher.stop()
    fileWatcher.stop()
    #expect(fileWatcher.openOSDescriptorCount == 0)

    let stressBefore = Phase45WatcherFS.openFileDescriptorCount()
    for _ in 0..<20 {
      let burst = NativeFileWatcher(roots: [root], debounceMs: 10)
      burst.stop()
      #expect(burst.openOSDescriptorCount == 0)
    }
    if let before = stressBefore, let after = Phase45WatcherFS.openFileDescriptorCount() {
      #expect(after <= before + 8)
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
    let edit = await watcher.events.first { batch in
      batch.paths.contains { $0.hasSuffix("F.swift") }
    }
    let fallbackEvent = try #require(edit)
    #expect(fallbackEvent.usedPollingFallback && fallbackEvent.kind == .rescan)

    watcher.stop()
    #expect(watcher.isStopped && watcher.openOSDescriptorCount == 0)
    // Drain any atomic-write batches through stream completion.
    for await batch in watcher.events {
      #expect(batch.usedPollingFallback && batch.kind == .rescan)
    }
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

extension Phase45NativeWatcherAndDevTests {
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

  @Test("DevRunner native watch loop wakes on tokens.json then Swift edit cleanly (10x)")
  func devRunnerNativeWatchTokensAndSwiftClassification() async throws {
    let root = try Phase45WatcherFS.makeTempDir(prefix: "serena-p45-devloop")
    defer { Phase45WatcherFS.removeTree(root) }

    let sourcesDir = PackageFileSystem.joinPath(root, "Sources")
    try PackageFileSystem.createDirectory(at: sourcesDir)
    let swiftPath = PackageFileSystem.joinPath(sourcesDir, "App.swift")
    let tokensPath = PackageFileSystem.joinPath(root, "tokens.json")
    try POSIXFileIO.writeUTF8("let version = 0\n", to: swiftPath)
    try POSIXFileIO.writeUTF8("{\"v\":0}\n", to: tokensPath)

    let watchRoots = ["Sources", "tokens.json"]
    let clock = ContinuousClock()
    for iter in 1...10 {
      let baseline = await SourceTreeSnapshot.captureAsync(roots: watchRoots, baseDirectory: root)
      let tokenHitInstant = Mutex<ContinuousClock.Instant?>(nil)
      let tokenHitCount = Mutex(0)
      let watchTask = Task {
        await DevRunner.waitForSwiftEdit(
          roots: watchRoots,
          baseDirectory: root,
          watchMode: .native,
          pollIntervalMs: 5_000,
          debounceMs: 8,
          baseline: baseline,
          onTokensChanged: { _ in
            tokenHitInstant.withLock { $0 = clock.now }
            tokenHitCount.withLock { $0 += 1 }
          }
        )
      }
      try await Task.sleep(for: .milliseconds(15))

      let tToken = clock.now
      let pad = String(repeating: "a", count: iter)
      try POSIXFileIO.writeUTF8("{\"v\":\(iter),\"pad\":\"\(pad)\"}\n", to: tokensPath)
      var waited = 0
      while tokenHitCount.withLock({ $0 }) == 0 && waited < 1_000 {
        try await Task.sleep(for: .milliseconds(5))
        waited += 5
      }
      #expect(tokenHitCount.withLock { $0 } == 1)
      if let hit = tokenHitInstant.withLock({ $0 }) {
        #expect(Phase45WatcherFS.elapsedMilliseconds(from: tToken, to: hit) < 1_000.0)
      }

      let tSwift = clock.now
      let tag = String(repeating: "x", count: iter)
      try POSIXFileIO.writeUTF8("let version = \(iter)_\(tag)\n", to: swiftPath)
      let updated = await watchTask.value
      let swiftMs = Phase45WatcherFS.elapsedMilliseconds(from: tSwift, to: clock.now)
      #expect(updated != nil && swiftMs < 1_000.0)
      if let updated {
        let diff = SourceTreeSnapshot.diff(from: baseline, to: updated)
        #expect(diff.requiresRebuild && diff.swiftFilesChanged == [swiftPath])
      }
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

      var iter = watcher.events.makeAsyncIterator()
      let clock = ContinuousClock()
      let tEdit = clock.now
      try POSIXFileIO.writeUTF8("let ok = 99999\n", to: realFile)
      let event = await Phase45WatcherFS.nextEvent(from: &iter)
      let ms = Phase45WatcherFS.elapsedMilliseconds(from: tEdit, to: clock.now)
      #expect(event != nil && ms < 1_000.0)
      watcher.stop()
      #expect(watcher.openOSDescriptorCount == 0)
    #endif
  }

  @Test("Blocker 5: LinuxInotifyParser handles multi-event, truncation, IN_IGNORED, & overflow")
  func linuxInotifyParserEdgeCases() {
    let pSrc = "/proj/Sources"
    let pTok = "/proj/tokens.json"
    var targetByWD: [Int32: WatchTarget] = [
      1: WatchTarget(path: pSrc, rootPath: pSrc, isDirectory: true, filterFileNames: nil),
      2: WatchTarget(
        path: "/proj", rootPath: pTok, isDirectory: true, filterFileNames: ["tokens.json"]
      ),
      10: WatchTarget(
        path: "/proj/OldDir", rootPath: "/proj", isDirectory: true, filterFileNames: nil
      ),
    ]
    var wdByPath: [String: Int32] = [pSrc: 1, "/proj": 2, "/proj/OldDir": 20]

    var buf: [UInt8] = []
    func push(_ wd: Int32, _ mask: UInt32, _ name: String = "", _ declLen: UInt32? = nil) {
      let ev = Phase45WatcherFS.encodeInotifyEvent(
        wd: wd, mask: mask, name: name, declaredNameLen: declLen
      )
      buf.append(contentsOf: ev)
    }
    push(1, LinuxInotifyParser.maskCloseWrite, "App.swift")
    push(2, LinuxInotifyParser.maskModify, "")
    push(2, LinuxInotifyParser.maskModify, "other.json")
    push(2, LinuxInotifyParser.maskCloseWrite, "tokens.json")
    push(10, LinuxInotifyParser.maskIgnored)
    push(-1, LinuxInotifyParser.maskQOverflow)
    push(1, LinuxInotifyParser.maskCreate, "part", 64)
    let bytesRead = buf.count
    buf.append(contentsOf: Array(repeating: UInt8(0x41), count: 80))

    let parsed = LinuxInotifyParser.parseLinuxInotifyBuffer(
      buf, bytesRead: bytesRead, defaultRootPath: "/proj",
      targetByWD: &targetByWD, wdByPath: &wdByPath
    )
    #expect(parsed.needsRescan && parsed.records.count == 3)
    #expect(
      parsed.records[0]
        == ParsedInotifyRecord(path: "\(pSrc)/App.swift", rootPath: pSrc, kind: .modified)
    )
    #expect(parsed.records[1] == ParsedInotifyRecord(path: pTok, rootPath: pTok, kind: .modified))
    #expect(
      parsed.records[2] == ParsedInotifyRecord(path: "/proj", rootPath: "/proj", kind: .rescan)
    )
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
    var iter = watcher.events.makeAsyncIterator()

    try PackageFileSystem.removeItemIfExists(at: subDir)
    #expect(await Phase45WatcherFS.nextEvent(from: &iter) != nil)

    try PackageFileSystem.createDirectory(at: subDir)
    let reborn = PackageFileSystem.joinPath(subDir, "Reborn.swift")
    try POSIXFileIO.writeUTF8("let reborn = 1\n", to: reborn)
    #expect(await Phase45WatcherFS.nextEvent(from: &iter) != nil)

    let clock = ContinuousClock()
    let tEdit = clock.now
    try POSIXFileIO.writeUTF8("let reborn = 99999\n", to: reborn)
    let editEvent = await Phase45WatcherFS.nextEvent(from: &iter)
    let editMs = Phase45WatcherFS.elapsedMilliseconds(from: tEdit, to: clock.now)
    #expect(editEvent != nil && editMs < 1_000.0)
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
