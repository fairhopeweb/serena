private import SerenaImage
private import SerenaRender
private import Synchronization

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#endif

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

// MARK: - File Identity & Bounded Single-FD Reader

internal struct FileIdentityMetadata: Hashable, Sendable {
  let mtimeSec: Int64
  let mtimeNsec: Int64
  let fileSize: UInt64
}

@safe
internal enum BoundedRegularFileReader {
  internal enum LoadOutcome: Sendable {
    case cached(CachedFileImage)
    case read(bytes: [UInt8], metadata: FileIdentityMetadata, consistent: Bool)
  }

  internal static func loadRegularFile(
    at canonicalPath: String,
    maxFileBytes: Int,
    lookupCached: (FileIdentityMetadata) -> CachedFileImage?,
    onAfterInitialStat: (() -> Void)? = nil
  ) -> LoadOutcome? {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      return loadPOSIX(
        at: canonicalPath,
        maxFileBytes: maxFileBytes,
        lookupCached: lookupCached,
        onAfterInitialStat: onAfterInitialStat
      )
    #else
      return loadFallback(
        at: canonicalPath,
        maxFileBytes: maxFileBytes,
        lookupCached: lookupCached,
        onAfterInitialStat: onAfterInitialStat
      )
    #endif
  }

  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    private static func loadPOSIX(
      at canonicalPath: String,
      maxFileBytes: Int,
      lookupCached: (FileIdentityMetadata) -> CachedFileImage?,
      onAfterInitialStat: (() -> Void)?
    ) -> LoadOutcome? {
      let flags = O_RDONLY | O_NONBLOCK | O_CLOEXEC
      let fd: Int32 = canonicalPath.withCString { cPath in
        unsafe open(cPath, flags)
      }
      guard fd >= 0 else { return nil }
      defer { _ = close(fd) }

      guard let metaBefore = statRegularFD(fd, maxFileBytes: maxFileBytes) else { return nil }
      if let hit = lookupCached(metaBefore) { return .cached(hit) }

      onAfterInitialStat?()
      let expectedSize = Int(min(metaBefore.fileSize, UInt64(maxFileBytes)))
      guard let bytes = readBoundedFD(fd, expectedSize: expectedSize, maxFileBytes: maxFileBytes)
      else {
        return nil
      }
      let metaAfter = statRegularFD(fd, maxFileBytes: maxFileBytes)
      let consistent = ImageFileCache.isConsistentRead(
        before: metaBefore,
        after: metaAfter,
        byteCount: bytes.count,
        maxFileBytes: maxFileBytes
      )
      return .read(bytes: bytes, metadata: metaBefore, consistent: consistent)
    }

    private static func statRegularFD(_ fd: Int32, maxFileBytes: Int) -> FileIdentityMetadata? {
      var st = stat()
      guard unsafe fstat(fd, &st) == 0 else { return nil }
      guard (UInt32(st.st_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else { return nil }
      guard st.st_size > 0 else { return nil }
      let size = UInt64(st.st_size)
      guard size <= UInt64(maxFileBytes) else { return nil }
      #if canImport(Darwin)
        let mtimeSec = Int64(st.st_mtimespec.tv_sec)
        let mtimeNsec = Int64(st.st_mtimespec.tv_nsec)
      #else
        let mtimeSec = Int64(st.st_mtim.tv_sec)
        let mtimeNsec = Int64(st.st_mtim.tv_nsec)
      #endif
      return FileIdentityMetadata(mtimeSec: mtimeSec, mtimeNsec: mtimeNsec, fileSize: size)
    }

    private static func readBoundedFD(
      _ fd: Int32,
      expectedSize: Int,
      maxFileBytes: Int
    ) -> [UInt8]? {
      let limit = (maxFileBytes < Int.max) ? (maxFileBytes + 1) : Int.max
      let chunkSize = min(limit, 65_536)
      var scratch = [UInt8](repeating: 0, count: chunkSize)
      var output: [UInt8] = []
      output.reserveCapacity(min(max(expectedSize, 0), 1_048_576))
      while output.count < limit {
        let toRead = min(chunkSize, limit - output.count)
        let count: Int = scratch.withUnsafeMutableBytes { raw in
          guard let base = raw.baseAddress else { return -1 }
          return unsafe read(fd, base, toRead)
        }
        if count > 0 {
          output.append(contentsOf: scratch[0..<count])
        } else if count == 0 {
          break
        } else if errno == EINTR {
          continue
        } else {
          return nil
        }
      }
      guard !output.isEmpty && output.count <= maxFileBytes else { return nil }
      return output
    }
  #else
    private static func loadFallback(
      at canonicalPath: String,
      maxFileBytes: Int,
      lookupCached: (FileIdentityMetadata) -> CachedFileImage?,
      onAfterInitialStat: (() -> Void)?
    ) -> LoadOutcome? {
      guard let metaBefore = statFoundationRegular(at: canonicalPath, maxFileBytes: maxFileBytes)
      else {
        return nil
      }
      if let hit = lookupCached(metaBefore) { return .cached(hit) }

      onAfterInitialStat?()
      guard
        let data = try? Data(contentsOf: URL(fileURLWithPath: canonicalPath)),
        !data.isEmpty,
        data.count <= maxFileBytes
      else {
        return nil
      }
      let metaAfter = statFoundationRegular(at: canonicalPath, maxFileBytes: maxFileBytes)
      let consistent = ImageFileCache.isConsistentRead(
        before: metaBefore,
        after: metaAfter,
        byteCount: data.count,
        maxFileBytes: maxFileBytes
      )
      return .read(bytes: Array(data), metadata: metaBefore, consistent: consistent)
    }

    private static func statFoundationRegular(
      at canonicalPath: String,
      maxFileBytes: Int
    ) -> FileIdentityMetadata? {
      guard
        let attrs = try? FileManager.default.attributesOfItem(atPath: canonicalPath),
        (attrs[.type] as? FileAttributeType) == .typeRegular,
        let size = extractUInt64(attrs[.size]),
        size > 0,
        size <= UInt64(maxFileBytes)
      else {
        return nil
      }
      let rawMtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0.0
      let normalized = (rawMtime.isFinite && rawMtime != 0.0) ? rawMtime : 0.0
      let clamped = min(max(normalized, -4.5e18), 4.5e18)
      let whole = clamped.rounded(.towardZero)
      let frac = clamped - whole
      return FileIdentityMetadata(
        mtimeSec: Int64(whole),
        mtimeNsec: Int64((frac * 1_000_000_000.0).rounded()),
        fileSize: size
      )
    }

    private static func extractUInt64(_ raw: Any?) -> UInt64? {
      if let value = raw as? UInt64 { return value }
      if let value = raw as? Int64, value >= 0 { return UInt64(value) }
      if let value = raw as? Int, value >= 0 { return UInt64(value) }
      if let value = raw as? UInt { return UInt64(value) }
      if let value = raw as? any BinaryInteger { return UInt64(exactly: value) }
      return nil
    }
  #endif
}

// MARK: - Bounded Thread-Safe ImageFileCache

/// Bounded `Mutex`-guarded LRU cache of decoded local image files keyed by
/// `(canonicalPath, mtime, fileSize, targetSize)`.
public final class ImageFileCache: Sendable {
  /// Default maximum source file size accepted before refusing to read (`32 MiB`).
  public static let defaultMaxFileBytes = 32 * 1_024 * 1_024

  /// Process-wide shared cache backing `Image(filePath:)` and `Image(named:in:)`.
  public static let shared = ImageFileCache()

  /// Occupancy and hit/miss counters for `ImageFileCache`.
  public struct Stats: Sendable, Equatable {
    public let entryCount: Int
    public let currentBytes: Int
    public let hits: UInt64
    public let misses: UInt64
    public let evictions: UInt64
  }

  private struct CacheKey: Hashable, Sendable {
    let canonicalPath: String
    let metadata: FileIdentityMetadata
    let targetWidth: Int
    let targetHeight: Int
  }

  private struct CacheEntry: Sendable {
    let value: CachedFileImage
    let bytes: Int
    var lastUsedTick: UInt64
  }

  private struct State: Sendable {
    var entries: [CacheKey: CacheEntry] = [:]
    var currentBytes = 0
    var tick: UInt64 = 0
    var hits: UInt64 = 0
    var misses: UInt64 = 0
    var evictions: UInt64 = 0
  }

  public let maxEntries: Int
  public let maxBytes: Int
  public let maxFileBytes: Int
  private let state = Mutex(State())

  /// Creates an isolated bounded cache with explicit entry, decoded-pixel byte, and file-size caps.
  public init(
    maxEntries: Int = 256,
    maxBytes: Int = 64 * 1_024 * 1_024,
    maxFileBytes: Int = ImageFileCache.defaultMaxFileBytes
  ) {
    self.maxEntries = max(maxEntries, 1)
    self.maxBytes = max(maxBytes, 1)
    self.maxFileBytes = max(maxFileBytes, 1)
  }

  /// Current cache occupancy and hit/miss telemetry snapshot.
  public var stats: Stats {
    state.withLock { s in
      Stats(
        entryCount: s.entries.count,
        currentBytes: s.currentBytes,
        hits: s.hits,
        misses: s.misses,
        evictions: s.evictions
      )
    }
  }

  /// Evicts all cached entries and releases their pixel buffers.
  public func clear() {
    state.withLock { s in
      s.entries.removeAll(keepingCapacity: false)
      s.currentBytes = 0
    }
  }

  /// Loads and caches a PNG, JPEG, WebP, GIF, or SVG file from `filePath`, returning `nil` on
  /// invalid paths, NUL bytes, non-regular files, oversized files, or decode errors.
  public func load(
    filePath: String,
    targetSize: (width: Int, height: Int)? = nil
  ) -> CachedFileImage? {
    loadInternal(filePath: filePath, targetSize: targetSize, onAfterInitialStat: nil)
  }

  internal func loadInternal(
    filePath: String,
    targetSize: (width: Int, height: Int)? = nil,
    onAfterInitialStat: (() -> Void)? = nil
  ) -> CachedFileImage? {
    if let size = targetSize, size.width <= 0 || size.height <= 0 { return nil }
    guard BundleLocator.isValidPath(filePath) else { return nil }
    let canonical = BundleLocator.canonicalPath(of: filePath)
    let targetW = targetSize?.width ?? 0
    let targetH = targetSize?.height ?? 0

    guard
      let outcome = BoundedRegularFileReader.loadRegularFile(
        at: canonical,
        maxFileBytes: maxFileBytes,
        lookupCached: { meta in
          let key = CacheKey(
            canonicalPath: canonical, metadata: meta, targetWidth: targetW, targetHeight: targetH
          )
          return self.lookup(for: key)
        },
        onAfterInitialStat: onAfterInitialStat
      )
    else {
      return nil
    }

    switch outcome {
    case .cached(let hit):
      return hit
    case .read(let bytes, let metadata, let consistent):
      guard consistent else { return nil }
      guard
        let decoded = try? ImageDecoder.decode(bytes, targetSize: targetSize),
        Image.isValidFramebuffer(decoded)
      else {
        return nil
      }
      let imageKey = ImageKey.from(
        bytes: bytes,
        targetWidth: decoded.width,
        targetHeight: decoded.height
      )
      let result = CachedFileImage(key: imageKey, framebuffer: decoded)
      let cacheKey = CacheKey(
        canonicalPath: canonical, metadata: metadata, targetWidth: targetW, targetHeight: targetH
      )
      insert(result, for: cacheKey)
      return result
    }
  }
}

extension ImageFileCache {
  internal static func isConsistentRead(
    before: FileIdentityMetadata,
    after: FileIdentityMetadata?,
    byteCount: Int,
    maxFileBytes: Int
  ) -> Bool {
    guard byteCount > 0 && byteCount <= maxFileBytes else { return false }
    guard let after, before == after else { return false }
    return UInt64(byteCount) == before.fileSize
  }

  private func lookup(for key: CacheKey) -> CachedFileImage? {
    state.withLock { s in
      guard var entry = s.entries[key] else { return nil }
      s.tick &+= 1
      entry.lastUsedTick = s.tick
      s.entries[key] = entry
      s.hits &+= 1
      return entry.value
    }
  }

  private func insert(_ value: CachedFileImage, for key: CacheKey) {
    let byteCount = value.framebuffer.bytes.count
    state.withLock { s in
      s.misses &+= 1
      for staleKey in s.entries.keys
      where staleKey.canonicalPath == key.canonicalPath && staleKey.metadata != key.metadata {
        if let removed = s.entries.removeValue(forKey: staleKey) {
          s.currentBytes = max(s.currentBytes - removed.bytes, 0)
        }
      }
      if let previous = s.entries.removeValue(forKey: key) {
        s.currentBytes = max(s.currentBytes - previous.bytes, 0)
      }
      guard byteCount <= maxBytes else { return }
      while !s.entries.isEmpty
        && (s.entries.count >= maxEntries || s.currentBytes > maxBytes - byteCount)
      {
        guard let victim = s.entries.min(by: { $0.value.lastUsedTick < $1.value.lastUsedTick })
        else {
          break
        }
        if let removed = s.entries.removeValue(forKey: victim.key) {
          s.currentBytes = max(s.currentBytes - removed.bytes, 0)
          s.evictions &+= 1
        }
      }
      s.tick &+= 1
      s.entries[key] = CacheEntry(value: value, bytes: byteCount, lastUsedTick: s.tick)
      s.currentBytes += byteCount
    }
  }
}
