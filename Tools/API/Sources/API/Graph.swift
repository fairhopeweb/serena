#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

/// Preserve the compiler's structured availability and constraint metadata without docs or paths.
private enum Metadata: Codable {
  case string(String)
  case number(Int)
  case flag(Bool)
  case array([Metadata])
  case object([String: Metadata])

  init(from decoder: any Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let value = try? container.decode(String.self) {
      self = .string(value)
    } else if let value = try? container.decode(Int.self) {
      self = .number(value)
    } else if let value = try? container.decode(Bool.self) {
      self = .flag(value)
    } else if let value = try? container.decode([Metadata].self) {
      self = .array(value)
    } else {
      self = .object(try container.decode([String: Metadata].self))
    }
  }

  func encode(to encoder: any Encoder) throws {
    var container = encoder.singleValueContainer()
    switch self {
    case .string(let value): try container.encode(value)
    case .number(let value): try container.encode(value)
    case .flag(let value): try container.encode(value)
    case .array(let value): try container.encode(value)
    case .object(let value): try container.encode(value)
    }
  }

  func text() throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    return String(decoding: try encoder.encode(self), as: UTF8.self)
  }
}

struct Graph: Decodable {
  private struct Module: Decodable {
    let name: String
    let platform: Metadata
  }

  private struct Header: Decodable {
    let generator: String
    let formatVersion: Metadata
  }

  private struct Symbol: Decodable {
    struct Kind: Decodable { let identifier: String }
    struct Identifier: Decodable { let precise: String }
    struct Fragment: Decodable {
      let spelling: String
      let preciseIdentifier: String?
    }

    let accessLevel: String
    let identifier: Identifier
    let kind: Kind
    let pathComponents: [String]
    let declarationFragments: [Fragment]
    let availability: Metadata?
    let swiftExtension: Metadata?
    let swiftGenerics: Metadata?

    func row(_ owner: String) throws -> String {
      let path = pathComponents.joined(separator: ".")
      let signature = declarationFragments.map(\.spelling).joined()
      let references = declarationFragments.compactMap(\.preciseIdentifier)
      var row = "\(owner).\(path) | \(kind.identifier) \(accessLevel) \(signature)"
      if let availability { row += try " | availability: \(availability.text())" }
      if let swiftExtension { row += try " | extension: \(swiftExtension.text())" }
      if let swiftGenerics { row += try " | generics: \(swiftGenerics.text())" }
      row += " | \(identifier.precise)"
      if !references.isEmpty { row += " \(references.joined(separator: " "))" }
      return row.replacing("\n", with: "\\n").replacing("\r", with: "\\r")
    }
  }

  private struct Relationship: Decodable {
    let kind: String
    let source: String
    let target: String
    let targetFallback: String?
    let swiftConstraints: Metadata?
  }

  private let metadata: Header
  private let module: Module
  private let symbols: [Symbol]
  private let relationships: [Relationship]

  var environment: String {
    get throws {
      try "\(metadata.generator) \(metadata.formatVersion.text()) \(module.platform.text())"
    }
  }

  var identifiers: Set<String> { Set(symbols.map(\.identifier.precise)) }

  /// A selective import exposes the nominal and its public members, not the rest of its module.
  func rows(owner: String, selected: Set<String>? = nil, excluding: Set<String> = []) throws
    -> Set<String>
  {
    guard owner == module.name else { throw Failure("Expected \(owner), found \(module.name)") }
    var result: Set<String> = []
    var names: [String: String] = [:]
    var matched: Set<String> = []
    for symbol in symbols where ["public", "open"].contains(symbol.accessLevel) {
      if excluding.contains(symbol.identifier.precise) { continue }
      guard let first = symbol.pathComponents.first else { throw Failure("Empty path in \(owner)") }
      if let selected, !selected.contains(first) { continue }
      if symbol.pathComponents.count == 1 { matched.insert(first) }
      names[symbol.identifier.precise] = symbol.pathComponents.joined(separator: ".")
      result.insert(try symbol.row(owner))
    }
    if let selected, !selected.isSubset(of: matched) {
      let missing = selected.subtracting(matched).sorted()
      throw Failure("Missing exported names in \(owner): \(missing)")
    }
    for edge in relationships where edge.kind != "memberOf" {
      if excluding.contains(edge.source) { continue }
      if selected != nil, names[edge.source] == nil { continue }
      let source = names[edge.source] ?? edge.source
      let target = names[edge.target] ?? edge.targetFallback ?? edge.target
      var row = "\(owner).\(source) | \(edge.kind) \(target) | \(edge.source) \(edge.target)"
      if let constraints = edge.swiftConstraints { row += try " \(constraints.text())" }
      result.insert(row)
    }
    return result
  }
}
