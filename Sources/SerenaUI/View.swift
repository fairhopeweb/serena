public import SerenaCore
public import SerenaRuntime

/// Declarative reactive UI view protocol evaluated on `@AppActor`.
public protocol View: SendableMetatype {
  associatedtype Body: View

  @ViewBuilder
  @AppActor
  var body: Body { get }
}

extension Never: View {
  public typealias Body = Never

  @AppActor
  public var body: Never {
    fatalError("Primitive SerenaUI views do not evaluate `body`.")
  }
}

/// Marker protocol for built-in leaf and container views that lower directly without a composite
/// `body` expansion.
public protocol PrimitiveView: View where Body == Never {}

extension PrimitiveView {
  @AppActor
  public var body: Never {
    fatalError("Primitive SerenaUI views do not evaluate `body`.")
  }
}

/// Internal protocol implemented by built-in views so `SerenaAppHost` lowers them with static
/// dispatch and zero runtime reflection.
internal protocol ViewLowerable {
  @AppActor
  func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode]
}

/// Lightweight deterministic 64-bit structural identity path built via FNV-1a mixing.
///
/// Encodes static call-tree position, tuple indices, conditional branch discriminators, and
/// explicit dynamic `ForEach` / `VirtualList` keys without allocating path arrays.
@frozen
public struct StructuralPath: BitwiseCopyable, Sendable, Equatable, Hashable {
  public let hash: UInt64

  private static let fnvOffsetBasis: UInt64 = 14_695_981_039_346_656_037
  @usableFromInline
  internal static let fnvPrime: UInt64 = 1_099_511_628_211

  @inlinable
  public init(rawHash: UInt64 = 14_695_981_039_346_656_037) {
    self.hash = rawHash == 0 ? 1 : rawHash
  }

  public static let root = StructuralPath(rawHash: fnvOffsetBasis)

  /// Mixes a 64-bit integer discriminator (such as a tuple slot or branch tag) into the path.
  @inlinable
  public func child(_ index: Int) -> StructuralPath {
    child(tag: 0x01, value: UInt64(bitPattern: Int64(index)))
  }

  /// Mixes an explicit tag byte and 64-bit payload into the path.
  @inlinable
  public func child(tag: UInt8, value: UInt64) -> StructuralPath {
    var h = mixByte(hash, tag)
    h = mixUInt64(h, value)
    return StructuralPath(rawHash: h)
  }

  /// Mixes an explicit stable string key (such as `.id(...)` or `ObservedSubtree(id:)`) into
  /// the path using deterministic UTF-8 byte hashing.
  @inlinable
  public func child(key: String) -> StructuralPath {
    var h = mixByte(hash, 0x02)
    for byte in key.utf8 {
      h = mixByte(h, byte)
    }
    h = mixByte(h, 0xFF)
    return StructuralPath(rawHash: h)
  }

  /// Mixes a dynamic `Hashable` item identifier (e.g. `ForEach` element ID) deterministically.
  public func child<ID: Hashable>(id: ID) -> StructuralPath {
    if let stringID = id as? String {
      return child(key: stringID)
    }
    if let intID = id as? Int {
      return child(tag: 0x03, value: UInt64(bitPattern: Int64(intID)))
    }
    if let uintID = id as? UInt64 {
      return child(tag: 0x04, value: uintID)
    }
    return child(key: String(describing: id))
  }

  /// Mixes a concrete Swift view type discriminator into the path.
  public func child<T>(type: T.Type) -> StructuralPath {
    child(key: String(reflecting: type))
  }

  /// Stable `NodeID` derived directly from this structural path (guaranteed non-zero).
  @inlinable
  public var nodeID: NodeID {
    NodeID(hash == 0 ? 1 : hash)
  }

  @inlinable
  internal func mixByte(_ current: UInt64, _ byte: UInt8) -> UInt64 {
    (current ^ UInt64(byte)) &* Self.fnvPrime
  }

  @inlinable
  internal func mixUInt64(_ current: UInt64, _ value: UInt64) -> UInt64 {
    var h = current
    var remaining = value
    for _ in 0..<8 {
      h = (h ^ (remaining & 0xFF)) &* Self.fnvPrime
      remaining >>= 8
    }
    return h
  }
}

/// Structural invalidation boundary enabling per-subtree SE-0506 `Observation` tracking.
///
/// The wrapped closure is evaluated lazily inside `withObservationTracking(options: .didSet)`.
/// While none of the `@Observable` properties read during that evaluation have changed (and the
/// `UIEnvironment` is unchanged), `SerenaAppHost` reuses the cached lowered subtree without
/// re-evaluating `content` or its descendant `View.body` properties.
public struct ObservedSubtree<Content: View>: PrimitiveView, ViewLowerable {
  public let id: String?
  public let provenance: SourceProvenance
  internal let contentBuilder: @AppActor () -> Content

  public init(
    id: String? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: @escaping @AppActor () -> Content
  ) {
    self.id = id
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.contentBuilder = content
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let slotPath = id.map { path.child(key: "observed:\($0)") } ?? path.child(tag: 0x0A, value: 1)
    let nodes = session.lowerObservedSubtree(
      slotPath: slotPath,
      debugID: id,
      builder: contentBuilder
    )
    guard let overlayPatch else {
      return nodes
    }
    return session.applyOverlayPatch(
      overlayPatch,
      to: nodes,
      path: path,
      fallbackProvenance: provenance
    )
  }
}
