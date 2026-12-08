public import Observation
public import SerenaRuntime

/// Two-way reactive value projection evaluated on `@AppActor`.
///
/// Supports `@dynamicMemberLookup` key-path projection (`$binding.childField`) and `nonisolated`
/// construction (including `.constant(_:)`) for ergonomic use across `View` initializers.
@dynamicMemberLookup
@propertyWrapper
public struct Binding<Value> {
  fileprivate enum Storage {
    case closure(get: @AppActor () -> Value, set: @AppActor (Value) -> Void)
    case constant(Value)
  }

  private let storage: Storage

  /// Creates a binding backed by explicit `@AppActor` getter and setter closures.
  public init(
    get: @escaping @AppActor () -> Value,
    set: @escaping @AppActor (Value) -> Void
  ) {
    self.storage = .closure(get: get, set: set)
  }

  /// Creates a binding from an existing `Binding` projection (used by `@Binding` synthesis).
  public init(projectedValue: Self) {
    self = projectedValue
  }

  private init(constant value: Value) {
    self.storage = .constant(value)
  }

  /// Creates an immutable binding that always reads `value` and ignores writes.
  public static func constant(_ value: Value) -> Self {
    Self(constant: value)
  }

  /// Current bound value read and mutated on `@AppActor`.
  @AppActor
  public var wrappedValue: Value {
    get {
      switch storage {
      case .closure(let getter, _):
        getter()
      case .constant(let value):
        value
      }
    }
    nonmutating set {
      switch storage {
      case .closure(_, let setter):
        setter(newValue)
      case .constant:
        break
      }
    }
  }

  /// Self projection (`$value`) yielding this `Binding<Value>`.
  public var projectedValue: Self {
    self
  }

  /// Projects a nested mutable property via `WritableKeyPath` into a child `Binding<Subject>`.
  @AppActor
  public subscript<Subject>(
    dynamicMember keyPath: WritableKeyPath<Value, Subject>
  ) -> Binding<Subject> {
    switch storage {
    case .constant(let value):
      return .constant(value[keyPath: keyPath])
    case .closure(let getter, let setter):
      return Binding<Subject>(
        get: { getter()[keyPath: keyPath] },
        set: { newValue in
          var current = getter()
          current[keyPath: keyPath] = newValue
          setter(current)
        }
      )
    }
  }
}

extension Binding: Sendable where Value: Sendable {}
extension Binding.Storage: Sendable where Value: Sendable {}

/// Property wrapper projecting mutable properties of an `@Observable` reference object into
/// `Binding<Subject>` values via `$model.property` on `@AppActor`.
@dynamicMemberLookup
@propertyWrapper
public struct Bindable<Value: AnyObject & Observable> {
  public var wrappedValue: Value

  public var projectedValue: Self {
    self
  }

  public init(wrappedValue: Value) {
    self.wrappedValue = wrappedValue
  }

  public init(_ wrappedValue: Value) {
    self.wrappedValue = wrappedValue
  }

  /// Projects any `ReferenceWritableKeyPath` on the wrapped `@Observable` object into a `Binding`.
  @AppActor
  public subscript<Subject>(
    dynamicMember keyPath: ReferenceWritableKeyPath<Value, Subject>
  ) -> Binding<Subject> {
    let target = wrappedValue
    return Binding(
      get: { target[keyPath: keyPath] },
      set: { target[keyPath: keyPath] = $0 }
    )
  }
}
