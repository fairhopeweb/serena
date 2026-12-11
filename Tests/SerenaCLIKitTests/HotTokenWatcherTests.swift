import SerenaTesting
import Testing

@testable import SerenaAppTooling
@testable import SerenaCLIKit

@Suite("Live hot-token watcher")
struct HotTokenWatcherTests {
  @Test("Startup reconciliation, malformed saves, atomic replacements and idle cancellation")
  func reloadAndCancel() async throws {
    let root = PackageFileSystem.makeTemporaryPath(
      in: POSIXFileIO.temporaryDirectory, prefix: "serena-hot-tokens"
    )
    try PackageFileSystem.createDirectory(at: root)
    defer { try? PackageFileSystem.removeItemIfExists(at: root) }
    let path = PackageFileSystem.joinPath(root, "tokens.json")
    try POSIXFileIO.writeUTF8("{}", to: path)
    let loader = TokenPatchLoader(path: path)
    try loader.load()
    let (attempts, reporter) = AsyncStream<Int>.makeStream()
    let service = HotTokenWatcherService(tokenPath: path) {
      defer { reporter.yield(loader.reloadCount) }
      _ = try loader.reloadIfChanged()
    }

    // This edit precedes registration and must be reconciled without another filesystem event.
    try POSIXFileIO.writeUTF8(#"{"radiusMedium":8}"#, to: path)
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask {
        defer { reporter.finish() }
        try await service.run()
      }
      group.addTask {
        try await Task.sleep(for: .seconds(5))
        reporter.finish()
      }
      defer { group.cancelAll() }
      var iter = attempts.makeAsyncIterator()
      try #require(await iter.next() == 2)
      try POSIXFileIO.writeUTF8("{bad", to: path)
      try #require(await iter.next() == 2)
      #expect(loader.latestPatch?.radiusMedium == 8)
      try POSIXFileIO.writeUTF8(#"{"radiusMedium":12}"#, to: path)
      try #require(await iter.next() == 3)
      #expect(loader.latestPatch?.radiusMedium == 12)
      try POSIXFileIO.writeUTF8(#"{"radiusMedium":24,"paddingMedium":10}"#, to: path)
      try #require(await iter.next() == 4)
      #expect(loader.latestPatch?.radiusMedium == 24)
    }
  }
}
