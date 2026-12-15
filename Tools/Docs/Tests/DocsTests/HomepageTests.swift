import Testing

@testable import Docs

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

extension DocsTests {
  private var revision: String { String(repeating: "ab", count: 20) }

  func homepageFixture() throws {
    // Only a detached HEAD is needed to resolve links. Never use the checkout running the tests.
    try write(revision + "\n", ".git/HEAD")
    for dir in [".git/objects", ".git/refs"] {
      try files.createDirectory(at: root.appending(path: dir), withIntermediateDirectories: true)
    }
    try write(
      """
      <a href="{{DOCS_BASE}}/documentation/serena/">Docs</a>
      <a href="https://github.com/vercel-labs/serena/blob/{{REVISION}}/LICENSE">License</a>
      """, "docs/home/index.html")
    for file in Homepage.artwork { try write(file, "docs/home/\(file)") }
    for file in Homepage.captures { try write(file, "docs/assets/\(file)") }
    try write("unpublished", "docs/home/unrelated.html")
    try write("unpublished", "docs/assets/other.png")
  }

  func checkHomepage() throws {
    let site = root.appending(path: "site")
    let bundle = root.appending(path: ".vercel/output/static")
    let expected = Set([
      "style.css", "ribbon.svg", "mark.svg", "social.png", "press-overprint.png",
      "trail-ridge.png", "beat-groove.png", "mail-mimestream.png", "voice-hud-hex.png",
      "launcher-raycast.png", "workspace-agent.png", "showcase-primitives.png",
    ])
    for output in [site, bundle] {
      let assets = output.appending(path: "home")
      let names = try files.contentsOfDirectory(atPath: assets.path)
      #expect(Set(names) == expected)
      for file in expected {
        let bytes = try Data(contentsOf: assets.appending(path: file))
        #expect(bytes == Data(file.utf8))
      }
      let html = try String(contentsOf: output.appending(path: "index.html"), encoding: .utf8)
      #expect(html.contains(#"href="/api/v1.0/documentation/serena/""#))
      #expect(html.contains("/blob/\(revision)/LICENSE"))
      #expect(!html.contains("{{"))
    }
  }

  func checkDocumentationEntry() throws {
    let path = "api/v1.0/index.html"
    let entry = try String(contentsOf: root.appending(path: "site/\(path)"), encoding: .utf8)
    let prebuilt = try String(
      contentsOf: root.appending(path: ".vercel/output/static/\(path)"), encoding: .utf8)
    #expect(entry == prebuilt)
    #expect(entry.contains(#"var baseUrl = "/api/v1.0/""#))
    #expect(entry.contains(#"src="/api/v1.0/js/"#))
    #expect(entry.contains(#"href="/api/v1.0/css/"#))
    #expect(!entry.contains(#"src="/js/"#))
    #expect(!entry.contains(#"href="/css/"#))

    // Only the first script is ours. The remainder should match DocC's package
    // shell, including its original metadata and content-hashed assets.
    let start = try #require(entry.firstRange(of: "<script>"))
    let end = try #require(entry.firstRange(of: "</script>"))
    let landing = start.lowerBound..<end.upperBound
    #expect(entry[landing].contains(#"const root = "/api/v1.0""#))
    #expect(entry[landing].contains(#""/documentation/serena/" + location.search + location.hash"#))
    #expect(entry[landing].contains("history.replaceState"))
    let shell = try String(
      contentsOf: root.appending(path: "site/api/v1.0/documentation/index.html"), encoding: .utf8)
    var original = entry
    original.removeSubrange(landing)
    #expect(original == shell)
  }

  @Test func rejectsIncompleteDocCEntry() throws {
    defer { try? files.removeItem(at: root) }
    let docs = try Docs(root: root, arguments: [])
    try write("original", "index.html")
    try write("guide", "documentation/serena/index.html")
    try write("{}", "data/documentation/serena.json")
    #expect(throws: Failure.self) { try docs.prepareEntry(in: root) }
    let shell = #"<script src="/js/app.js"></script><link href="/css/app.css">"#
    try write(shell, "documentation/index.html")
    #expect(throws: Failure.self) { try docs.prepareEntry(in: root) }
    let entry = try String(contentsOf: root.appending(path: "index.html"), encoding: .utf8)
    #expect(entry == "original")
  }

  @Test func rejectsMissingGuideAndFallbackHTML() throws {
    defer { try? files.removeItem(at: root) }
    let archive = root.appending(path: "work/site")
    let html = #"<a href="{{DOCS_BASE}}/documentation/serena/gettingstarted/">Go</a>"#
    let landing = #"<a href="{{DOCS_BASE}}/">Documentation</a>"#
    #expect(throws: Failure.self) { try Homepage.checkGuides(in: landing, archive: archive) }
    try write("landing", "work/site/index.html")
    try Homepage.checkGuides(in: landing, archive: archive)
    #expect(throws: Failure.self) { try Homepage.checkGuides(in: html, archive: archive) }
    try write("article", "work/site/documentation/serena/gettingstarted/index.html")
    #expect(throws: Failure.self) { try Homepage.checkGuides(in: html, archive: archive) }
    try write("{}", "work/site/data/documentation/serena/gettingstarted.json")
    try Homepage.checkGuides(in: html, archive: archive)
    let escaped = html.replacing("gettingstarted", with: "../serena/gettingstarted")
    #expect(throws: Failure.self) { try Homepage.checkGuides(in: escaped, archive: archive) }
  }

  @Test(arguments: [
    "docs/home/index.html", "docs/home/style.css", "docs/home", "docs/assets",
    "docs/assets/trail-ridge.png",
  ])
  func refusesLinkedHomepageSources(_ file: String) throws {
    defer { try? files.removeItem(at: root) }
    try homepageFixture()
    try write("{}", "work/site/data/documentation/serena.json")
    try write("guide", "work/site/documentation/serena/index.html")
    let link = root.appending(path: file)
    let destination = root.appending(path: "outside")
    try files.moveItem(at: link, to: destination)
    try files.createSymbolicLink(at: link, withDestinationURL: destination)
    let work = root.appending(path: "work")
    #expect(throws: Failure.self) { try Homepage.stage(from: root, in: work, base: "docs") }
  }

  @Test(arguments: ["index.html", "home/style.css", "home/unrelated.png"])
  func homepageOwnership(_ path: String) throws {
    defer { try? files.removeItem(at: root) }
    try homepageFixture()
    try write("brief", "llms.txt")
    try write("full", "llms-full.txt")
    try write(#"{"headers":[],"rewrites":[]}"#, "vercel.json")
    let site = Site(directory: root.appending(path: "out"), base: "docs")
    let bundle = Site(
      directory: root.appending(path: ".vercel/output"), base: "static/docs", bundle: true)
    try write("{}", "work/site/linkable-entities.json")
    try write("{}", "work/site/data/documentation/serena.json")
    try write("guide", "work/site/documentation/serena/index.html")
    let work = root.appending(path: "work")
    try site.publish(from: work, root: root, prebuilt: true)
    try site.check()
    try bundle.check()
    for prefix in ["out", ".vercel/output/static"] {
      try write("user-owned", "\(prefix)/\(path)")
    }
    #expect(throws: Failure.self) { try site.check() }
    #expect(throws: Failure.self) { try bundle.check() }
  }

  @Test(arguments: [true, false])
  func docCOnlyOutputRequiresPristineHomepagePaths(_ bundle: Bool) throws {
    defer { try? files.removeItem(at: root) }
    let base = bundle ? "static/docs" : "docs"
    let site = Site(directory: root, base: base, bundle: bundle)
    let names =
      bundle
      ? ["static/llms.txt", "static/llms-full.txt", "config.json"]
      : ["llms.txt", "llms-full.txt", "vercel.json"]
    for name in names { try write(name, name) }
    try write("entity", "\(base)/linkable-entities.json")
    let checksum = try run(["cksum"] + names, in: root, quiet: true)
    try checksum.write(to: root.appending(path: "\(base)/.serena-outputs"))
    try site.check()
    let prefix = bundle ? "static/" : ""
    try write("user-owned", prefix + "index.html")
    #expect(throws: Failure.self) { try site.check() }
    try files.removeItem(at: root.appending(path: prefix + "index.html"))
    try write("user-owned", prefix + "home/image.png")
    #expect(throws: Failure.self) { try site.check() }
  }
}
