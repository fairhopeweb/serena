private import SerenaCore
public import SerenaImage
private import SerenaRender
internal import SerenaRuntime
private import Synchronization

#if canImport(FoundationEssentials)
  public import FoundationEssentials
#else
  public import Foundation
#endif

// MARK: - AsyncImagePhase & Errors

/// Current loading state of an `AsyncImage` request.
public enum AsyncImagePhase: Sendable {
  case empty
  case success(Image)
  case failure(any Error)

  /// Decoded `Image` when `self` is `.success`, otherwise `nil`.
  public var image: Image? {
    if case .success(let image) = self { return image }
    return nil
  }

  /// Error produced by loading or decoding when `self` is `.failure`, otherwise `nil`.
  public var error: (any Error)? {
    if case .failure(let error) = self { return error }
    return nil
  }

  internal var isEmpty: Bool {
    if case .empty = self { return true }
    return false
  }
}

/// Typed loading errors produced by the default `AsyncImageLoader`.
public enum AsyncImageError: Error, Sendable, Equatable {
  case unsupportedURLScheme(String)
  case invalidDataURI
  case loadFailed(String)
}

// MARK: - AsyncImageLoader & Environment Keys

private enum AsyncImageLoaderIDCounter {
  private static let nextID = Atomic<UInt64>(1)

  static func allocate() -> UInt64 {
    nextID.wrappingAdd(1, ordering: .relaxed).oldValue
  }
}

/// Pluggable async byte loader used by `AsyncImage`, injectable via
/// `@Environment(\.asyncImageLoader)`.
public struct AsyncImageLoader: Sendable, Equatable {
  private final class Storage: Sendable {
    let id: UInt64
    let load: @Sendable (URL) async throws -> [UInt8]

    init(_ load: @escaping @Sendable (URL) async throws -> [UInt8]) {
      self.id = AsyncImageLoaderIDCounter.allocate()
      self.load = load
    }
  }

  /// Default loader supporting regular local files up to ``ImageFileCache/defaultMaxFileBytes``
  /// (32 MiB of encoded bytes) and inline `data:` base64/UTF-8 URIs.
  ///
  /// Remote schemes such as `http://` and `https://` throw
  /// ``AsyncImageError/unsupportedURLScheme(_:)`` by default; inject a custom ``AsyncImageLoader``
  /// via `@Environment(\.asyncImageLoader)` to fetch network images.
  public static let `default` = AsyncImageLoader { url in
    try await Self.loadDefault(url: url)
  }

  private let storage: Storage

  public init(_ load: @escaping @Sendable (URL) async throws -> [UInt8]) {
    self.storage = Storage(load)
  }

  /// Fetches raw encoded image bytes for `url`.
  public func load(from url: URL) async throws -> [UInt8] {
    try await storage.load(url)
  }

  internal var identity: UInt64 {
    storage.id
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.storage.id == rhs.storage.id
  }

  @concurrent
  private static func loadDefault(url: URL) async throws -> [UInt8] {
    try Task.checkCancellation()
    let scheme = (url.scheme ?? "").lowercased()
    if url.isFileURL || scheme == "file" {
      do {
        return try await BlockingFileIO.shared.run {
          if let host = url.host, !host.isEmpty, host.lowercased() != "localhost" {
            throw BoundedFileReadError.invalidPath
          }
          guard !url.hasDirectoryPath else { throw BoundedFileReadError.notRegularFile }
          #if os(Windows)
            guard let path = localWindowsPath(url.path) else {
              throw BoundedFileReadError.invalidPath
            }
          #else
            let path = url.path
          #endif
          return try BoundedFileIO.readAll(at: path, maxBytes: ImageFileCache.defaultMaxFileBytes)
        }
      } catch let error as CancellationError {
        throw error
      } catch {
        throw AsyncImageError.loadFailed("\(error)")
      }
    }
    if scheme == "data" {
      return try decodeDataURI(url.absoluteString)
    }
    throw AsyncImageError.unsupportedURLScheme(scheme)
  }

  /// An empty URL authority does not rule out a UNC or Win32 device path. Check the decoded
  /// filesystem path, treating either separator as a slash just as CreateFileW does.
  internal static func localWindowsPath(_ path: String) -> String? {
    var local = path[...]
    if local.hasPrefix("/"), let drive = local.dropFirst().first, drive.isASCII, drive.isLetter,
      local.dropFirst(2).first == ":"
    {
      local.removeFirst()
    }
    let prefix = local.utf8.prefix(2)
    guard prefix.count < 2 || !prefix.allSatisfy({ $0 == 0x2F || $0 == 0x5C }) else { return nil }
    return String(local)
  }

  private static func decodeDataURI(_ uri: String) throws -> [UInt8] {
    guard let commaIdx = uri.firstIndex(of: ",") else {
      throw AsyncImageError.invalidDataURI
    }
    let header = uri[uri.startIndex..<commaIdx].lowercased()
    let payload = String(uri[uri.index(after: commaIdx)...])
    if header.contains(";base64") {
      let normalized: String
      if payload.contains("%") {
        normalized = String(decoding: decodePercentEncodedBytes(payload), as: UTF8.self)
      } else {
        normalized = payload
      }
      guard let decoded = Data(base64Encoded: normalized, options: .ignoreUnknownCharacters) else {
        throw AsyncImageError.invalidDataURI
      }
      return Array(decoded)
    }
    return decodePercentEncodedBytes(payload)
  }

  private static func decodePercentEncodedBytes(_ text: String) -> [UInt8] {
    let raw = Array(text.utf8)
    var out: [UInt8] = []
    out.reserveCapacity(raw.count)
    var i = 0
    while i < raw.count {
      if raw[i] == 0x25, i + 2 < raw.count,
        let hi = hexNibble(raw[i + 1]), let lo = hexNibble(raw[i + 2])
      {
        out.append((hi << 4) | lo)
        i += 3
      } else {
        out.append(raw[i])
        i += 1
      }
    }
    return out
  }

  private static func hexNibble(_ byte: UInt8) -> UInt8? {
    switch byte {
    case 0x30...0x39: byte - 0x30
    case 0x41...0x46: byte - 0x41 + 10
    case 0x61...0x66: byte - 0x61 + 10
    default: nil
    }
  }
}

private enum AsyncImageSharedDefaults {
  static let imageCache = ImageCache(maxBytes: 64 * 1_024 * 1_024)
}

private struct AsyncImageLoaderEnvironmentKey: EnvironmentKey {
  static let defaultValue: AsyncImageLoader = .default
}

private struct ImageCacheEnvironmentKey: EnvironmentKey {
  static let defaultValue: ImageCache = AsyncImageSharedDefaults.imageCache
}

extension EnvironmentValues {
  /// Injectable async byte loader used by `AsyncImage`.
  public var asyncImageLoader: AsyncImageLoader {
    get { self[AsyncImageLoaderEnvironmentKey.self] }
    set { self[AsyncImageLoaderEnvironmentKey.self] = newValue }
  }

  /// Injectable content-addressed `SerenaImage.ImageCache` used by `AsyncImage`.
  public var imageCache: ImageCache {
    get { self[ImageCacheEnvironmentKey.self] }
    set { self[ImageCacheEnvironmentKey.self] = newValue }
  }
}

// MARK: - AsyncImage View

private struct AsyncImageTaskKey: Equatable, Sendable {
  let url: URL?
  let loader: AsyncImageLoader
  let cacheID: ObjectIdentifier
  let scale: Float
}

private struct AsyncImageLoadState: Sendable {
  var taskKey: AsyncImageTaskKey?
  var phase: AsyncImagePhase = .empty
}

/// Asynchronous image view backed by `@Environment(\.asyncImageLoader)` and
/// `@Environment(\.imageCache)` with structured `.task(id:)` cancellation and off-actor decoding.
public struct AsyncImage<Content: View>: View, DirectStateBindable {
  public let url: URL?
  public let scale: Float
  internal let contentBuilder: @AppActor (AsyncImagePhase) -> Content
  @State private var loadState = AsyncImageLoadState()
  @Environment(\.asyncImageLoader) private var loader
  @Environment(\.imageCache) private var imageCache

  @AppActor
  internal func bindDirectState(in binder: inout DirectStateBinder) {
    binder.bind(_loadState)
  }

  /// Creates an `AsyncImage` showing a default `ProgressView` placeholder until the image loads.
  public init(url: URL?, scale: Float = 1) where Content == AnyView {
    let safeScale = (scale.isFinite && scale > 0) ? scale : 1
    self.url = url
    self.scale = safeScale
    self.contentBuilder = { phase in
      switch phase {
      case .success(let image):
        return AnyView(image)
      case .empty:
        return AnyView(ProgressView())
      case .failure:
        return AnyView(Color.clear)
      }
    }
  }

  /// Creates an `AsyncImage` with custom loaded `Image` and `placeholder` views.
  public init<I: View, P: View>(
    url: URL?,
    scale: Float = 1,
    @ViewBuilder content: @escaping @AppActor (Image) -> I,
    @ViewBuilder placeholder: @escaping @AppActor () -> P
  ) where Content == ConditionalView<I, P> {
    let safeScale = (scale.isFinite && scale > 0) ? scale : 1
    self.url = url
    self.scale = safeScale
    self.contentBuilder = { phase in
      switch phase {
      case .success(let image):
        return .first(content(image))
      case .empty, .failure:
        return .second(placeholder())
      }
    }
  }

  /// Creates an `AsyncImage` exposing all `AsyncImagePhase` transitions (`.empty`, `.success`,
  /// `.failure`) directly to `content`.
  public init(
    url: URL?,
    scale: Float = 1,
    @ViewBuilder content: @escaping @AppActor (AsyncImagePhase) -> Content
  ) {
    let safeScale = (scale.isFinite && scale > 0) ? scale : 1
    self.url = url
    self.scale = safeScale
    self.contentBuilder = content
  }

  @AppActor
  public var body: some View {
    let key = AsyncImageTaskKey(
      url: url,
      loader: loader,
      cacheID: ObjectIdentifier(imageCache),
      scale: scale
    )
    let visiblePhase: AsyncImagePhase = (loadState.taskKey == key) ? loadState.phase : .empty
    let activeLoader = loader
    let activeCache = imageCache
    let stateBinding = $loadState

    Box {
      contentBuilder(visiblePhase)
    }
    .task(id: key) {
      await Self.loadImage(
        key: key,
        loader: activeLoader,
        cache: activeCache,
        state: stateBinding
      )
    }
  }

  @AppActor
  private static func loadImage(
    key: AsyncImageTaskKey,
    loader: AsyncImageLoader,
    cache: ImageCache,
    state: Binding<AsyncImageLoadState>
  ) async {
    guard let url = key.url else {
      let current = state.wrappedValue
      if !(current.phase.isEmpty && (current.taskKey == nil || current.taskKey == key)) {
        state.wrappedValue = AsyncImageLoadState(taskKey: key, phase: .empty)
      }
      return
    }
    if let previousKey = state.wrappedValue.taskKey, previousKey != key {
      state.wrappedValue = AsyncImageLoadState(taskKey: key, phase: .empty)
    }
    do {
      let decoded = try await AsyncImageFetchCoalescer.shared.loadAndDecode(
        url: url,
        loader: loader,
        cache: cache
      )
      guard !Task.isCancelled else { return }
      var image = Image(framebuffer: decoded.framebuffer, key: decoded.key)
      if key.scale != 1 {
        image.intrinsicDisplaySize = SIMD2(
          Float(decoded.framebuffer.width) / key.scale,
          Float(decoded.framebuffer.height) / key.scale
        )
      }
      state.wrappedValue = AsyncImageLoadState(taskKey: key, phase: .success(image))
    } catch is CancellationError {
      return
    } catch {
      guard !Task.isCancelled else { return }
      state.wrappedValue = AsyncImageLoadState(taskKey: key, phase: .failure(error))
    }
  }
}
