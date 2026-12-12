import Testing

@testable import API

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite
struct PackageTests {
  @Test func discoversProductsAndReexportsAcrossPackages() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let extras = root.appending(path: "Macros")
    try FileManager.default.createDirectory(at: extras, withIntermediateDirectories: true)
    try writeGraph("Facade", "View", in: root)
    try writeGraph("Facade", "helper()", in: root, suffix: "@Swift")
    try writeGraph("Events", "Key", in: root)
    try writeGraph("Annotations", "Entry", in: extras)
    try writeGraph("Annotations", "helper()", in: extras, suffix: "@Swift")
    try write("@_exported public import struct Events.Key", to: root.appending(path: "UI.swift"))
    try write("@_exported public import Facade", to: extras.appending(path: "Entry.swift"))

    var inventory = Inventory()
    let ui = try manifest(in: root, package: "Root", module: "Facade", file: "UI.swift")
    try inventory.add(ui, graphs: root)
    let macros = try manifest(
      in: extras, package: "Macros", module: "Annotations", file: "Entry.swift"
    )
    try inventory.add(macros, graphs: extras)
    let rows = try inventory.snapshot(scope: "root+macros").records
    #expect(rows.contains("product Root/RootKit -> Facade"))
    #expect(rows.contains("product Macros/MacrosKit -> Annotations"))
    #expect(rows.contains("export Annotations -> Facade"))
    #expect(rows.contains("export Facade -> struct Events.Key"))
    #expect(rows.contains { $0.hasPrefix("Events.Key |") })
    #expect(rows.contains { $0.hasPrefix("Facade.helper() |") })
    #expect(!rows.contains { $0.hasPrefix("Annotations.helper() |") })
    #expect(rows.contains { $0.hasPrefix("Annotations.Entry |") })
    #expect(!rows.contains { $0.contains("Unused") || $0.contains("Hidden") })
    try FileManager.default.removeItem(at: root.appending(path: "Facade.symbols.json"))
    #expect(throws: Failure.self) { try inventory.snapshot(scope: "root+macros") }
  }

  private func manifest(in root: URL, package: String, module: String, file: String) throws
    -> Manifest
  {
    let additional =
      package == "Root"
      ? #",{"name":"Events","c99name":"Events","path":".","sources":[]}"# : ""
    let path = String(decoding: try JSONEncoder().encode(root.path), as: UTF8.self)
    let json = """
      {
        "name":"\(package)", "path":\(path),
        "products":[
          {"name":"\(package)Kit","targets":["\(module)"],"type":{"library":["automatic"]}},
          {"name":"Unused","targets":["Unused"],"type":{"executable":null}}
        ],
        "targets":[
          {"name":"\(module)","c99name":"\(module)","path":".","sources":["\(file)"]}
          \(additional)
        ]
      }
      """
    return try JSONDecoder().decode(Manifest.self, from: Data(json.utf8))
  }

  private func writeGraph(_ owner: String, _ name: String, in root: URL, suffix: String = "")
    throws
  {
    let hidden = """
      ,{"identifier":{"precise":"Hidden"}, "kind":{"identifier":"swift.struct"},
        "pathComponents":["Hidden"],"accessLevel":"public",
        "declarationFragments":[{"spelling":"Hidden"}]}
      """
    let json = """
      {
        "metadata":{"generator":"Swift","formatVersion":{"major":0}},
        "module":{"name":"\(owner)","platform":{"architecture":"arm64"}},
        "symbols":[{
          "identifier":{"precise":"\(name)"}, "kind":{"identifier":"swift.struct"},
          "pathComponents":["\(name)"],"accessLevel":"public",
          "declarationFragments":[{"spelling":"\(name)"}]
        }\(suffix.isEmpty && owner != "Annotations" ? hidden : "")],"relationships":[]
      }
      """
    try write(json, to: root.appending(path: "\(owner)\(suffix).symbols.json"))
  }

  private func write(_ contents: String, to url: URL) throws {
    try Data(contents.utf8).write(to: url)
  }
}
