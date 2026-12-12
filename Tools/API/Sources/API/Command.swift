#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

#if canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif os(Windows)
  import ucrt
#endif

struct Snapshot {
  let header: String
  let records: Set<String>

  func write(to directory: URL) throws {
    let file = directory.appending(path: "api.txt")
    guard !FileManager.default.fileExists(atPath: file.path) else {
      throw Failure("Refusing to overwrite \(file.path); choose a fresh output directory")
    }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let text = ([header] + records.sorted()).joined(separator: "\n") + "\n"
    try Data(text.utf8).write(to: file, options: .atomic)
    print("\(records.count) records in \(file.path)")
  }

  static func read(from directory: URL) throws -> Self {
    let file = directory.appending(path: "api.txt")
    let text = try String(contentsOf: file, encoding: .utf8)
    let rows = text.split(separator: "\n").map(String.init)
    guard let header = rows.first, header.hasPrefix("serena-api 1 "),
      rows.contains(where: { $0.hasPrefix("product ") })
    else { throw Failure("Invalid inventory: \(file.path)") }
    return Snapshot(header: header, records: Set(rows.dropFirst()))
  }

  func changes(to other: Self) throws -> [String] {
    guard header == other.header else {
      throw Failure("Incompatible inventory environments:\n\(header)\n\(other.header)")
    }
    return records.symmetricDifference(other.records).sorted().map { row in
      records.contains(row) ? "- \(row)" : "+ \(row)"
    }
  }
}

@main
struct Command {
  static func main() {
    do {
      let arguments = Array(CommandLine.arguments.dropFirst())
      let paths = arguments.dropFirst().map { URL(fileURLWithPath: $0) }
      switch arguments.first {
      case "snapshot" where paths.count == 3 || paths.count == 5:
        var inventory = Inventory()
        for index in stride(from: 1, to: paths.count, by: 2) {
          let data = try Data(contentsOf: paths[index])
          let manifest = try JSONDecoder().decode(Manifest.self, from: data)
          try inventory.add(manifest, graphs: paths[index + 1])
        }
        let scope = paths.count == 5 ? "root+macros" : "root"
        try inventory.snapshot(scope: scope).write(to: paths[0])
      case "diff" where paths.count == 2:
        let base = try Snapshot.read(from: paths[0])
        let changes = try base.changes(to: Snapshot.read(from: paths[1]))
        for change in changes { print(change) }
        let added = changes.count { $0.hasPrefix("+") }
        print("API records: \(added) added, \(changes.count - added) removed")
        if !changes.isEmpty { exit(1) }
      default:
        throw Failure("Use scripts/check-api.sh --help")
      }
    } catch {
      print("error: \(error)")
      exit(2)
    }
  }
}
