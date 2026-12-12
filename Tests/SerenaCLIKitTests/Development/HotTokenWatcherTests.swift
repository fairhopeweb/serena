import SerenaCore
import Testing

@testable import SerenaAppTooling
@testable import SerenaCLIKit

@Suite("Live hot-token watcher")
struct HotTokenWatcherTests {
  private enum Reload: Equatable, Sendable {
    case applied(Int)
    case rejected(TokenPatchError)
  }

  @Test(
    "Startup reconciliation, malformed saves, atomic replacements and cancellation after reload",
    .timeLimit(.minutes(1)))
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
    let (attempts, reporter) = AsyncStream<Reload>.makeStream()
    let service = HotTokenWatcherService(tokenPath: path) {
      do throws(TokenPatchError) {
        // An unchanged-file notification is not an acknowledgement of a save.
        if try loader.reloadIfChanged() != nil {
          reporter.yield(.applied(loader.reloadCount))
        }
      } catch {
        reporter.yield(.rejected(error))
        throw error
      }
    }

    // This edit precedes registration and must be reconciled without another filesystem event.
    try POSIXFileIO.writeUTF8(#"{"radiusMedium":8}"#, to: path)
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask {
        defer { reporter.finish() }
        try await service.run()
        #expect(Task.isCancelled)
      }
      defer { group.cancelAll() }
      var iter = attempts.makeAsyncIterator()
      try #require(await iter.next() == .applied(2))
      #expect(loader.latestPatch?.radiusMedium == 8)
      try POSIXFileIO.writeUTF8("{bad", to: path)
      let rejection = try #require(await iter.next())
      guard case .rejected(.invalidJSON) = rejection else {
        Issue.record("Expected a malformed JSON rejection, got \(rejection)")
        return
      }
      #expect(loader.reloadCount == 2)
      #expect(loader.latestPatch?.radiusMedium == 8)
      try POSIXFileIO.writeUTF8(#"{"radiusMedium":12}"#, to: path)
      try #require(await iter.next() == .applied(3))
      #expect(loader.latestPatch?.radiusMedium == 12)
      try POSIXFileIO.writeUTF8(#"{"radiusMedium":24,"paddingMedium":10}"#, to: path)
      try #require(await iter.next() == .applied(4))
      #expect(loader.latestPatch?.radiusMedium == 24)
      #expect(loader.latestPatch?.paddingMedium == 10)
      group.cancelAll()
      try await group.waitForAll()
      #expect(await iter.next() == nil)
    }
  }
}
