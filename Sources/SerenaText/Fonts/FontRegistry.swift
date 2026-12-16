private import Synchronization

#if canImport(FoundationEssentials)
  public import FoundationEssentials
#else
  public import Foundation
#endif

/// Process-wide font registrations shared by existing and future text systems.
/// Parsing happens on the caller's thread, outside the registry lock.
public enum FontRegistry {
  struct Registration: Sendable {
    let family: String
    let face: SFNTFontFace
  }

  private struct State {
    var registrations: [Registration] = []
    var observers: [UInt64: @Sendable () -> Void] = [:]
    var nextID: UInt64 = 0
  }

  private static let state = Mutex(State())
  private static let revision = Atomic<UInt64>(0)

  /// Increases after each successful update, including late registrations.
  public static var generation: UInt64 { revision.load(ordering: .acquiring) }

  /// Registers all faces in a local font file and returns the first family name.
  @discardableResult
  public static func register(url: URL) throws -> String {
    guard url.isFileURL else { throw FontDiscoveryError.invalidPath(url.absoluteString) }
    let faces = try FontDiscovery.loadCollection(atPath: url.path(percentEncoded: false))
    return try publish(faces, name: nil)
  }

  /// Registers all faces in an SFNT or font collection. A name adds a family alias.
  @discardableResult
  public static func register(data: Data, name: String? = nil) throws -> String {
    try publish(SFNTParser.parseCollection(Array(data)), name: name)
  }

  private static func publish(_ faces: [SFNTFontFace], name: String?) throws -> String {
    guard let first = faces.first else { throw SFNTError.invalidFaceIndex(0) }
    let alias = name.map(TextSystem.trimmedFamily).flatMap { $0.isEmpty ? nil : $0 }
    let observers = state.withLock { state in
      let initialCount = state.registrations.count
      for face in faces {
        let family = TextSystem.normalizedFamily(alias ?? face.familyName)
        guard
          !state.registrations.contains(where: {
            $0.face.faceID == face.faceID && $0.family == family
          })
        else { continue }
        state.registrations.append(Registration(family: family, face: face))
      }
      guard state.registrations.count != initialCount else { return [] as [@Sendable () -> Void] }
      revision.store(UInt64(state.registrations.count), ordering: .releasing)
      return Array(state.observers.values)
    }
    for wake in observers { wake() }
    return alias ?? first.familyName
  }

  static func registrations(after generation: UInt64) -> ArraySlice<Registration> {
    state.withLock { $0.registrations.dropFirst(Int(generation)) }
  }

  package final class Observation: Sendable {
    fileprivate let id: UInt64
    fileprivate init(id: UInt64) { self.id = id }
    deinit {
      _ = state.withLock { $0.observers.removeValue(forKey: id) }
    }
  }

  package static func observe(_ wake: @escaping @Sendable () -> Void) -> Observation {
    state.withLock { state in
      state.nextID += 1
      state.observers[state.nextID] = wake
      return Observation(id: state.nextID)
    }
  }
}

extension TextSystem {
  /// Pulls only the registrations this system has yet to see. A cache hit uses a single load.
  @discardableResult
  package mutating func syncRegisteredFonts() -> Bool {
    guard registeredGeneration != FontRegistry.generation else { return false }
    let additions = FontRegistry.registrations(after: registeredGeneration)
    for registration in additions {
      let face = registration.face
      applicationFonts[registration.family, default: []].append(face)
      let original = Self.normalizedFamily(face.familyName)
      if original != registration.family { applicationFonts[original, default: []].append(face) }
      if registeredFaceIDs.insert(face.faceID).inserted { fonts.append(face) }
      if !fallbackFonts.registered.contains(where: { $0.faceID == face.faceID }) {
        fallbackFonts.registered.append(face)
      }
      facesByID[face.faceID] = face
      hasVariableFonts = hasVariableFonts || !face.variationAxes.isEmpty
    }
    registeredGeneration += UInt64(additions.count)
    registryGeneration += UInt64(additions.count)
    invalidateTextCaches()
    return true
  }
}
