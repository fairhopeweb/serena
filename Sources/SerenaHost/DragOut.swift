public import SerenaCore
private import Synchronization

/// Payload initiated from an application window into the host OS drag-and-drop subsystem.
public enum DragOutPayload: Sendable, Equatable, Hashable {
  case files([String])
  case text(String)

  /// Returns non-empty sanitized items (`nil` if the payload is empty or invalid).
  internal var sanitized: Self? {
    switch self {
    case .files(let paths):
      let clean = paths.filter { !$0.isEmpty && !$0.utf8.contains(0) }
      return clean.isEmpty ? nil : .files(clean)
    case .text(let value):
      return value.isEmpty ? nil : .text(value)
    }
  }
}

/// Outcome of requesting an OS drag-out session.
public enum DragOutResult: Sendable, Equatable, Hashable {
  case started
  case emptyPayload
  case unsupported
  case failed(String)
}

/// Platform-agnostic OS drag-out driver interface.
public protocol DragOutDriver: Sendable {
  func beginDrag(
    _ payload: DragOutPayload,
    in windowHandle: NativeSurfaceHandle,
    at position: SIMD2<Float>
  ) -> DragOutResult
}

/// Factory creating the default platform-appropriate `DragOutDriver`.
public enum DragOutDriverFactory {
  public static func makeDefault() -> any DragOutDriver {
    #if os(macOS) && canImport(CSerenaMacDesktop)
      return MacDragOutDriver()
    #else
      return UnsupportedDragOutDriver()
    #endif
  }
}

/// Honest `DragOutDriver` for platforms without a native drag-out implementation.
public struct UnsupportedDragOutDriver: DragOutDriver, Sendable {
  public init() {}

  public func beginDrag(
    _: DragOutPayload,
    in _: NativeSurfaceHandle,
    at _: SIMD2<Float>
  ) -> DragOutResult {
    .unsupported
  }
}

/// Recorded drag-out invocation captured by `MockDragOutDriver`.
public struct MockDragOutRequest: Sendable, Equatable {
  public let payload: DragOutPayload
  public let windowHandle: NativeSurfaceHandle
  public let position: SIMD2<Float>
}

/// Deterministic mock `DragOutDriver` for headless tests across all platforms.
public final class MockDragOutDriver: DragOutDriver, Sendable {
  private struct Storage: Sendable {
    var defaultResult: DragOutResult
    var requests: [MockDragOutRequest] = []
  }

  private let storage: Mutex<Storage>

  public init(defaultResult: DragOutResult = .started) {
    self.storage = Mutex(Storage(defaultResult: defaultResult))
  }

  public var recordedRequests: [MockDragOutRequest] {
    storage.withLock { $0.requests }
  }

  public func setResult(_ result: DragOutResult) {
    storage.withLock { $0.defaultResult = result }
  }

  public func beginDrag(
    _ payload: DragOutPayload,
    in windowHandle: NativeSurfaceHandle,
    at position: SIMD2<Float>
  ) -> DragOutResult {
    guard let sanitized = payload.sanitized else { return .emptyPayload }
    guard position.x.isFinite && position.y.isFinite else {
      return .failed("Drag position must be finite")
    }
    return storage.withLock { current in
      current.requests.append(
        MockDragOutRequest(payload: sanitized, windowHandle: windowHandle, position: position)
      )
      return current.defaultResult
    }
  }
}

/// macOS `NSDraggingSession` drag-out driver backed by `MacShellBridge`.
public final class MacDragOutDriver: DragOutDriver, Sendable {
  public init() {}

  public func beginDrag(
    _ payload: DragOutPayload,
    in windowHandle: NativeSurfaceHandle,
    at position: SIMD2<Float>
  ) -> DragOutResult {
    guard let sanitized = payload.sanitized else { return .emptyPayload }
    guard !windowHandle.isNull else { return .failed("Invalid native window handle") }
    guard position.x.isFinite && position.y.isFinite else {
      return .failed("Drag position must be finite")
    }
    let started: Bool
    switch sanitized {
    case .files(let paths):
      started = MacShellBridge.dragOutFiles(paths, in: windowHandle, at: position)
    case .text(let value):
      started = MacShellBridge.dragOutText(value, in: windowHandle, at: position)
    }
    return started ? .started : .failed("NSDraggingSession could not be initiated")
  }
}

/// High-level cross-platform OS drag-out coordinator.
public final class DragOutCenter: Sendable {
  public let driver: any DragOutDriver

  public init(driver: any DragOutDriver = DragOutDriverFactory.makeDefault()) {
    self.driver = driver
  }

  @discardableResult
  public func beginDrag(
    _ payload: DragOutPayload,
    in windowHandle: NativeSurfaceHandle,
    at position: SIMD2<Float>
  ) -> DragOutResult {
    guard let sanitized = payload.sanitized else { return .emptyPayload }
    return driver.beginDrag(sanitized, in: windowHandle, at: position)
  }

  @discardableResult
  public func dragFiles(
    _ paths: [String],
    in windowHandle: NativeSurfaceHandle,
    at position: SIMD2<Float>
  ) -> DragOutResult {
    beginDrag(.files(paths), in: windowHandle, at: position)
  }

  @discardableResult
  public func dragText(
    _ text: String,
    in windowHandle: NativeSurfaceHandle,
    at position: SIMD2<Float>
  ) -> DragOutResult {
    beginDrag(.text(text), in: windowHandle, at: position)
  }
}
