import SerenaCore
import Synchronization
import Testing

@testable import SerenaAppTooling
@testable import SerenaCLIKit
@testable import SerenaFileWatching

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite("File watcher consistency")
struct FileWatchingRegressionTests {
  @Test("A save between reading and caching does not mark the replacement as loaded")
  func replacementDuringRead() throws {
    let root = try Phase45WatcherFS.makeTempDir(prefix: "serena-read-race")
    defer { Phase45WatcherFS.removeTree(root) }
    let path = WatchPath.joinPath(root, "tokens.json")
    try POSIXFileIO.writeUTF8(#"{"radiusMedium":8}"#, to: path)
    let loader = TokenPatchLoader(path: path)
    let first = try loader.load { path throws(FileIOError) in
      let text = try POSIXFileIO.readUTF8(at: path)
      try POSIXFileIO.writeUTF8(#"{"radiusMedium":12}"#, to: path)
      return text
    }
    #expect(first.radiusMedium == 8)
    #expect(loader.hasChanged())
    #expect(try loader.reloadIfChanged()?.radiusMedium == 12)
    #expect(!loader.hasChanged())
  }

  @Test("Atomic replacements with preserved mtime and size reload tokens and rebuild Swift")
  func replacementIdentity() throws {
    let root = try Phase45WatcherFS.makeTempDir(prefix: "serena-replaced")
    defer { Phase45WatcherFS.removeTree(root) }
    let tokens = WatchPath.joinPath(root, "tokens.json")
    let swift = WatchPath.joinPath(root, "App.swift")
    func save(_ version: Int) throws {
      try POSIXFileIO.writeUTF8("{\"radiusMedium\":\(version)}", to: tokens)
      try POSIXFileIO.writeUTF8("let version = \(version)", to: swift)
      let time = Date(timeIntervalSince1970: 1_700_000_000)
      for path in [tokens, swift] {
        try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: path)
      }
    }
    try save(1)
    let loader = TokenPatchLoader(path: tokens)
    try loader.load()
    let before = SourceTreeSnapshot.capture(roots: [root])
    try save(2)
    let after = SourceTreeSnapshot.capture(roots: [root])
    for path in [tokens, swift] {
      let a = try #require(before.entries[path])
      let b = try #require(after.entries[path])
      #expect(a.modificationTime == b.modificationTime && a.size == b.size)
      #expect(a != b)
    }
    #expect(try loader.reloadIfChanged()?.radiusMedium == 2)
    let changes = SourceTreeSnapshot.diff(from: before, to: after)
    #expect(changes.tokenFileChanged && changes.swiftFilesChanged == [swift])
  }

  @Test(
    "Only an armed backend invalidates when fallback absorbs an unread edit",
    arguments: [false, true])
  func fallbackWithoutDebounce(armed: Bool) async throws {
    let root = try Phase45WatcherFS.makeTempDir(prefix: "serena-kernel-error")
    defer { Phase45WatcherFS.removeTree(root) }
    let file = WatchPath.joinPath(root, "App.swift")
    let worker = WatcherCore(
      roots: [file], debounceMs: 20, maxWatchedDescriptors: 1, ignoredDirectories: [],
      fallbackPollIntervalMs: 250
    )
    if armed { worker.control.withLock { _ = $0.step(.backendReady(.inotify)) } }
    try POSIXFileIO.writeUTF8("changed", to: file)
    #expect(worker.debounceTimeoutMs == nil)
    worker.enablePollingFallback()
    #expect(worker.isPollingFallbackActive)
    worker.stop()
    var iterator = worker.events.makeAsyncIterator()
    #expect((await iterator.next() != nil) == armed)
    #expect(await iterator.next() == nil)
  }

  @Test("Polling cannot suppress edits outside the snapshot budget")
  func pollingOverflow() async throws {
    let root = try Phase45WatcherFS.makeTempDir(prefix: "serena-poll-overflow")
    defer { Phase45WatcherFS.removeTree(root) }
    let first = WatchPath.joinPath(root, "A.swift")
    let last = WatchPath.joinPath(root, "Z.swift")
    try POSIXFileIO.writeUTF8("first", to: first)
    try POSIXFileIO.writeUTF8("last", to: last)
    let worker = WatcherCore(
      roots: [root], debounceMs: 20, maxWatchedDescriptors: 1, ignoredDirectories: [],
      fallbackPollIntervalMs: 250, maxFallbackSnapshotEntries: 1
    )
    worker.enablePollingFallback()
    try POSIXFileIO.writeUTF8("changed", to: last)
    worker.pollFallbackAndEmitIfChanged()
    try #require(await Phase45WatcherFS.nextEvent(from: worker.events))
    // Shrinking back to the exact budget establishes a complete baseline again.
    try PackageFileSystem.removeItemIfExists(at: last)
    worker.pollFallbackAndEmitIfChanged()
    try #require(await Phase45WatcherFS.nextEvent(from: worker.events))
    worker.pollFallbackAndEmitIfChanged()
    worker.stop()
    var iterator = worker.events.makeAsyncIterator()
    #expect(await iterator.next() == nil)
  }

  @Test("Polling invalidates only for changes and advances the baseline across roots")
  func pollingInvalidations() async throws {
    let root = try Phase45WatcherFS.makeTempDir(prefix: "serena-polling")
    defer { Phase45WatcherFS.removeTree(root) }
    let files = ["App.swift", "tokens.json"].map { WatchPath.joinPath(root, $0) }
    let worker = WatcherCore(
      roots: files, debounceMs: 20, maxWatchedDescriptors: 1, ignoredDirectories: [],
      fallbackPollIntervalMs: 250
    )
    worker.enablePollingFallback()
    for file in files {
      try POSIXFileIO.writeUTF8("changed", to: file)
      worker.pollFallbackAndEmitIfChanged()
      try #require(await Phase45WatcherFS.nextEvent(from: worker.events))
    }
    worker.pollFallbackAndEmitIfChanged()
    worker.stop()
    var iterator = worker.events.makeAsyncIterator()
    #expect(await iterator.next() == nil)
  }

  #if !os(Windows)
    @Test("Sync and async scans visit each directory once despite cyclic links and root aliases")
    func directoryCycles() async throws {
      let root = try Phase45WatcherFS.makeTempDir(prefix: "serena-cycles")
      defer { Phase45WatcherFS.removeTree(root) }
      let file = WatchPath.joinPath(root, "App.swift")
      try POSIXFileIO.writeUTF8("let value = 0", to: file)
      for name in ["alias", "loop"] {
        try PackageFileSystem.createSymbolicLink(
          at: WatchPath.joinPath(root, name), destination: ".")
      }
      let roots = [root, WatchPath.joinPath(root, "alias")]
      let sync = SourceTreeSnapshot.capture(roots: roots)
      #expect(Array(sync.entries.keys) == [file])
      #expect(await SourceTreeSnapshot.captureAsync(roots: roots) == sync)
      let (gate, signal) = AsyncStream<Void>.makeStream()
      let cancelled = Task {
        for await _ in gate {}
        return SourceTreeSnapshot.capture(roots: roots)
      }
      cancelled.cancel()
      signal.finish()
      #expect(await cancelled.value.entries.isEmpty)
    }

    @Test("An aliased token destination does not narrow the Sources directory watch")
    func aliasedSourceDirectory() async throws {
      let root = try Phase45WatcherFS.makeTempDir(prefix: "serena-shared-watch")
      defer { Phase45WatcherFS.removeTree(root) }
      let sources = WatchPath.joinPath(root, "Sources")
      try PackageFileSystem.createDirectory(at: sources)
      let app = WatchPath.joinPath(sources, "App.swift")
      let link = WatchPath.joinPath(root, "tokens.json")
      try POSIXFileIO.writeUTF8("let x = 1", to: app)
      try POSIXFileIO.writeUTF8("{}", to: WatchPath.joinPath(sources, "theme.json"))
      try PackageFileSystem.createSymbolicLink(
        at: WatchPath.joinPath(root, "SourcesAlias"), destination: "Sources")
      try PackageFileSystem.createSymbolicLink(at: link, destination: "SourcesAlias/theme.json")

      // Exercise directory-only inotify planning on every host, including Darwin.
      let core = WatcherCore(
        roots: [sources, link], debounceMs: 20, maxWatchedDescriptors: 2,
        ignoredDirectories: [], fallbackPollIntervalMs: 250
      )
      let plan = core.enumerateTargets(includeFiles: false)
      try #require(!plan.exceededBudget && plan.targets.count == 2)
      let target = try #require(plan.targets.first { $0.path == sources })
      #expect(target.filterFileNames == nil)
      #expect(target.logicalFilePaths["theme.json"] == link)

      let watcher = NativeFileWatcher(roots: [sources, link])
      defer { watcher.stop() }
      try #require(Phase45WatcherFS.appendInPlace("\n", to: app))
      try #require(await Phase45WatcherFS.nextEvent(from: watcher.events))
      #expect(!watcher.isPollingFallbackActive)
    }

    @Test("File symlinks observe in-place writes and atomic saves in another directory")
    func symlinkTarget() async throws {
      let root = try Phase45WatcherFS.makeTempDir(prefix: "serena-file-link")
      defer { Phase45WatcherFS.removeTree(root) }
      let link = WatchPath.joinPath(root, "tokens.json")
      let directory = WatchPath.joinPath(root, "shared")
      try PackageFileSystem.createDirectory(at: directory)
      let file = WatchPath.joinPath(directory, "theme.json")
      try POSIXFileIO.writeUTF8("{}", to: file)
      try PackageFileSystem.createSymbolicLink(at: link, destination: "shared/theme.json")
      let watcher = NativeFileWatcher(roots: [link])
      defer { watcher.stop() }
      for replace in [false, true, false] {
        if replace {
          try POSIXFileIO.writeUTF8("{ }", to: file)
        } else {
          try #require(Phase45WatcherFS.appendInPlace(" ", to: file))
        }
        try #require(await Phase45WatcherFS.nextEvent(from: watcher.events))
        #expect(!watcher.isPollingFallbackActive)
      }

      // Await deletion first: the vnode watch must be gone before the destination returns.
      try PackageFileSystem.removeItemIfExists(at: file)
      try #require(await Phase45WatcherFS.nextEvent(from: watcher.events))
      try POSIXFileIO.writeUTF8("{}", to: file)
      try #require(await Phase45WatcherFS.nextEvent(from: watcher.events))
      try #require(Phase45WatcherFS.appendInPlace(" ", to: file))
      try #require(await Phase45WatcherFS.nextEvent(from: watcher.events))
      #expect(!watcher.isPollingFallbackActive)
    }
  #endif
}
