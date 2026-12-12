#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif os(Windows)
  import CRT
#endif

@main enum Check {
  static func main() {
    do {
      try run(arguments: Array(CommandLine.arguments.dropFirst()))
    } catch {
      print("error: \(error)")
      exit(1)
    }
  }

  static func run(arguments: [String]) throws {
    let usage = "usage: check-structure ROOT [--inventory | [--strict] [--against PRIOR.json]]"
    var args = arguments[...]
    guard let root = args.popFirst(), !root.hasPrefix("--") else { throw Failure(usage) }
    if args == ["--inventory"] {
      let audit = try Audit.scan(root: root)
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
      print(String(decoding: try encoder.encode(audit.inventory), as: UTF8.self))
      return
    }
    let strict = args.first == "--strict"
    if strict { args.removeFirst() }
    let baselinePath = root + "/scripts/structure-baseline.json"
    let baseline = try load(baselinePath)
    if !args.isEmpty {
      guard args.popFirst() == "--against", let prior = args.popFirst(), args.isEmpty else {
        throw Failure(usage)
      }
      let raised = growth(baseline, above: try load(prior))
      guard raised.isEmpty else {
        throw Failure("raised baseline ceilings:\n" + raised.joined(separator: "\n"))
      }
    }
    let audit = try Audit.scan(root: root)
    for warning in audit.warnings { print("warning: \(warning)") }
    try validate(audit.inventory, baseline: baseline, strict: strict)
    print("Structure: \(audit.fileCount) Swift files; \(audit.inventory.count) exception paths.")
  }

  static func validate(_ current: Inventory, baseline: Inventory, strict: Bool) throws {
    let exceeded = growth(current, above: baseline)
    guard exceeded.isEmpty else { throw Failure(exceeded.joined(separator: "\n")) }
    if strict, current != baseline {
      throw Failure("reductions found; refresh scripts/structure-baseline.json with --inventory")
    }
  }

  private static func load(_ path: String) throws -> Inventory {
    do {
      let data = try Data(contentsOf: URL(fileURLWithPath: path))
      return try JSONDecoder().decode(Inventory.self, from: data)
    } catch {
      throw Failure("\(path): \(error)")
    }
  }
}
