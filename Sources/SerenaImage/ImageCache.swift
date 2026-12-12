private import SerenaCore
public import SerenaRender

/// Snapshot of `ImageCache` occupancy and deduplication telemetry.
@frozen
package struct ImageCacheStats: BitwiseCopyable, Sendable, Equatable {
  package let entryCount: Int
  package let bytesUsed: Int
  package let decodeCount: Int
  package let cacheHitCount: Int
  package let inFlightDeduplicatedCount: Int
  package let evictionCount: Int
}

/// Thread-safe, `Mutex`-backed content-addressed image cache with `@concurrent` off-actor
/// decoding, generation-fenced invalidation, and cancellable in-flight deduplication.
public final class ImageCache: Sendable {
  internal typealias CustomDecoder =
    @Sendable (
      _ bytes: [UInt8],
      _ targetSize: (width: Int, height: Int)?
    ) async throws -> RGBA8Framebuffer

  private enum DecodeBackend: Sendable {
    case standard
    case custom(CustomDecoder)
  }

  private struct State: Sendable {
    var entries = LRUCache<ImageKey, RGBA8Framebuffer>()
    var decodeCount = 0
    var cacheHitCount = 0
    var inFlightDeduplicatedCount = 0
    var evictionCount = 0
  }

  public let maxBytes: Int
  private let backend: DecodeBackend
  private let flights = ImageCacheFlights<ImageKey, RGBA8Framebuffer, State>(cache: State())

  public init(maxBytes: Int = 64 * 1_024 * 1_024) {
    precondition(maxBytes > 0, "ImageCache maxBytes must be positive")
    self.maxBytes = maxBytes
    self.backend = .standard
  }

  internal init(maxBytes: Int = 64 * 1_024 * 1_024, decoder: @escaping CustomDecoder) {
    precondition(maxBytes > 0, "ImageCache maxBytes must be positive")
    self.maxBytes = maxBytes
    self.backend = .custom(decoder)
  }

  package var stats: ImageCacheStats {
    flights.withCache { s in
      ImageCacheStats(
        entryCount: s.entries.count,
        bytesUsed: s.entries.totalBytes,
        decodeCount: s.decodeCount,
        cacheHitCount: s.cacheHitCount,
        inFlightDeduplicatedCount: s.inFlightDeduplicatedCount,
        evictionCount: s.evictionCount
      )
    }
  }

  /// Synchronously looks up a cached framebuffer for `key`, refreshing its LRU rank on hit.
  public func cached(for key: ImageKey) -> RGBA8Framebuffer? {
    flights.withCache { s in
      guard let framebuffer = s.entries.get(key) else { return nil }
      s.cacheHitCount += 1
      return framebuffer
    }
  }

  /// Inserts a decoded framebuffer directly into the cache, evicting LRU entries as needed.
  public func store(_ framebuffer: RGBA8Framebuffer, for key: ImageKey) {
    flights.withCache { s in
      insertLocked(&s, framebuffer: framebuffer, for: key)
    }
  }

  /// Removes a single entry from the cache and fences any in-flight decode for `key`.
  public func remove(for key: ImageKey) {
    flights.invalidate(key) { _ = $0.entries.removeValue(forKey: key) }
  }

  /// Evicts all completed entries from the cache and invalidates prior in-flight decodes so they
  /// do not repopulate the cache on completion.
  public func clear() {
    flights.invalidate { $0.entries.removeAll(keepingCapacity: true) }
  }

  /// Decodes `bytes` asynchronously off-actor, deduplicating cached and simultaneous in-flight
  /// requests sharing the same `ImageKey`.
  ///
  /// Cancelling a caller throws `CancellationError` promptly without cancelling shared decodes
  /// that still have other active waiters. If the last waiter cancels, the decode task is
  /// cancelled.
  @concurrent
  public func decodeAsync(
    _ bytes: [UInt8],
    targetSize: (width: Int, height: Int)? = nil
  ) async throws -> (key: ImageKey, framebuffer: RGBA8Framebuffer) {
    try Task.checkCancellation()
    guard !bytes.isEmpty else { throw ImageError.emptyInput }
    if let size = targetSize {
      try ImageDecoder.validateDimensions(width: size.width, height: size.height)
    }
    let key = ImageKey.from(
      bytes: bytes,
      targetWidth: targetSize?.width ?? 0,
      targetHeight: targetSize?.height ?? 0
    )
    try Task.checkCancellation()

    let framebuffer = try await flights.value(
      for: key,
      cached: { s in
        guard let hit = s.entries.get(key) else { return nil }
        s.cacheHitCount += 1
        return hit
      },
      joined: { $0.inFlightDeduplicatedCount += 1 },
      completed: { s, framebuffer, isCurrent in
        s.decodeCount += 1
        if isCurrent { self.insertLocked(&s, framebuffer: framebuffer, for: key) }
      },
      operation: { [backend] in
        switch backend {
        case .standard:
          return try Self.decodeStandard(bytes: bytes, targetSize: targetSize)
        case .custom(let decode):
          return try await decode(bytes, targetSize)
        }
      }
    )
    return (key, framebuffer)
  }

  private static func decodeStandard(
    bytes: [UInt8],
    targetSize: (width: Int, height: Int)?
  ) throws(ImageError) -> RGBA8Framebuffer {
    do {
      return try ImageDecoder.decode(bytes, targetSize: targetSize)
    } catch {
      guard !Task.isCancelled else { throw error }
      switch error {
      case .invalidHeader, .corruptData:
        SerenaLogging.logWarning(
          component: "image",
          "Failed to decode malformed image data",
          metadata: ["format": ImageDecoder.detectFormat(bytes).rawValue]
        )
      case .emptyInput, .unsupportedFormat, .unsupportedFeature, .dimensionsTooLarge:
        break
      }
      throw error
    }
  }

  private func insertLocked(
    _ s: inout State,
    framebuffer: RGBA8Framebuffer,
    for key: ImageKey
  ) {
    let byteCount = framebuffer.bytes.count
    guard byteCount <= maxBytes else {
      _ = s.entries.removeValue(forKey: key)
      return
    }
    let evicted = s.entries.insert(
      framebuffer,
      forKey: key,
      byteSize: byteCount,
      maxEntries: Int.max,
      maxBytes: maxBytes
    )
    s.evictionCount += evicted
  }
}
