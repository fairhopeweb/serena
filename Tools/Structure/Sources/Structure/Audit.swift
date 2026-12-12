#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

struct Failure: Error, CustomStringConvertible {
  let description: String

  init(_ message: String) {
    description = message
  }
}

typealias Inventory = [String: [String: Int]]

struct Audit {
  private(set) var inventory: Inventory = [:]
  private(set) var warnings: [String] = []
  private(set) var fileCount = 0

  static func scan(root: String) throws -> Audit {
    var audit = Audit()
    try audit.walk(root: root, directory: "")
    guard audit.fileCount > 0 else { throw Failure("\(root): no Swift sources found") }
    return audit
  }

  private mutating func walk(root: String, directory: String) throws {
    let manager = FileManager.default
    let roots = ["Sources", "Tests", "Plugins", "Examples", "Macros", "Tools", "scripts"]
    let prefix = directory.isEmpty ? "" : directory + "/"
    var files: [String] = []
    for name in try manager.contentsOfDirectory(atPath: root + "/" + directory).sorted() {
      if name.hasPrefix(".") { continue }
      let path = prefix + name
      let fullPath = root + "/" + path
      let attributes = try manager.attributesOfItem(atPath: fullPath)
      switch attributes[.type] as? FileAttributeType {
      case .typeDirectory:
        if directory.isEmpty, !roots.contains(name) { continue }
        try walk(root: root, directory: path)
      case .typeRegular where name.hasSuffix(".swift"):
        files.append(name)
        try inspect(path: path, source: String(contentsOfFile: fullPath, encoding: .utf8))
      default:
        continue
      }
    }
    inspect(directory: directory.isEmpty ? "." : directory, files: files)
  }

  mutating func inspect(directory: String, files: [String]) {
    if files.count > 35 {
      warnings.append("\(directory): \(files.count) direct Swift files (aim for ≤ 35)")
    }
    if files.count > 50 { inventory[directory, default: [:]]["files"] = files.count }
    var families: [String: Int] = [:]
    for name in files {
      let stem = name.dropLast(".swift".count).prefix { $0 != "+" }
      families[String(stem), default: 0] += 1
    }
    for (stem, count) in families where count > 1 {
      inventory[directory, default: [:]]["family \(stem)"] = count
    }
  }

  mutating func inspect(path: String, source: String) throws {
    var lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    if lines.last?.isEmpty == true { lines.removeLast() }
    guard lines.count <= 800 else {
      throw Failure("\(path): \(lines.count) lines exceeds the hard cap of 800")
    }
    var metrics = try BodyVisitor.inspect(source, path: path)
    if lines.count >= 550 {
      warnings.append("\(path): \(lines.count) lines (aim for < 550)")
      metrics["lines"] = lines.count
    }
    let widths = lines.lazy.map(\.count).filter { $0 > 100 }.sorted(by: >)
    for (index, width) in widths.enumerated() {
      metrics["width #\(index + 1)"] = width
    }
    if !metrics.isEmpty { inventory[path] = metrics }
    fileCount += 1
  }
}

/// Compare individual measurements, never a global total or a single maximum per file.
func growth(_ current: Inventory, above baseline: Inventory) -> [String] {
  var errors: [String] = []
  for (path, metrics) in current {
    for (metric, value) in metrics {
      let ceiling = baseline[path]?[metric] ?? 0
      if value > ceiling {
        let detail = ceiling == 0 ? "new exception" : "ceiling \(ceiling)"
        errors.append("\(path): \(metric) = \(value) (\(detail))")
      }
    }
  }
  return errors.sorted()
}
