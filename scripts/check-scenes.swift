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
#endif
private struct SceneEntry: Decodable { let name: String }
private struct Bounds: Decodable {
  let width: Double
  let height: Double
}
private struct TreeFile: Decodable {
  let rootID: UInt64
  let tree: Node?
}
private struct Node: Decodable {
  let id: UInt64
  let role: String
  let key: String?
  let label: String?
  let bounds: Bounds?
  let states: [String]?
  let provenance: String?
  let children: [Node]?
}
private let interactive = Set(
  "button switch checkbox radio text-field multiline-text-field link slider menu-item tab"
    .split(separator: " "))
private let placeholders = Set(
  "window group generic dialog scroll-view list toolbar table tab-list menu".split(separator: " "))
private func smallSize(_ b: Bounds?) -> String? {
  guard let b, b.width.isFinite, b.height.isFinite else { return "invalid" }
  return b.width < 24 || b.height < 24
    ? "\((b.width * 10).rounded() / 10)x\((b.height * 10).rounded() / 10)pt" : nil
}
private func validPNG(_ p: String) -> Bool {
  guard let d = try? Data(contentsOf: URL(fileURLWithPath: p)), d.count >= 67 else { return false }
  return d.starts(with: [0x89, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82])
    && d.suffix(12).elementsEqual([0, 0, 0, 0, 73, 69, 78, 68, 0xAE, 0x42, 0x60, 0x82])
    && d[16..<20].contains { $0 != 0 } && d[20..<24].contains { $0 != 0 }
}
private func visibleNodes(from root: Node) -> [Node] {
  var out: [Node] = []
  var stack = [root]
  while let n = stack.popLast() {
    if n.states?.contains("hidden") == true { continue }
    out.append(n)
    stack.append(contentsOf: (n.children ?? []).reversed())
  }
  return out
}
private func runScenes(_ app: String, _ path: String) -> Int32 {
  var seen: Set<String> = []
  guard let d = try? Data(contentsOf: URL(fileURLWithPath: path)),
    let list = try? JSONDecoder().decode([SceneEntry].self, from: d), !list.isEmpty,
    list.allSatisfy({
      !$0.name.utf8.contains { $0 == 0 || $0 == 10 || $0 == 13 }
        && !$0.name.allSatisfy(\.isWhitespace) && seen.insert($0.name).inserted
    })
  else {
    print("ERR [catalog] \(app): invalid, empty, newline/NUL, or duplicate scene")
    return 1
  }
  for e in list { print(e.name) }
  return 0
}
private func runAudit(_ args: [String]) -> Int32 {
  guard !args.isEmpty, args.count % 4 == 0 else { return 2 }
  var errs: [String] = []
  var smalls: [String] = []
  var distinctMissing: Set<String> = []
  for i in stride(from: 0, to: args.count, by: 4) {
    let (app, scene, png, tree) = (args[i], args[i + 1], args[i + 2], args[i + 3])
    if !validPNG(png) { errs.append("ERR [invalid-png] \(app) / \(scene): \(png)") }
    let file = (try? Data(contentsOf: URL(fileURLWithPath: tree)))
      .flatMap { try? JSONDecoder().decode(TreeFile.self, from: $0) }
    guard let root = file?.tree else {
      errs.append("ERR [\(file == nil ? "invalid-tree" : "empty-root")] \(app) / \(scene): \(tree)")
      continue
    }
    if root.id != file?.rootID { errs.append("ERR [invalid-tree] \(app) / \(scene): rootID") }
    let vis = visibleNodes(from: root)
    if vis.allSatisfy({ placeholders.contains(Substring($0.role)) }) {
      errs.append("ERR [empty-root] \(app) / \(scene): \(root.role) \(root.provenance ?? "-")")
    }
    var keys: Set<String> = []
    for n in vis {
      let (k, p) = (n.key ?? "-", n.provenance ?? "-")
      if let nk = n.key, !nk.isEmpty, !keys.insert(nk).inserted {
        errs.append("ERR [duplicate-key] \(app) / \(scene): key=\(nk) \(p)")
      }
      guard interactive.contains(Substring(n.role)) else { continue }
      if (n.label ?? "").allSatisfy(\.isWhitespace) {
        distinctMissing.insert("\(app)|\(n.role)|\(k)|\(p)")
        errs.append("ERR [missing-label] \(app) / \(scene): \(n.role) key=\(k) \(p)")
      }
      if let sz = smallSize(n.bounds) {
        smalls.append("WARN [small-target] \(app) / \(scene): \(n.role) key=\(k) \(sz) \(p)")
      }
    }
  }
  for line in errs + smalls { print(line) }
  let c: (String) -> Int = { t in errs.count { $0.hasPrefix("ERR [\(t)]") } }
  print(
    "Summary: scenes=\(args.count / 4) errors=\(errs.count) empty_roots=\(c("empty-root")) "
      + "missing_labels=\(c("missing-label")) (\(distinctMissing.count) distinct) "
      + "duplicate_keys=\(c("duplicate-key")) small_targets=\(smalls.count)")
  return errs.isEmpty ? 0 : 1
}
switch CommandLine.arguments.dropFirst().first {
case "scenes" where CommandLine.arguments.count == 4:
  exit(runScenes(CommandLine.arguments[2], CommandLine.arguments[3]))
case "audit":
  exit(runAudit(Array(CommandLine.arguments.dropFirst(2))))
default:
  exit(2)
}
