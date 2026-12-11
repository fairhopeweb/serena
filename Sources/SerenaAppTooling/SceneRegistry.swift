public import SerenaCore
private import SerenaInspector
private import Synchronization

/// Metadata describing a named application scene registered for `--scene` and `--list-scenes`.
public struct SceneDescriptor: Sendable, Equatable {
  public let name: String
  public let description: String
  package let provenance: SourceProvenance

  public init(
    name: String,
    description: String = "",
    provenance: SourceProvenance? = nil,
    fileID: StaticString = #fileID,
    line: UInt = #line,
    column: UInt = #column
  ) {
    self.name = name
    self.description = description
    self.provenance = provenance ?? SourceProvenance(fileID: fileID, line: line, column: column)
  }
}

/// Thread-safe registry of `SceneDescriptor` entries for deterministic `--list-scenes` discovery.
public final class SceneRegistry: Sendable {
  private let storage = Mutex<[SceneDescriptor]>([])

  public init() {}

  /// Registers a single scene descriptor, replacing any prior entry with the same `name`.
  public func register(_ descriptor: SceneDescriptor) {
    storage.withLock { entries in
      if let index = entries.firstIndex(where: { $0.name == descriptor.name }) {
        entries[index] = descriptor
      } else {
        entries.append(descriptor)
      }
    }
  }

  /// Registers multiple scene descriptors in order.
  public func register(_ descriptors: [SceneDescriptor]) {
    storage.withLock { entries in
      for descriptor in descriptors {
        if let index = entries.firstIndex(where: { $0.name == descriptor.name }) {
          entries[index] = descriptor
        } else {
          entries.append(descriptor)
        }
      }
    }
  }

  /// Returns all registered scene descriptors in registration order.
  public func all() -> [SceneDescriptor] {
    storage.withLock { $0 }
  }

  /// Encodes all registered scene descriptors as a deterministic RFC 8259 JSON array.
  package func listJSON() -> String {
    let encoded: [JSONValue] = all().map { descriptor in
      .object([
        "name": .string(descriptor.name),
        "description": .string(descriptor.description),
        "provenance": .string(descriptor.provenance.description),
      ])
    }
    return JSONValue.array(encoded).encode()
  }
}
