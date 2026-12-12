#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

struct Failure: Error, CustomStringConvertible {
  let description: String
  init(_ description: String) { self.description = description }
}

/// SwiftPM's resolved source lists keep excluded files and example snippets out of the audit.
struct Manifest: Decodable {
  struct Product: Decodable {
    struct Kind: Decodable { let library: [String]? }
    let name: String
    let type: Kind
    let targets: [String]
  }

  struct Target: Decodable {
    let name: String
    let c99name: String
    let path: String
    let sources: [String]
  }

  let name: String
  let path: String
  let products: [Product]
  let targets: [Target]
}

struct Export: Hashable {
  let module: String
  let selection: String?
  let declaration: String

  /// Symbol graphs omit imports. Require canonical, unconditional exports so unfamiliar syntax
  /// or a platform guard cannot silently shrink or widen the inventory.
  static func parse(_ source: String, file: String) throws -> Set<Export> {
    guard source.contains("@_exported") else { return [] }
    var exports: Set<Export> = []
    var depth = 0
    let code = try exportSource(source, file: file)
    for line in code.split(whereSeparator: \.isNewline) {
      let tokens = line.split(whereSeparator: \.isWhitespace)
      if tokens.first?.hasPrefix("#if") == true { depth += 1 }
      if tokens.first == "#endif" { depth -= 1 }
      guard line.contains("@_exported") else { continue }
      let error = Failure("Unsupported or conditional @_exported in \(file): \(line)")
      guard depth == 0, tokens.starts(with: ["@_exported", "public", "import"]),
        (4...5).contains(tokens.count), let last = tokens.last
      else { throw error }
      let names = last.split(separator: ".")
      guard names.count == tokens.count - 3,
        names.allSatisfy({ name in name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" } })
      else { throw error }
      exports.insert(
        Export(
          module: String(names[0]), selection: names.count == 2 ? String(names[1]) : nil,
          declaration: tokens.dropFirst(3).joined(separator: " ")
        )
      )
    }
    return exports
  }

  /// Read only files containing the attribute. Mask nested comments and literal text before
  /// recognizing declarations. Keep complex expressions out of files declaring re-exports.
  private static func exportSource(_ source: String, file: String) throws -> String {
    var text = source[...]
    var code = ""
    let ambiguous = Failure("Ambiguous @_exported in \(file); isolate imports in a Swift file")
    while let first = text.first {
      if text.hasPrefix("//") {
        text = text.drop(while: { !$0.isNewline })
      } else if text.hasPrefix("/*") {
        code += " "
        text = text.dropFirst(2)
        var depth = 1
        while depth > 0 {
          guard let next = text.first else { throw ambiguous }
          if text.hasPrefix("/*") {
            depth += 1
            text = text.dropFirst(2)
          } else if text.hasPrefix("*/") {
            depth -= 1
            text = text.dropFirst(2)
          } else {
            if next.isNewline { code += "\n" }
            text = text.dropFirst()
          }
        }
      } else if first == "\"" || first == "#" {
        let hashes = text.prefix { $0 == "#" }
        let body = text.dropFirst(hashes.count)
        guard body.first == "\"" else {
          code.append(first)
          text = text.dropFirst()
          continue
        }
        let quotes = body.hasPrefix("\"\"\"") ? "\"\"\"" : "\""
        let end = quotes + hashes
        let escape = "\\" + hashes
        text = body.dropFirst(quotes.count)
        while !text.hasPrefix(end) {
          guard !text.isEmpty else { throw ambiguous }
          if text.hasPrefix(escape) {
            text = text.dropFirst(escape.count)
            guard text.first != "(" else { throw ambiguous }
          }
          text = text.dropFirst()
        }
        code += "\"\""
        text = text.dropFirst(end.count)
      } else {
        guard first != "/" else { throw ambiguous }
        code.append(first)
        text = text.dropFirst()
      }
    }
    return code
  }
}

struct Inventory {
  private struct Module {
    let graphDirectory: URL
    let sourceDirectory: URL
    let sources: [String]

    func exports() throws -> Set<Export> {
      var exports: Set<Export> = []
      for file in sources where file.hasSuffix(".swift") {
        let url = sourceDirectory.appending(path: file)
        let source = try String(contentsOf: url, encoding: .utf8)
        exports.formUnion(try Export.parse(source, file: url.path))
      }
      return exports
    }
  }

  private var modules: [String: Module] = [:]
  private var products: Set<String> = []
  private var records: Set<String> = []
  private var environment: String?

  mutating func add(_ manifest: Manifest, graphs: URL) throws {
    let root = URL(fileURLWithPath: manifest.path)
    for target in manifest.targets {
      guard modules[target.c99name] == nil else {
        throw Failure("Duplicate target: \(target.c99name)")
      }
      modules[target.c99name] = Module(
        graphDirectory: graphs, sourceDirectory: root.appending(path: target.path),
        sources: target.sources
      )
    }
    for product in manifest.products where product.type.library != nil {
      for name in product.targets {
        guard let target = manifest.targets.first(where: { $0.name == name }) else {
          throw Failure("Missing library target: \(name)")
        }
        products.insert(target.c99name)
        records.insert("product \(manifest.name)/\(product.name) -> \(target.c99name)")
      }
    }
  }

  mutating func snapshot(scope: String) throws -> Snapshot {
    var full: Set<String> = []
    var selected: [String: Set<String>] = [:]
    var imports: [String: Set<String>] = [:]
    var pending = Array(products)
    while let name = pending.popLast() {
      guard full.insert(name).inserted else { continue }
      guard let module = modules[name] else { throw Failure("Unknown module: \(name)") }
      for item in try module.exports() {
        imports[name, default: []].insert(item.module)
        records.insert("export \(name) -> \(item.declaration)")
        if let selection = item.selection {
          selected[item.module, default: []].insert(selection)
        } else {
          pending.append(item.module)
        }
      }
    }
    // SwiftPM can copy transitive symbols that clients cannot name into an importing graph.
    // Record them once at their definition. Only explicit export edges convey visibility.
    var graphs: [String: [Graph]] = [:]
    for name in full.union(selected.keys) {
      guard let module = modules[name] else { throw Failure("Unknown module: \(name)") }
      let directory = module.graphDirectory
      var files = ["\(name).symbols.json"]
      let contents = try FileManager.default.contentsOfDirectory(atPath: directory.path)
      files += contents.filter { $0.hasPrefix("\(name)@") && $0.hasSuffix(".symbols.json") }
      graphs[name] = try files.map { try readGraph($0, from: directory) }
    }
    for (name, sources) in graphs.sorted(by: { $0.key < $1.key }) {
      var excluded: Set<String> = []
      for dependency in imports[name] ?? [] {
        for imported in graphs[dependency] ?? [] { excluded.formUnion(imported.identifiers) }
      }
      let selection = full.contains(name) ? nil : selected[name]
      let count = records.count
      for graph in sources.prefix(selection == nil ? sources.count : 1) {
        records.formUnion(try graph.rows(owner: name, selected: selection, excluding: excluded))
      }
      print("\(name): \(records.count - count) records\(selection == nil ? "" : " (selective)")")
    }
    guard let environment else { throw Failure("No library products found") }
    return Snapshot(header: "serena-api 1 \(scope) \(environment)", records: records)
  }

  private mutating func readGraph(_ file: String, from directory: URL) throws -> Graph {
    let url = directory.appending(path: file)
    guard FileManager.default.fileExists(atPath: url.path) else {
      throw Failure("Missing graph: \(url.path)")
    }
    let graph = try JSONDecoder().decode(Graph.self, from: Data(contentsOf: url))
    let origin = try graph.environment
    if let environment, environment != origin {
      throw Failure("Inconsistent compiler or platform in \(file): \(origin) vs \(environment)")
    }
    environment = origin
    return graph
  }
}
