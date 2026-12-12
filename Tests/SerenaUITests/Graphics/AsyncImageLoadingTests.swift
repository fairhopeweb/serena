import SerenaCore
import SerenaImage
import SerenaRender
import Testing

@testable import SerenaUI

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

@Suite("AsyncImage file bounds and shared loader cancellation")
struct AsyncImageLoadingTests {
  @Test("Default loader accepts local regular files and rejects oversized and nonlocal files")
  func boundedFileReads() async throws {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("serena image \(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: url) }
    let png = makeSolidPNGBytes(width: 5, height: 4, rgba: (30, 40, 90, 255))
    try Data(png).write(to: url)
    let loader = AsyncImageLoader.default
    #expect(try await loader.load(from: url) == png)
    let foreign = try #require(URL(string: "file://example.invalid/photo.png"))
    let invalid = AsyncImageError.loadFailed(BoundedFileReadError.invalidPath.description)
    await #expect(throws: invalid) {
      _ = try await loader.load(from: foreign)
    }
    let limit = ImageFileCache.defaultMaxFileBytes
    try Data(count: limit + 1).write(to: url)
    let tooLarge = BoundedFileReadError.fileTooLarge(limit: limit, size: Int64(limit + 1))
    await #expect(throws: AsyncImageError.loadFailed(tooLarge.description)) {
      _ = try await loader.load(from: url)
    }
  }

  @Test("Windows file URL paths reject UNC and device prefixes before opening any file")
  func windowsPathConversion() {
    #expect(AsyncImageLoader.localWindowsPath("/C:/photo.png") == "C:/photo.png")
    #expect(AsyncImageLoader.localWindowsPath(#"D:\photo.png"#) == #"D:\photo.png"#)
    for prefix in ["//", #"\\"#, #"/\"#, #"\/"#] {
      for suffix in [#"server\share\image.png"#, #"?\C:\image.png"#, #".\pipe\name"#] {
        #expect(AsyncImageLoader.localWindowsPath(prefix + suffix) == nil)
      }
    }
  }

  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl)
    @Test("A FIFO without a writer fails without opening a blocking stream")
    func rejectsFIFO() async throws {
      let fifo = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      try #require(fifo.path.withCString { unsafe mkfifo($0, 0o600) } == 0)
      defer { try? FileManager.default.removeItem(at: fifo) }
      let error = AsyncImageError.loadFailed(BoundedFileReadError.notRegularFile.description)
      await #expect(throws: error) { _ = try await AsyncImageLoader.default.load(from: fifo) }
    }
  #endif

  @Test("Last fetch cancellation returns and allows retry even if the loader ignores cancellation")
  func promptLastCancellation() async throws {
    let cache = ImageCache()
    let url = try #require(URL(string: "mock://image/loading.png"))
    let png = makeSolidPNGBytes(width: 5, height: 4, rgba: (30, 40, 90, 255))
    let calls = AtomicCounter()
    let started = AsyncGate()
    let cancelled = AsyncGate()
    let release = AsyncGate()
    defer { release.release() }
    let loader = AsyncImageLoader { _ in
      if calls.increment() == 1 {
        await withTaskCancellationHandler {
          started.release()
          await release.wait()
        } onCancel: {
          cancelled.release()
        }
      }
      return png
    }
    let coalescer = AsyncImageFetchCoalescer()
    let first = Task { try await coalescer.loadAndDecode(url: url, loader: loader, cache: cache) }
    await started.wait()
    first.cancel()
    await #expect(throws: CancellationError.self) { _ = try await first.value }
    await cancelled.wait()
    let retry = try await coalescer.loadAndDecode(url: url, loader: loader, cache: cache)
    #expect(retry.framebuffer.width == 5)
    #expect(calls.value == 2)
    #expect(cache.stats.decodeCount == 1)
  }
}
