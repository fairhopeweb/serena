#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

/// Stage only the named artwork and example captures used by the homepage.
enum Homepage {
  static let artwork = ["style.css", "mark.svg", "ribbon.svg", "social.png"]
  static let captures = [
    "press-overprint.png", "trail-ridge.png", "beat-groove.png", "mail-mimestream.png",
    "voice-hud-hex.png", "launcher-raycast.png", "workspace-agent.png", "showcase-primitives.png",
  ]
  static let assets = artwork + captures

  static func stage(from root: URL, in work: URL, base: String) throws {
    let docs = root.appending(path: "docs")
    let source = docs.appending(path: "home")
    let images = docs.appending(path: "assets")
    let index = source.appending(path: "index.html")
    guard [docs, source, images].allSatisfy({ kind($0) == .typeDirectory }),
      kind(index) == .typeRegular
    else { throw Failure("Expected docs/home/index.html and regular homepage source directories") }

    let template = try String(contentsOf: index, encoding: .utf8)
    let repo = root.resolvingSymlinksInPath().path
    let revision = try run(
      ["git", "-c", "safe.directory=\(repo)", "rev-parse", "--verify", "HEAD"], in: root,
      quiet: true)
    let sha = String(decoding: revision, as: UTF8.self).prefix(while: { !$0.isNewline })
    guard sha.wholeMatch(of: /[0-9a-f]{40}/) != nil, template.contains("{{REVISION}}") else {
      throw Failure("Expected revision-pinned homepage links and a Git checkout")
    }
    try checkGuides(in: template, archive: work.appending(path: "site"))
    let html = template.replacing("{{DOCS_BASE}}", with: "/\(base)")
      .replacing("{{REVISION}}", with: sha)
    try Data(html.utf8).write(to: work.appending(path: "index.html"))

    let output = work.appending(path: "home")
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
    for name in assets {
      let item = (artwork.contains(name) ? source : images).appending(path: name)
      guard kind(item) == .typeRegular else { throw Failure("Invalid homepage file: \(item.path)") }
      try FileManager.default.copyItem(at: item, to: output.appending(path: name))
    }
  }

  // DocC's fallback route can return a successful HTTP status for a nonexistent article.
  static func checkGuides(in template: String, archive: URL) throws {
    let links = template.matches(of: #/\{\{DOCS_BASE\}\}([^"']*)["']/#)
    guard !links.isEmpty, links.count == template.ranges(of: "{{DOCS_BASE}}").count else {
      throw Failure("Expected homepage links using {{DOCS_BASE}}")
    }
    for link in links {
      let path = link.output.1.prefix { $0 != "#" }
      if path.isEmpty || path == "/" {
        guard kind(archive.appending(path: "index.html")) == .typeRegular else {
          throw Failure("Missing DocC landing page")
        }
        continue
      }
      let pattern = #//(documentation(?:/[a-zA-Z0-9_-]+)+)/?/#
      guard let match = path.wholeMatch(of: pattern) else {
        throw Failure("Invalid homepage guide URL: \(path)")
      }
      let article = match.output.1
      guard kind(archive.appending(path: "\(article)/index.html")) == .typeRegular,
        kind(archive.appending(path: "data/\(article).json")) == .typeRegular
      else { throw Failure("Missing generated homepage guide: \(path)") }
    }
  }
}
