import SerenaAppTooling
import SerenaCore
import SerenaInspector
import SerenaUI
import Testing

@testable import SerenaCLIKit

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

@Suite("5-Archetype Scaffolder, llms.txt & Coding-Agent Skill Assets")
struct ScaffolderAndAgentAssetsTests {
  private static let expectedMCPTools: [String] = [
    "serena_ping", "serena_tree_dump", "serena_capture_png", "serena_action_invoke",
    "serena_input_dispatch", "serena_knob_list", "serena_knob_set", "serena_layout_explain",
    "serena_pick_pixel", "serena_perf_metrics", "serena_motion_inspect", "serena_trace_export",
    "serena_a11y_audit", "serena_pixel_diff", "serena_layout_overlay", "serena_capture_strip",
    "serena_tokens_patch", "serena_theme_set", "serena_window_resize", "serena_scene_list",
    "serena_scene_switch", "serena_dev_status", "serena_dev_logs",
  ]

  @Test("InitOptions parses all 5 archetypes and --slim flag")
  func parsesAllTemplatesAndSlimFlag() throws {
    #expect(InitTemplate.allCases.count == 5)
    let rawNames = InitTemplate.allCases.map(\.rawValue)
    #expect(rawNames == ["counter", "workspace", "settings", "three-pane", "spotlight-hud"])

    for template in InitTemplate.allCases {
      let defaultOpts = try InitOptions.parse(["DemoApp", "--template", template.rawValue])
      #expect(defaultOpts.template == template)
      #expect(!defaultOpts.slim)

      let slimOpts = try InitOptions.parse([
        "--name", "SlimApp",
        "--template", template.rawValue,
        "--slim",
      ])
      #expect(slimOpts.name == "SlimApp")
      #expect(slimOpts.template == template)
      #expect(slimOpts.slim)
    }

    #expect(throws: PackageError.self) {
      _ = try InitOptions.parse(["BadApp", "--template", "nonexistent"])
    }
    for colliding in [
      "SerenaTesting", "serenatesting", "SerenaAppTooling", "serenaapptooling",
      "SerenaRender", "serenarender", "Testing", "testing",
    ] {
      #expect(throws: PackageError.self) {
        try InitOptions.validatePackageName(colliding)
      }
    }
  }

  @Test(
    "Blocker 7: default branch: main Package.swift has no trailing comma and passes strict lint"
  )
  func defaultMainBranchScaffoldPassesStrictFormatLint() async throws {
    let root = try Self.makeTempDir(prefix: "p43b-lint")
    defer { try? PackageFileSystem.removeItemIfExists(at: root) }

    for (name, slim) in [("DefaultMainApp", false), ("SlimMainApp", true)] {
      let dir = PackageFileSystem.joinPath(root, name)
      _ = try ProjectScaffolder.scaffold(
        InitOptions(name: name, outputDirectory: dir, template: .counter, slim: slim)
      )
      let manifest = try POSIXFileIO.readUTF8(at: PackageFileSystem.joinPath(dir, "Package.swift"))
      #expect(
        manifest.contains(
          ".package(url: \"https://github.com/vercel-labs/serena.git\", branch: \"main\")"
        )
      )
      #expect(!manifest.contains("branch: \"main\"),"))

      let readme = try POSIXFileIO.readUTF8(at: PackageFileSystem.joinPath(dir, "README.md"))
      let plugin = "swift package --allow-writing-to-package-directory serena"
      #expect(readme.contains(plugin + " dev") == !slim)
      #expect(readme.contains(plugin + "\n"))

      if await PackageCommandRunner.isAvailable("swift") {
        let output = try await PackageCommandRunner.run(
          "swift",
          arguments: [
            "format", "lint", "--strict", "--recursive", "Sources", "Tests", "Package.swift",
          ],
          workingDirectory: dir
        )
        #expect(output.succeeded)
      }
    }
  }

  @Test("All 5 templates and --slim generate valid manifests, .mcp.json, .swift-format, and tests")
  func scaffoldsCompleteAgentReadyProjects() throws {
    let root = try Self.makeTempDir(prefix: "p43b-scaffold")
    defer { try? PackageFileSystem.removeItemIfExists(at: root) }

    for template in InitTemplate.allCases {
      try Self.verifyScaffold(in: root, template: template, slim: false)
      try Self.verifyScaffold(in: root, template: template, slim: true)
    }
  }

  @Test("Every Image(systemName:) and symbol icon across all 5 templates resolves in starter pack")
  func everyTemplateSymbolResolvesInStarterPack() throws {
    let root = try Self.makeTempDir(prefix: "p43b-symbols")
    defer { try? PackageFileSystem.removeItemIfExists(at: root) }

    for template in InitTemplate.allCases {
      let name = Self.projectName(for: template, slim: false)
      let dir = PackageFileSystem.joinPath(root, name)
      _ = try ProjectScaffolder.scaffold(
        InitOptions(name: name, outputDirectory: dir, template: template)
      )
      let appSource = try POSIXFileIO.readUTF8(
        at: PackageFileSystem.joinPath(dir, "Sources/\(name)/\(name)App.swift")
      )
      let symbols = Self.extractSymbolNames(from: appSource)
      #expect(!symbols.isEmpty, "Expected symbol icons in template \(template.rawValue)")
      for symbolName in symbols {
        let resolved = SerenaStarterSymbolPack.shared.symbol(named: symbolName)
        #expect(
          resolved != nil,
          "Unresolved starter symbol '\(symbolName)' in template \(template.rawValue)"
        )
      }
    }
  }

  @Test("Repo-root llms.txt, llms-full.txt, and SKILL.md assets are valid with zero broken links")
  func agentDiscoveryAssetsAndRelativeLinksAreValid() throws {
    let repoRoot = Self.repoRootDirectory()

    let llmsPath = PackageFileSystem.joinPath(repoRoot, "llms.txt")
    let llmsFullPath = PackageFileSystem.joinPath(repoRoot, "llms-full.txt")
    let skillPath = PackageFileSystem.joinPath(repoRoot, ".agents/skills/serena/SKILL.md")
    let deltasPath = PackageFileSystem.joinPath(
      repoRoot,
      ".agents/skills/serena/references/swiftui-deltas.md"
    )
    let mcpLoopPath = PackageFileSystem.joinPath(
      repoRoot,
      ".agents/skills/serena/references/mcp-visual-loop.md"
    )

    let llms = try POSIXFileIO.readUTF8(at: llmsPath)
    let llmsFull = try POSIXFileIO.readUTF8(at: llmsFullPath)
    let skill = try POSIXFileIO.readUTF8(at: skillPath)
    let deltas = try POSIXFileIO.readUTF8(at: deltasPath)
    let mcpLoop = try POSIXFileIO.readUTF8(at: mcpLoopPath)

    #expect(llms.split(separator: "\n", omittingEmptySubsequences: false).count < 120)
    #expect(llmsFull.split(separator: "\n", omittingEmptySubsequences: false).count < 600)

    for module in [
      "SerenaI18n", "SerenaMermaid", "SerenaAppTooling", "SerenaTesting", "SerenaRender",
    ] {
      #expect(llms.contains(module))
      #expect(llmsFull.contains(module))
    }
    let subcommands = [
      "serena init",
      "serena dev",
      "serena mcp",
      "serena package",
      "serena version",
    ]
    for subcommand in subcommands {
      #expect(llms.contains(subcommand))
    }
    for tool in Self.expectedMCPTools {
      #expect(llms.contains(tool), "llms.txt missing MCP tool \(tool)")
      #expect(llmsFull.contains(tool), "llms-full.txt missing MCP tool \(tool)")
      #expect(mcpLoop.contains(tool), "mcp-visual-loop.md missing MCP tool \(tool)")
    }

    #expect(Self.hasValidSkillFrontmatter(skill))
    #expect(deltas.contains("@AppActor"))
    #expect(deltas.contains("StylePatch"))
    #expect(deltas.contains("FontResolutionPolicy"))
    #expect(deltas.contains("AsyncImageLoader"))
    #expect(deltas.contains("ResourceBundleRef"))
    #expect(deltas.contains("OverlayPanel"))
    #expect(deltas.contains("MenuBarExtra"))
    #expect(mcpLoop.contains(".serena/dev-session.json"))
    #expect(mcpLoop.contains("type: \"image\""))

    for filePath in [llmsPath, llmsFullPath, skillPath, deltasPath, mcpLoopPath] {
      let markdown = try POSIXFileIO.readUTF8(at: filePath)
      let links = Self.extractRelativeMarkdownLinks(from: markdown)
      let parentDir = PackageFileSystem.parentDirectory(of: filePath)
      for link in links {
        let resolved = URL(fileURLWithPath: link, relativeTo: URL(fileURLWithPath: parentDir))
          .standardizedFileURL.path
        #expect(
          PackageFileSystem.fileExists(at: resolved),
          "Broken relative Markdown link '\(link)' in \(filePath) (resolved: \(resolved))"
        )
      }
    }
  }

  #if !os(Windows)
    @Test(
      "Every template passes swift test against this checkout with and without tooling",
      .enabled(
        if: SerenaConfiguration.trimmedString(forKey: "serena.run.scaffold.e2e") == "1"
      )
    )
    func gatedE2EScaffoldCompilesAndPassesSwiftTest() async throws {
      let root = try Self.makeTempDir(prefix: "p43b-e2e")
      defer { try? PackageFileSystem.removeItemIfExists(at: root) }

      let repoRoot = Self.repoRootDirectory()
      let scratchDir = PackageFileSystem.joinPath(root, "scratch")
      // Keep one package path and lockfile so SwiftPM can reuse dependency builds.
      for slim in [false, true] {
        for template in InitTemplate.allCases {
          try ProjectScaffolder.scaffold(
            InitOptions(
              name: "SmokeApp", outputDirectory: root, template: template, serenaPath: repoRoot,
              slim: slim, overwrite: true
            )
          )
          let output = try await PackageCommandRunner.runAllowingFailure(
            "swift",
            arguments: ["test", "--scratch-path", scratchDir, "-j", "1"],
            workingDirectory: root
          )
          #expect(
            output.succeeded,
            "\(template.rawValue) slim=\(slim): \(output.stderr.suffix(4000)) \(output.stdout)"
          )
        }
      }
    }
  #endif
}

// MARK: - Verification & Parsing Helpers

extension ScaffolderAndAgentAssetsTests {
  private static func verifyScaffold(
    in root: String,
    template: InitTemplate,
    slim: Bool
  ) throws {
    let name = Self.projectName(for: template, slim: slim)
    let dir = PackageFileSystem.joinPath(root, name)
    let result = try ProjectScaffolder.scaffold(
      InitOptions(name: name, outputDirectory: dir, template: template, slim: slim)
    )
    #expect(result.writtenFiles.count == 11)

    let expectedRelPaths = [
      "Package.swift",
      ".swift-version",
      ".swift-format",
      ".gitignore",
      "serena.json",
      "tokens.json",
      "AGENTS.md",
      ".mcp.json",
      "Sources/\(name)/\(name)App.swift",
      "Tests/\(name)Tests/\(name)Tests.swift",
      "README.md",
    ]
    for rel in expectedRelPaths {
      let full = PackageFileSystem.joinPath(dir, rel)
      #expect(POSIXFileIO.fileExists(at: full), "Missing \(rel) for \(name)")
    }
    let mainPath = PackageFileSystem.joinPath(dir, "Sources/\(name)/main.swift")
    #expect(!POSIXFileIO.fileExists(at: mainPath))

    try Self.verifyManifestAndConfigFiles(in: dir, name: name, template: template)
    try Self.verifyPackageAndAppSources(in: dir, name: name, template: template, slim: slim)
    for file in ["AGENTS.md", "README.md"] {
      let guide = try POSIXFileIO.readUTF8(at: PackageFileSystem.joinPath(dir, file))
      #expect(guide.contains("Swift 6.4.4+"))
      for marker in ["swift test", "serena package", "SerenaTesting", "SerenaRender"] {
        #expect(guide.contains(marker))
      }
      #expect(guide.contains("serena dev") == !slim)
      #expect(guide.contains("serena mcp") == !slim)
      if file == "AGENTS.md" { #expect(guide.contains("@AppActor")) }
    }
  }

  private static func verifyManifestAndConfigFiles(
    in dir: String,
    name: String,
    template: InitTemplate
  ) throws {
    let manifestText = try POSIXFileIO.readUTF8(at: PackageFileSystem.joinPath(dir, "serena.json"))
    let manifest = try SerenaAppManifest.parse(manifestText)
    #expect(manifest.name == name)
    #expect(manifest.product == name)
    #expect(manifest.bundleId == "com.example.\(name.lowercased())")
    #expect(manifest.lsUIElement == (template == .spotlightHUD))

    let tokensText = try POSIXFileIO.readUTF8(at: PackageFileSystem.joinPath(dir, "tokens.json"))
    let patch = try TokenPatch.parse(tokensText)
    #expect(patch.colorScheme == .dark)

    let mcpText = try POSIXFileIO.readUTF8(at: PackageFileSystem.joinPath(dir, ".mcp.json"))
    let mcpJSON = try JSONValue.parse(mcpText)
    let server = mcpJSON.objectValue?["mcpServers"]?.objectValue?["serena"]?.objectValue
    #expect(server?["command"]?.stringValue == "serena")
    let args = server?["args"]?.arrayValue?.compactMap(\.stringValue)
    #expect(args == ["mcp"])

    let formatText = try POSIXFileIO.readUTF8(at: PackageFileSystem.joinPath(dir, ".swift-format"))
    let formatJSON = try JSONValue.parse(formatText)
    #expect(formatJSON.objectValue?["version"]?.intValue == 1)
    #expect(formatJSON.objectValue?["lineLength"]?.intValue == 100)

    let gitignore = try POSIXFileIO.readUTF8(at: PackageFileSystem.joinPath(dir, ".gitignore"))
    for entry in [".build/", ".serena/", "dist/", ".DS_Store"] {
      #expect(gitignore.contains(entry))
    }
  }

  private static func verifyPackageAndAppSources(
    in dir: String,
    name: String,
    template: InitTemplate,
    slim: Bool
  ) throws {
    let pkgSwift = try POSIXFileIO.readUTF8(at: PackageFileSystem.joinPath(dir, "Package.swift"))
    #expect(pkgSwift.hasPrefix("// swift-tools-version: 6.4\n"))
    #expect(pkgSwift.contains(".strictMemorySafety()"))
    #expect(pkgSwift.contains(".treatAllWarnings(as: .error)"))
    #expect(pkgSwift.contains("branch: \"main\""))
    #expect(pkgSwift.contains("name: \"\(name)Tests\""))

    if let testRange = pkgSwift.firstRange(of: ".testTarget(") {
      let execSection = String(pkgSwift[..<testRange.lowerBound])
      let testSection = String(pkgSwift[testRange.lowerBound...])
      #expect(execSection.contains(".product(name: \"Serena\""))
      #expect(execSection.contains(".product(name: \"SerenaAppTooling\"") == !slim)
      #expect(testSection.contains(".product(name: \"Serena\""))
      for dependency in ["SerenaRender", "SerenaTesting"] {
        #expect(testSection.contains(".product(name: \"\(dependency)\""))
        #expect(!execSection.contains(".product(name: \"\(dependency)\""))
      }
    } else {
      Issue.record("Expected .testTarget in Package.swift for \(name)")
    }

    let appSource = try POSIXFileIO.readUTF8(
      at: PackageFileSystem.joinPath(dir, "Sources/\(name)/\(name)App.swift")
    )
    if slim {
      #expect(appSource.contains("struct \(name)App: App"))
      #expect(!appSource.contains("import SerenaAppTooling"))
    } else {
      #expect(appSource.contains("struct \(name)App: ToolingApp"))
      #expect(appSource.contains("import SerenaAppTooling"))
    }

    Self.verifyArchetypeMarkers(in: appSource, template: template)

    let testSource = try POSIXFileIO.readUTF8(
      at: PackageFileSystem.joinPath(dir, "Tests/\(name)Tests/\(name)Tests.swift")
    )
    let testMarkers = [
      "import SerenaRender", "import SerenaTesting", "import Testing",
      "HeadlessSession",
      "snapPNG()",
      "PixelDiff.compare",
      "treeJSON",
    ]
    for marker in testMarkers {
      #expect(testSource.contains(marker))
    }
  }

  private static func verifyArchetypeMarkers(in source: String, template: InitTemplate) {
    let requiredMarkers: [String]
    switch template {
    case .counter:
      requiredMarkers = ["Slider(", "Toggle(", "ProgressView(", "Button("]
    case .workspace:
      requiredMarkers = [
        "NavigationSplitView(", "List(", "workspace-source-preview", "theme.typography.mono",
      ]
    case .settings:
      requiredMarkers = [
        "NavigationSplitView(", ".listStyle(.sidebar)", "Form {", ".formStyle(.grouped)",
        "Toggle(", "Slider(", "Picker(", "LabeledContent(",
      ]
    case .threePane:
      requiredMarkers = [
        "NavigationSplitView(", ".searchable(", "List(", "selection:", "detailPane()",
      ]
    case .spotlightHUD:
      requiredMarkers = [
        "OverlayPanel(", "MenuBarExtra(", ".daemonMode(true)", "GlobalShortcutCenter",
        ".glassEffect(",
      ]
    }
    for marker in requiredMarkers {
      #expect(source.contains(marker), "Missing '\(marker)' in \(template.rawValue) archetype")
    }
  }

  private static func projectName(for template: InitTemplate, slim: Bool) -> String {
    let base: String
    switch template {
    case .counter: base = "SampleCounter"
    case .workspace: base = "SampleWorkspace"
    case .settings: base = "SampleSettings"
    case .threePane: base = "SampleThreePane"
    case .spotlightHUD: base = "SampleSpotlightHUD"
    }
    return slim ? "\(base)Slim" : base
  }

  private static func makeTempDir(prefix: String) throws -> String {
    let pid = CoreAtomicFileIO.currentProcessID()
    let token = UInt32.random(in: 100_000...999_999)
    let dir = PackageFileSystem.joinPath(
      POSIXFileIO.temporaryDirectory,
      "\(prefix)-\(pid)-\(token)"
    )
    try PackageFileSystem.createDirectory(at: dir)
    return dir
  }

  private static func repoRootDirectory(filePath: StaticString = #filePath) -> String {
    URL(fileURLWithPath: "\(filePath)")
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .standardizedFileURL.path
  }

  private static func hasValidSkillFrontmatter(_ content: String) -> Bool {
    let lines = content.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    guard lines.first == "---" else { return false }
    guard let endIndex = lines.dropFirst().firstIndex(of: "---") else { return false }
    let headerLines = lines[1..<endIndex]
    let hasName = headerLines.contains { $0.trimmingASCIIWhitespace() == "name: serena" }
    let hasDescription = headerLines.contains {
      let trimmed = $0.trimmingASCIIWhitespace()
      return trimmed.hasPrefix("description:") && trimmed.count > "description:".count + 10
    }
    return hasName && hasDescription
  }

  private static func extractSymbolNames(from source: String) -> [String] {
    var names: [String] = []
    for line in source.split(separator: "\n").map(String.init) {
      if let range = line.firstRange(of: "Image(systemName:") {
        let tail = String(line[range.upperBound...])
        names.append(contentsOf: Self.extractQuotedStrings(in: tail))
      } else if let range = line.firstRange(of: "symbolName:") {
        let tail = String(line[range.upperBound...])
        if let first = Self.extractQuotedStrings(in: tail).first {
          names.append(first)
        }
      } else if let range = line.firstRange(of: "systemImage:") {
        let tail = String(line[range.upperBound...])
        if let first = Self.extractQuotedStrings(in: tail).first {
          names.append(first)
        }
      }
    }
    return names
  }

  private static func extractQuotedStrings(in text: String) -> [String] {
    var results: [String] = []
    var inside = false
    var current = ""
    var escaped = false
    for ch in text {
      if escaped {
        current.append(ch)
        escaped = false
        continue
      }
      if ch == "\\" && inside {
        escaped = true
        continue
      }
      if ch == "\"" {
        if inside {
          results.append(current)
          current = ""
          inside = false
        } else {
          inside = true
        }
      } else if inside {
        current.append(ch)
      }
    }
    return results
  }

  private static func extractRelativeMarkdownLinks(from markdown: String) -> [String] {
    var links: [String] = []
    var inFence = false
    for line in markdown.split(separator: "\n").map(String.init) {
      let trimmed = line.trimmingASCIIWhitespace()
      if trimmed.hasPrefix("```") {
        inFence.toggle()
        continue
      }
      if inFence { continue }
      let chars = Array(line)
      var idx = 0
      while idx < chars.count {
        if chars[idx] == "]" && idx + 1 < chars.count && chars[idx + 1] == "(" {
          var end = idx + 2
          while end < chars.count && chars[end] != ")" {
            end += 1
          }
          if end < chars.count {
            let raw = String(chars[(idx + 2)..<end])
            let target = raw.split(separator: "#", maxSplits: 1).first.map(String.init) ?? raw
            if !target.isEmpty && !target.hasPrefix("http://") && !target.hasPrefix("https://")
              && !target.hasPrefix("mailto:") && !target.hasPrefix("#")
            {
              links.append(target)
            }
          }
          idx = end + 1
        } else {
          idx += 1
        }
      }
    }
    return links
  }
}
