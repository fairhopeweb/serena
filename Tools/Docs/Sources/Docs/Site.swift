#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

// Read the directory entry itself, including dangling symlinks.
func kind(_ url: URL) -> FileAttributeType? {
  try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
}

struct Site {
  let directory: URL
  let base: String
  var bundle = false
  static let reserved = ["index.html", "home", "llms.txt", "llms-full.txt", "vercel.json"]

  private var sidecars: [String] {
    bundle
      ? ["static/llms.txt", "static/llms-full.txt", "config.json"]
      : ["llms.txt", "llms-full.txt", "vercel.json"]
  }

  private var prefix: String { bundle ? "static/" : "" }
  private var entries: [String] { sidecars + [prefix + "index.html", prefix + "home"] }
  private var checkedFiles: [String] {
    sidecars + [prefix + "index.html"] + Homepage.assets.map { prefix + "home/" + $0 }
  }

  func check() throws {
    let error = Failure(
      "Unrecognized or modified output in \(directory.path); use a fresh --out-dir")
    let paths = entries.map { directory.appending(path: $0) }
    let parts = base.split(separator: "/")
    guard let first = parts.dropFirst(bundle ? 1 : 0).first,
      !Self.reserved.contains(first.lowercased())
    else { throw error }
    if bundle, kind(directory.deletingLastPathComponent()) == .typeSymbolicLink { throw error }
    var path = directory
    for part in parts {
      if let type = kind(path), type != .typeDirectory { throw error }
      if bundle, kind(path) != nil {
        for name in try FileManager.default.contentsOfDirectory(atPath: path.path) {
          let entry = path.appending(component: name).path
          guard name == part || paths.contains(where: { $0.path == entry }) else { throw error }
        }
      }
      path.append(component: String(part))
    }
    let present = paths.map(kind)
    guard let type = kind(path) else {
      guard present.allSatisfy({ $0 == nil }) else { throw error }
      return
    }
    let marker = path.appending(path: ".serena-outputs")
    guard type == .typeDirectory, kind(marker) == .typeRegular,
      kind(path.appending(path: "linkable-entities.json")) == .typeRegular
    else { throw error }

    // Accept an owned DocC-only site exactly when neither homepage destination exists.
    let hasHome = present.dropFirst(sidecars.count).contains { $0 != nil }
    if hasHome {
      let home = directory.appending(path: prefix + "home")
      guard kind(home) == .typeDirectory,
        try Set(FileManager.default.contentsOfDirectory(atPath: home.path)) == Set(Homepage.assets)
      else { throw error }
    }
    let names = hasHome ? checkedFiles : sidecars
    guard names.allSatisfy({ kind(directory.appending(path: $0)) == .typeRegular }),
      try run(["cksum"] + names, in: directory, quiet: true) == Data(contentsOf: marker)
    else { throw error }
  }

  func publish(from work: URL, root: URL, prebuilt: Bool) throws {
    let files = FileManager.default
    guard sidecars.allSatisfy({ kind(root.appending(path: $0)) == .typeRegular }) else {
      throw Failure("Expected regular llms.txt, llms-full.txt and vercel.json files")
    }
    let source = try String(contentsOf: root.appending(path: "vercel.json"), encoding: .utf8)
    let json = Data(source.replacing("\"/docs", with: "\"/\(base)").utf8)
    try json.write(to: work.appending(path: "vercel.json"))
    for name in ["llms.txt", "llms-full.txt"] {
      try files.copyItem(at: root.appending(path: name), to: work.appending(path: name))
    }
    try check()
    try Homepage.stage(from: root, in: work, base: base)
    if prebuilt {
      let vercel = Site(
        directory: root.appending(path: ".vercel/output"), base: "static/\(base)", bundle: true)
      let project = try JSONDecoder().decode(Project.self, from: json)
      try project.config().write(to: work.appending(path: "config.json"))
      try files.createDirectory(
        at: work.appending(path: "static"), withIntermediateDirectories: false)
      for name in ["llms.txt", "llms-full.txt", "index.html", "home"] {
        try files.copyItem(
          at: work.appending(path: name), to: work.appending(path: "static/\(name)"))
      }
      try files.copyItem(at: work.appending(path: "site"), to: work.appending(path: "bundle"))
      try vercel.install(from: work, staged: "bundle")
    }
    try install(from: work, staged: "site")
  }

  private func install(from work: URL, staged: String) throws {
    let files = FileManager.default
    let checksums = try run(["cksum"] + checkedFiles, in: work, quiet: true)
    try checksums.write(to: work.appending(path: "\(staged)/.serena-outputs"))
    try check()
    let site = directory.appending(path: base)
    try files.createDirectory(
      at: site.deletingLastPathComponent(), withIntermediateDirectories: true)
    for (src, dest) in [(staged, base)] + entries.map({ ($0, $0) }) {
      let target = directory.appending(path: dest)
      if kind(target) != nil { try files.removeItem(at: target) }
      try files.moveItem(at: work.appending(path: src), to: target)
    }
  }
}
