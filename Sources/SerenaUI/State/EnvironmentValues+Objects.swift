public import Observation
package import SerenaCore
public import SerenaRuntime

// MARK: - DismissAction

/// Environment action dismissing the enclosing presentation or popping the top navigation
/// destination, read via `@Environment(\.dismiss)`.
public struct DismissAction: Sendable, Equatable {
  private final class Storage: Sendable {
    let action: @UIActor () -> Void

    init(_ action: @escaping @UIActor () -> Void) {
      self.action = action
    }
  }

  /// Default no-op `DismissAction` singleton used when no presentation or navigation stack handles
  /// dismissal.
  public static let `default` = DismissAction {}

  private let storage: Storage

  public init(_ action: @escaping @UIActor () -> Void) {
    self.storage = Storage(action)
  }

  /// Invokes the enclosing dismissal action on `@AppActor`.
  @UIActor
  public func callAsFunction() {
    storage.action()
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.storage === rhs.storage
  }
}

// MARK: - Type-Keyed Observable Object Storage

/// `@AppActor`-isolated reference wrapper storing an `@Observable` class instance in
/// `EnvironmentValues` without `@unchecked Sendable`.
///
/// Actor isolation guarantees only `@AppActor` can construct the box, dereference `object`, or
/// release `object` on `deinit`, while `nonisolated let instanceID` lets `EnvironmentValues.==`
/// and `EnvironmentDependency.matches(_:)` compare identity in O(1) from any context.
@AppActor
internal final class EnvironmentObjectBox {
  internal let object: AnyObject
  internal nonisolated let instanceID: ObjectIdentifier

  internal init(_ object: AnyObject) {
    self.object = object
    self.instanceID = ObjectIdentifier(object)
  }

  isolated deinit {}
}

extension EnvironmentValues {
  /// Action dismissing the current presentation or popping the top `NavigationStack` destination.
  public var dismiss: DismissAction {
    get {
      Self.activeRecorder?.record(.dismiss) { .dismiss(storage.dismiss) }
      return storage.dismiss
    }
    set {
      Self.activeWriteTracker?.record(.dismiss)
      guard storage.dismiss != newValue else { return }
      ensureUnique().dismiss = newValue
    }
  }

  internal var rawDismiss: DismissAction { storage.dismiss }

  internal func objectBox(for typeID: ObjectIdentifier) -> EnvironmentObjectBox? {
    let box = storage.objects[typeID]
    Self.activeRecorder?.record(.object(typeID)) {
      .object(typeID: typeID, instanceID: box?.instanceID)
    }
    return box
  }

  internal mutating func setObjectBox(
    _ box: EnvironmentObjectBox?,
    for typeID: ObjectIdentifier
  ) {
    Self.activeWriteTracker?.record(.object(typeID))
    guard storage.objects[typeID]?.instanceID != box?.instanceID else { return }
    ensureUnique().objects[typeID] = box
  }

  internal func rawObjectInstanceID(for typeID: ObjectIdentifier) -> ObjectIdentifier? {
    storage.objects[typeID]?.instanceID
  }

  /// Reads or writes an `@Observable` object instance keyed by its static type `T` on `@AppActor`.
  @AppActor
  public subscript<T: AnyObject & Observable>(objectType: T.Type) -> T? {
    get {
      objectBox(for: ObjectIdentifier(objectType))?.object as? T
    }
    set {
      setObjectBox(newValue.map(EnvironmentObjectBox.init), for: ObjectIdentifier(objectType))
    }
  }
}

// MARK: - Type-Keyed Environment Scoping View & Modifier

/// Scoping primitive view injecting an `@Observable` object keyed by `ObjectIdentifier(T.self)`
/// into its descendant subtree's `EnvironmentValues`.
package struct EnvironmentObjectScopeView<Content: View>: PrimitiveView, ViewLowerable {
  package let typeID: ObjectIdentifier
  internal let box: EnvironmentObjectBox?
  package let provenance: SourceProvenance
  package let content: Content

  internal init(
    typeID: ObjectIdentifier,
    box: EnvironmentObjectBox?,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column,
    @ViewBuilder content: () -> Content
  ) {
    self.typeID = typeID
    self.box = box
    self.provenance = SourceProvenance(fileID: fileID, line: line, column: column)
    self.content = content()
  }

  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let previousLayer = session.environmentLayer
    let wrappedOverlay = overlayPatch.map {
      session.wrapStylePatchCallbacks($0, with: previousLayer)
    }
    var scopedEnv = session.environment
    scopedEnv.setObjectBox(box, for: typeID)
    let id = typeID
    let capturedBox = box
    let childPath = path.child(tag: 0x0C, value: 2)
    return session.withScopedEnvironment(
      scopedEnv,
      shadowedKeys: [.object(id)],
      apply: { $0.setObjectBox(capturedBox, for: id) },
      body: { $0.lowerView(content, path: childPath, overlayPatch: wrappedOverlay) }
    )
  }
}

extension View {
  /// Injects an `@Observable` object into the environment keyed by its static type `T` so
  /// descendants can read it with `@Environment(T.self)` or `@Environment(T?.self)`.
  @AppActor
  public func environment<T: AnyObject & Observable>(
    _ object: T?,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) -> some View {
    EnvironmentObjectScopeView(
      typeID: ObjectIdentifier(T.self),
      box: object.map(EnvironmentObjectBox.init),
      fileID: fileID,
      line: line,
      column: column
    ) { self }
  }
}
