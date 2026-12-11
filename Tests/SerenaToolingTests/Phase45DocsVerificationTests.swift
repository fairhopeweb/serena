import SerenaCore
import SerenaI18n
import SerenaInspector
import SerenaLayout
import SerenaRuntime
import SerenaUI
import Testing

@testable import SerenaTooling

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

/// Compile-checked custom `Layout` matching the `LayoutAndStyling.md` cookbook example.
private struct CookbookFlowRowLayout: Layout {
  var spacing: Float = 8

  @AppActor
  func sizeThatFits(
    proposal: ProposedViewSize,
    subviews: LayoutSubviews,
    cache: inout ()
  ) -> SIMD2<Float> {
    let maxWidth = proposal.width ?? .infinity
    var lineWidth: Float = 0
    var lineHeight: Float = 0
    var totalWidth: Float = 0
    var totalHeight: Float = 0

    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
      if lineWidth > 0 && lineWidth + spacing + size.x > maxWidth {
        totalWidth = max(totalWidth, lineWidth)
        totalHeight += lineHeight + spacing
        lineWidth = size.x
        lineHeight = size.y
      } else {
        lineWidth = lineWidth > 0 ? lineWidth + spacing + size.x : size.x
        lineHeight = max(lineHeight, size.y)
      }
    }
    totalWidth = max(totalWidth, lineWidth)
    totalHeight += lineHeight
    return SIMD2(totalWidth, totalHeight)
  }

  @AppActor
  func placeSubviews(
    in bounds: LayoutRect,
    proposal: ProposedViewSize,
    subviews: LayoutSubviews,
    cache: inout ()
  ) {
    var x = bounds.x
    var y = bounds.y
    var lineHeight: Float = 0

    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
      if x > bounds.x && x + size.x > bounds.x + bounds.width {
        x = bounds.x
        y += lineHeight + spacing
        lineHeight = 0
      }
      subview.place(
        at: SIMD2(x, y),
        proposal: ProposedViewSize(width: size.x, height: size.y)
      )
      x += size.x + spacing
      lineHeight = max(lineHeight, size.y)
    }
  }
}

@Suite("Phase 45B: DocC Hosting, Cookbook Guides & Documentation Verification")
struct Phase45DocsVerificationTests {
  private static let expectedCookbookGuides: [String] = [
    "ComingFromSwiftUI",
    "LayoutAndStyling",
    "StateAndConcurrency",
    "AnimationsAndGestures",
    "GraphicsMaterialsAndEffects",
    "TestingAndVerification",
    "AssetsFontsAndSymbols",
    "TroubleshootingAndPerformance",
  ]

  private static let expectedCoreGuides: [String] = [
    "GettingStarted",
    "Architecture",
    "PrimitivesAndLists",
    "TypographyAndSymbols",
    "MetalAndGPUBackends",
    "AgentInspectionAndMCP",
    "PackagingAndDistribution",
  ]

  @Test("vercel.json defines valid DocC SPA rewrites and text/plain llms.txt headers")
  func vercelConfigHasRequiredRewritesAndHeaders() throws {
    let root = Self.repoRootDirectory()
    let raw = try POSIXFileIO.readUTF8(at: PackageFileSystem.joinPath(root, "vercel.json"))
    let json = try JSONValue.parse(raw)
    guard case .object(let obj) = json else {
      Issue.record("vercel.json root must be a JSON object")
      return
    }

    var rewrites: [String: String] = [:]
    if case .array(let items) = obj["rewrites"] {
      for item in items {
        if case .object(let entry) = item,
          case .string(let src) = entry["source"],
          case .string(let dst) = entry["destination"]
        {
          rewrites[src] = dst
        }
      }
    }
    #expect(rewrites["/docs/documentation/:path*"] == "/docs/index.html")
    #expect(rewrites["/docs/tutorials/:path*"] == "/docs/index.html")
    #expect(rewrites["/docs/index"] == "/docs/index.html")

    let headers = Self.parseVercelHeaderMap(obj["headers"])
    for route in ["/llms.txt", "/llms-full.txt"] {
      let contentType = headers[route]?["content-type"] ?? ""
      #expect(contentType.contains("text/plain"))
      #expect(contentType.lowercased().contains("utf-8"))
    }
  }

  @Test(".spi.yml, ci.yml, and docs.yml satisfy structure, non-empty run:, and security checks")
  func spiAndWorkflowConfigsAreValid() throws {
    let root = Self.repoRootDirectory()
    let spiText = try POSIXFileIO.readUTF8(at: PackageFileSystem.joinPath(root, ".spi.yml"))
    #expect(!spiText.contains("\t"))
    #expect(spiText.contains("version: 1"))
    #expect(spiText.contains("documentation_targets:"))
    #expect(spiText.contains("Serena"))
    #expect(spiText.contains("SerenaTooling"))

    for rel in [".github/workflows/ci.yml", ".github/workflows/docs.yml"] {
      let text = try POSIXFileIO.readUTF8(at: PackageFileSystem.joinPath(root, rel))
      #expect(!text.contains("\t"), "Tab found in \(rel)")
      let issues = Self.workflowRunBlockIssues(text)
      #expect(issues.isEmpty, "Workflow run: issues in \(rel): \(issues)")
    }

    let ciWorkflow = try POSIXFileIO.readUTF8(
      at: PackageFileSystem.joinPath(root, ".github/workflows/ci.yml")
    )
    #expect(!ciWorkflow.lowercased().contains("python"))

    let docsWorkflow = try POSIXFileIO.readUTF8(
      at: PackageFileSystem.joinPath(root, ".github/workflows/docs.yml")
    )
    #expect(!docsWorkflow.lowercased().contains("python"))
    #expect(docsWorkflow.contains("Phase45DocsVerificationTests"))
    #expect(docsWorkflow.contains("scripts/build-docs.sh"))
    #expect(docsWorkflow.contains("vercel@41"))
    #expect(docsWorkflow.contains("vercel deploy --prebuilt"))

    let buildScript = try POSIXFileIO.readUTF8(
      at: PackageFileSystem.joinPath(root, "scripts/build-docs.sh")
    )
    #expect(buildScript.contains("transform-for-static-hosting"))
    #expect(buildScript.contains("--hosting-base-path"))
    #expect(buildScript.contains("llms.txt"))
    #expect(buildScript.contains("llms-full.txt"))

    let brokenYAML = """
      name: Broken
      on: push
      jobs:
        j:
          runs-on: ubuntu-latest
          steps:
            - name: Empty block
              run: |
                # comment only
            - name: Empty inline
              run:
            - name: Unsafe interpolation
              run: echo ${{ inputs.tag }}
      """
    #expect(Self.workflowRunBlockIssues(brokenYAML).count == 3)
  }

  @Test("All 16 DocC catalog files exist, resolve <doc:...> links, and are curated in Serena.md")
  func doccCatalogLinksAndTopicsAreComplete() throws {
    let root = Self.repoRootDirectory()
    let doccDir = PackageFileSystem.joinPath(root, "Sources/Serena/Serena.docc")
    let entries = try PackageFileSystem.contentsOfDirectory(at: doccDir)
    let mdNames = Set(
      entries.filter { $0.hasSuffix(".md") }.map { String($0.dropLast(3)) }
    )

    #expect(mdNames.contains("Serena"))
    for guide in Self.expectedCoreGuides + Self.expectedCookbookGuides {
      #expect(mdNames.contains(guide), "Missing expected DocC guide '\(guide).md'")
    }
    #expect(mdNames.count >= 16)

    for name in mdNames.sorted() {
      let filePath = PackageFileSystem.joinPath(doccDir, "\(name).md")
      let content = try POSIXFileIO.readUTF8(at: filePath)
      for target in Self.extractDocLinks(from: content) {
        #expect(
          mdNames.contains(target),
          "Unresolved <doc:\(target)> link in Sources/Serena/Serena.docc/\(name).md"
        )
      }
    }

    let rootDoc = try POSIXFileIO.readUTF8(at: PackageFileSystem.joinPath(doccDir, "Serena.md"))
    guard let topicsRange = rootDoc.firstRange(of: "## Topics") else {
      Issue.record("Serena.md is missing '## Topics'")
      return
    }
    let curated = Set(Self.extractDocLinks(from: String(rootDoc[topicsRange.lowerBound...])))
    for guide in mdNames where guide != "Serena" {
      #expect(curated.contains(guide), "Guide '\(guide).md' is not listed in Serena.md ## Topics")
    }
  }

  @Test("Zero stale pins, no invented API names, Lucide ISC attribution, and 12 PackageFormats")
  func consumerDocsPassContentAndAttributionInvariants() throws {
    let root = Self.repoRootDirectory()
    let doccDir = PackageFileSystem.joinPath(root, "Sources/Serena/Serena.docc")
    let doccFiles = try PackageFileSystem.contentsOfDirectory(at: doccDir)
      .filter { $0.hasSuffix(".md") }
      .map { PackageFileSystem.joinPath(doccDir, $0) }
    let readmePath = PackageFileSystem.joinPath(root, "README.md")

    let pinCheckedFiles =
      doccFiles + [
        PackageFileSystem.joinPath(root, "docs/building-and-packaging.md"),
        readmePath,
        PackageFileSystem.joinPath(root, "llms.txt"),
        PackageFileSystem.joinPath(root, "llms-full.txt"),
      ]
    for path in pinCheckedFiles where PackageFileSystem.isRegularFile(at: path) {
      let text = try POSIXFileIO.readUTF8(at: path)
      #expect(!text.contains("from: \"0.2.0\""), "Stale from: \"0.2.0\" pin in \(path)")
    }

    let forbiddenTokens = ["Size2D", "Point2D", "ReadDirectoryChangesW"]
    for path in doccFiles + [readmePath] where PackageFileSystem.isRegularFile(at: path) {
      let text = try POSIXFileIO.readUTF8(at: path)
      for token in forbiddenTokens {
        #expect(!text.contains(token), "Forbidden token '\(token)' found in \(path)")
      }
    }

    let licenseFile = PackageFileSystem.joinPath(root, "docs/licenses/LUCIDE-LICENSE.txt")
    #expect(PackageFileSystem.isRegularFile(at: licenseFile))

    let packagingRef = try POSIXFileIO.readUTF8(
      at: PackageFileSystem.joinPath(root, "docs/building-and-packaging.md")
    )
    for token in ["Lucide", "1.89.0", "ISC", "docs/licenses/LUCIDE-LICENSE.txt", "serena.json"] {
      #expect(packagingRef.contains(token), "Missing '\(token)' in docs/building-and-packaging.md")
    }
    let packagingDocc = try POSIXFileIO.readUTF8(
      at: PackageFileSystem.joinPath(doccDir, "PackagingAndDistribution.md")
    )
    for format in PackageFormat.allCases {
      #expect(packagingRef.contains(format.rawValue))
      #expect(packagingDocc.contains(format.rawValue))
    }
  }

  @Test("Cookbook API snippets compile and execute against real Serena types")
  @AppActor
  func cookbookAPISnippetsCompileAndExecute() async throws {
    let path = Path { p in
      p.move(to: SIMD2(8, 40))
      p.addQuadCurve(to: SIMD2(92, 12), control: SIMD2(50, 4))
    }
    #expect(!path.isEmpty)

    let catalog = MessageCatalog(
      defaultLocale: .enUS,
      tables: [
        .en: MessageTable(
          plurals: ["items.count": PluralMessage(one: "{count} item", other: "{count} items")]
        ),
        .fr: MessageTable(
          plurals: ["items.count": PluralMessage(one: "{count} element", other: "{count} elements")]
        ),
      ]
    )
    let i18nContext = I18nContext(locale: .fr, catalog: catalog)
    #expect(i18nContext.catalog.pluralMessage(for: "items.count", locale: .fr)?.one != nil)

    let overrides = SlimAppDevOverrides.resolve(
      arguments: ["--theme", "dark", "--size", "1024x640"],
      config: ["SERENA_DEV_TITLE": "Cookbook"]
    )
    #expect(overrides.title == "Cookbook")
    #expect(overrides.colorScheme == .dark)
    #expect(overrides.width == 1024 && overrides.height == 640)

    let bars = LiveBars(levels: [0.5, 0.8, 0.3])
    let session = try await HeadlessSession(width: 320, height: 180, theme: .light) {
      VStack(spacing: 8) {
        CookbookFlowRowLayout(spacing: 6) {
          Text("Tag A")
          Text("Tag B")
        }
        LiveWaveformView(
          bars: bars,
          color: Color.srgb(red: 0.22, green: 0.74, blue: 0.97),
          barCount: 16
        )
        .frame(width: 160, height: 32)
      }
      .i18n(i18nContext)
    }
    _ = try await session.settle()
    let report = try await session.recordTrace(for: .milliseconds(60), fps: 60)
    #expect(report.frameCount >= 1)
  }

  @Test("All relative Markdown links across repository docs resolve on disk")
  func markdownRelativeLinksAcrossRepositoryAreValid() throws {
    let root = Self.repoRootDirectory()
    var files = ["README.md", "CHANGELOG.md", "PLAN.md", "llms.txt", "llms-full.txt"]
      .map { PackageFileSystem.joinPath(root, $0) }
      .filter { PackageFileSystem.isRegularFile(at: $0) }
    for dir in ["docs", "research", "Sources/Serena/Serena.docc", ".agents/skills/serena"] {
      let fullDir = PackageFileSystem.joinPath(root, dir)
      if PackageFileSystem.isDirectory(at: fullDir) {
        files.append(contentsOf: Self.collectMarkdownFiles(in: fullDir))
      }
    }
    #expect(files.count >= 40)

    var broken: [String] = []
    for filePath in files.sorted() {
      let content = try POSIXFileIO.readUTF8(at: filePath)
      let parentURL = URL(fileURLWithPath: filePath).deletingLastPathComponent()
      for rawTarget in Self.extractRelativeMarkdownLinks(from: content) {
        let resolved = URL(fileURLWithPath: rawTarget, relativeTo: parentURL).standardizedFileURL
          .path
        if !FileManager.default.fileExists(atPath: resolved) {
          broken.append("\(filePath): \(rawTarget)")
        }
      }
    }
    #expect(broken.isEmpty, "Broken relative Markdown links: \(broken)")

    let sample =
      "See [missing](does-not-exist.md), [web](https://example.com), `[code](ignored.md)`"
    #expect(Self.extractRelativeMarkdownLinks(from: sample) == ["does-not-exist.md"])
  }
}

extension Phase45DocsVerificationTests {
  private static func repoRootDirectory(filePath: StaticString = #filePath) -> String {
    URL(fileURLWithPath: "\(filePath)")
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .standardizedFileURL.path
  }

  private static func parseVercelHeaderMap(_ value: JSONValue?) -> [String: [String: String]] {
    var result: [String: [String: String]] = [:]
    guard case .array(let blocks) = value else { return result }
    for block in blocks {
      guard case .object(let dict) = block,
        case .string(let source) = dict["source"],
        case .array(let entries) = dict["headers"]
      else { continue }
      var kv: [String: String] = [:]
      for entry in entries {
        if case .object(let h) = entry,
          case .string(let key) = h["key"],
          case .string(let val) = h["value"]
        {
          kv[key.lowercased()] = val
        }
      }
      result[source] = kv
    }
    return result
  }

  private static func extractDocLinks(from markdown: String) -> [String] {
    var results: [String] = []
    var inFence = false
    for rawLine in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
      let line = String(rawLine)
      let trimmed = line.trimmingASCIIWhitespace()
      if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
        inFence.toggle()
        continue
      }
      if inFence { continue }
      let chars = Array(line)
      var idx = 0
      var inInlineCode = false
      while idx < chars.count {
        if chars[idx] == "`" {
          inInlineCode.toggle()
          idx += 1
          continue
        }
        if !inInlineCode && idx + 5 < chars.count && chars[idx] == "<"
          && String(chars[idx..<(idx + 5)]) == "<doc:"
        {
          var end = idx + 5
          while end < chars.count && chars[end] != ">" { end += 1 }
          if end < chars.count && end > idx + 5 {
            results.append(String(chars[(idx + 5)..<end]))
          }
          idx = end + 1
        } else {
          idx += 1
        }
      }
    }
    return results
  }

  private static func workflowRunBlockIssues(_ yaml: String) -> [String] {
    var issues: [String] = []
    var inRun = false
    var runIndent = 0
    var runStartLine = 0
    var runHasContent = false

    func finalizeRun() {
      if inRun && !runHasContent { issues.append("empty run: at line \(runStartLine)") }
    }

    for (offset, rawLine) in yaml.split(separator: "\n", omittingEmptySubsequences: false)
      .enumerated()
    {
      let line = String(rawLine)
      let trimmed = line.drop(while: { $0 == " " })
      let indent = line.count - trimmed.count
      if inRun {
        if !trimmed.isEmpty && indent <= runIndent {
          finalizeRun()
          inRun = false
        } else {
          if !trimmed.isEmpty && !trimmed.hasPrefix("#") { runHasContent = true }
          if line.contains("${{ inputs.") || line.contains("${{ needs.") {
            issues.append("unsafe expression at line \(offset + 1)")
          }
          continue
        }
      }
      let stripped = trimmed.hasPrefix("- ") ? trimmed.dropFirst(2) : trimmed
      if stripped.hasPrefix("run:") {
        let rhs = String(stripped.dropFirst(4)).trimmingASCIIWhitespace()
        if ["|", "|-", "|+", ">", ">-", ">+"].contains(rhs) {
          inRun = true
          runIndent = indent
          runStartLine = offset + 1
          runHasContent = false
        } else if rhs.isEmpty || rhs == "\"\"" || rhs == "''" || rhs.hasPrefix("#") {
          issues.append("empty run: at line \(offset + 1)")
        } else if rhs.contains("${{ inputs.") || rhs.contains("${{ needs.") {
          issues.append("unsafe expression at line \(offset + 1)")
        }
      }
    }
    finalizeRun()
    return issues
  }

  private static func collectMarkdownFiles(in directory: String) -> [String] {
    var collected: [String] = []
    guard let entries = try? PackageFileSystem.contentsOfDirectory(at: directory) else {
      return collected
    }
    for entry in entries.sorted() {
      let child = PackageFileSystem.joinPath(directory, entry)
      if PackageFileSystem.isDirectory(at: child) {
        collected.append(contentsOf: collectMarkdownFiles(in: child))
      } else if entry.hasSuffix(".md") {
        collected.append(child)
      }
    }
    return collected
  }

  private static func extractRelativeMarkdownLinks(from markdown: String) -> [String] {
    var results: [String] = []
    var inFence = false
    for rawLine in markdown.split(separator: "\n", omittingEmptySubsequences: false) {
      let line = String(rawLine)
      let trimmed = line.trimmingASCIIWhitespace()
      if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
        inFence.toggle()
        continue
      }
      if inFence { continue }
      let chars = Array(line)
      var idx = 0
      var inCode = false
      while idx < chars.count {
        if chars[idx] == "`" {
          inCode.toggle()
          idx += 1
          continue
        }
        if !inCode && chars[idx] == "]" && idx + 1 < chars.count && chars[idx + 1] == "(" {
          var end = idx + 2
          while end < chars.count && chars[end] != ")" { end += 1 }
          if end < chars.count {
            let raw = String(chars[(idx + 2)..<end]).trimmingASCIIWhitespace()
            let clean = raw.split(separator: " ", maxSplits: 1).first.map(String.init) ?? raw
            let pathOnly = clean.split(separator: "#", maxSplits: 1).first.map(String.init) ?? ""
            if !pathOnly.isEmpty && !pathOnly.hasPrefix("http://")
              && !pathOnly.hasPrefix("https://") && !pathOnly.hasPrefix("mailto:")
              && !pathOnly.hasPrefix("doc:") && !pathOnly.hasPrefix("serena://")
              && !pathOnly.hasPrefix("/")
            {
              results.append(pathOnly)
            }
          }
          idx = end + 1
        } else {
          idx += 1
        }
      }
    }
    return results
  }
}
