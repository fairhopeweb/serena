import SerenaTesting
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
      let (_, continuation) = AsyncStream<NativeFileWatchEvent>.makeStream()
      defer { continuation.finish() }
      let core = WatcherCore(
        roots: [sources, link], debounceMs: 20, maxWatchedDescriptors: 2,
        ignoredDirectories: [], fallbackPollIntervalMs: 250, continuation: continuation
      )
      let plan = core.enumerateTargets(includeFiles: false)
      try #require(!plan.exceededBudget && plan.targets.count == 2)
      let target = try #require(plan.targets.first { $0.path == sources })
      #expect(target.filterFileNames == nil)
      #expect(target.logicalFilePaths["theme.json"] == link)

      let watcher = NativeFileWatcher(roots: [sources, link])
      defer { watcher.stop() }
      var events = watcher.events.makeAsyncIterator()
      try #require(Phase45WatcherFS.appendInPlace("\n", to: app))
      let edit = try #require(await Phase45WatcherFS.nextEvent(from: &events))
      #expect(!edit.usedPollingFallback)
      #expect(edit.paths.contains { $0.hasSuffix("/Sources/App.swift") })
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
      var events = watcher.events.makeAsyncIterator()
      for replace in [false, true, false] {
        if replace {
          try POSIXFileIO.writeUTF8("{ }", to: file)
        } else {
          try #require(Phase45WatcherFS.appendInPlace(" ", to: file))
        }
        let edit = try #require(await Phase45WatcherFS.nextEvent(from: &events))
        #expect(!edit.usedPollingFallback)
        #expect(edit.paths.contains { $0.hasSuffix("/tokens.json") })
      }

      // Await deletion first: the vnode watch must be gone before the destination returns.
      try PackageFileSystem.removeItemIfExists(at: file)
      let deletion = try #require(await Phase45WatcherFS.nextEvent(from: &events))
      #expect(deletion.paths.contains { $0.hasSuffix("/tokens.json") })
      try POSIXFileIO.writeUTF8("{}", to: file)
      let recreation = try #require(await Phase45WatcherFS.nextEvent(from: &events))
      #expect(!recreation.usedPollingFallback && recreation.paths == deletion.paths)
      try #require(Phase45WatcherFS.appendInPlace(" ", to: file))
      let mutation = try #require(await Phase45WatcherFS.nextEvent(from: &events))
      #expect(mutation.paths == recreation.paths)
    }
  #endif
}
