import SerenaCore
import SerenaRender
import Testing

@testable import SerenaCLIKit

extension DocsVerificationTests {
  @Test("Docs release scratch space before archiving and deploy only with explicit opt-in")
  func docsArtifactAndProductionGate() throws {
    let path = PackageFileSystem.joinPath(Self.repoRootDirectory(), ".github/workflows/docs.yml")
    let workflow = try POSIXFileIO.readUTF8(at: path)
    #expect(!workflow.contains("include-hidden-files"))
    #expect(!workflow.contains("exit 0"))
    let gate = """
          if: >-
            vars.DOCS_DEPLOY_ENABLED == 'true' && github.ref == 'refs/heads/main' &&
            (github.event_name == 'push' || github.event_name == 'workflow_dispatch')
          runs-on:
      """
    let setup = "run: |\n          scratch=$(mktemp -d)\n          trap 'rm -rf \"$scratch\"' EXIT"
    let flags = #"--disable-default-traits --scratch-path "$scratch""#
    var rest = workflow[...]
    for token in [
      "archive_sha256: ${{ steps.archive.outputs.sha256 }}",
      setup, "swift build \(flags)", "-debug-info-format none",
      "--target SerenaCLIKitTests-test-runner", "swift test --skip-build \(flags)",
      "-debug-info-format none", "--test-product SerenaCLIKitTests --filter DocsVerificationTests",
      setup, "bash scripts/build-docs.sh", #"--scratch-path "$scratch""#, "--strict",
      "--vercel-prebuilt", #"cmp "$site/$file" "$static/$file""#,
      #"diff -r "$site/home" "$static/home""#, "/docs/js/*.js|/docs/css/*.css",
      #"cmp "$site$asset" "$static$asset""#, #"cmp "$site/docs/$file" "$static/docs/$file""#,
      "id: archive", "run: |", "tar -cf serena-docs-site.tar .vercel/output\n",
      "tar -xf serena-docs-site.tar -C", "diff -r .vercel/output",
      "shasum -a 256 serena-docs-site.tar", "actions/upload-artifact",
      "name: serena-docs-site\n", "path: serena-docs-site.tar\n", "if-no-files-found: error",
      "deploy-vercel:", "needs: build-and-verify", gate,
      "actions/download-artifact", "name: serena-docs-site\n",
      "ARCHIVE_SHA256: ${{ needs.build-and-verify.outputs.archive_sha256 }}",
      "shasum -a 256 --strict --check", "tar -xf serena-docs-site.tar\n",
      "test -f .vercel/output/config.json", "test -f .vercel/output/static/index.html",
      "test -f .vercel/output/static/home/style.css",
      "test -f .vercel/output/static/docs/index.html",
      "${VERCEL_TOKEN:?", "${VERCEL_ORG_ID:?", "${VERCEL_PROJECT_ID:?",
      "vercel@41", "vercel deploy --prebuilt --prod --archive=tgz",
    ] {
      let range = try #require(rest.firstRange(of: token), "Missing or misplaced: \(token)")
      rest = rest[range.upperBound...]
    }
  }

  @Test("The homepage points to deployed guides, pinned licensing and a valid social card")
  func homepageMetadataAndNavigation() throws {
    let home = "\(Self.repoRootDirectory())/docs/home"
    let html = try POSIXFileIO.readUTF8(at: "\(home)/index.html")
    let canonical = "https://serena.vercel.sh/"
    for token in [
      "rel=\"canonical\" href=\"\(canonical)\"",
      "property=\"og:url\" content=\"\(canonical)\"",
      "property=\"og:image\" content=\"\(canonical)home/social.png\"",
      "name=\"twitter:card\" content=\"summary_large_image\"",
      "href=\"https://github.com/vercel-labs/serena/blob/{{REVISION}}/LICENSE\"",
      "href=\"/home/mark.svg\"", "href=\"/home/style.css\"", "src=\"/home/ribbon.svg\"",
      "href=\"#examples\"", "id=\"examples\"",
    ] {
      #expect(html.contains(token), "Missing homepage reference \(token)")
    }
    for guide in ["", "gettingstarted/", "comingfromswiftui/", "testingandverification/"] {
      #expect(html.contains("href=\"{{DOCS_BASE}}/documentation/serena/\(guide)\""))
    }
    let social = try PNGCodec.validate(POSIXFileIO.readBytes(at: "\(home)/social.png"))
    #expect(social.width == 1200)
    #expect(social.height == 630)
  }

  @Test("Every example selects a panel with its capture, command and matching Swift source")
  func homepageExamples() throws {
    let root = Self.repoRootDirectory()
    let html = try POSIXFileIO.readUTF8(at: "\(root)/docs/home/index.html")
    let css = try POSIXFileIO.readUTF8(at: "\(root)/docs/home/style.css")
    let scenes = [
      ("press", "press-overprint", "press", "overprint"),
      ("trail", "trail-ridge", "trail", "ridge"),
      ("beat", "beat-groove", "beat", "groove"),
      ("mail", "mail-mimestream", "mail", "inbox-light"),
      ("voice", "voice-hud-hex", "voice-hud", "recording-dark"),
      ("launcher", "launcher-raycast", "launcher", "palette-dark"),
      ("workspace", "workspace-agent", "agent-workspace", "diff-review"),
      ("controls", "showcase-primitives", "showcase", "primitives"),
    ]
    let radios = html.matches(of: #/<input\b[^>]*type="radio"[^>]*>/#).map(\.output)
    let panels = html.split(separator: "<article ").dropFirst()
    #expect(radios.count == scenes.count)
    #expect(panels.count == scenes.count)
    for (id, image, app, scene) in scenes {
      let radio = try #require(radios.first { $0.contains("aria-controls=\"\(id)\"") })
      #expect(radio.contains("name=\"example\""))
      #expect(radio.contains("value=\"\(id)\""))
      #expect(radio.contains(" checked") == (id == "press"))
      #expect(css.contains("[value=\"\(id)\"]:checked) ~ #\(id)"))
      let panel = try #require(panels.first { $0.hasPrefix("id=\"\(id)\"") })
      let png = try PNGCodec.validate(POSIXFileIO.readBytes(at: "\(root)/docs/assets/\(image).png"))
      let size = "width=\"\(png.width)\" height=\"\(png.height)\""
      #expect(panel.contains("href=\"/home/\(image).png\""))
      #expect(panel.contains("src=\"/home/\(image).png\" \(size)"))
      #expect(panel.contains("loading=\"lazy\"") == (id != "press"))
      let theme = ["launcher", "workspace", "controls"].contains(id) ? " --theme dark" : ""
      let run = "swift run --package-path Examples serena-\(app) --scene \(scene)"
      let flags = "--size \(png.width)x\(png.height)\(theme) --snap \(id).png --settle"
      #expect(panel.contains("\(run) \(flags)"))
      try Self.verifyExcerpt(panel, root: root)
    }
  }

  // The page reflows Swift to fit narrow screens and adds syntax highlighting.
  // Check the stripped excerpt against the exact lines linked in this checkout.
  private static func verifyExcerpt(_ panel: Substring, root: String) throws {
    let link = try #require(panel.firstMatch(of: #/(Examples/[\w/-]+\.swift)#L(\d+)-L(\d+)"/#))
    let (_, path, start, end) = link.output
    let repository = "https://github.com/vercel-labs/serena/blob/{{REVISION}}"
    #expect(panel.contains("href=\"\(repository)/\(path)#L\(start)-L\(end)\""))
    let first = try #require(Int(start))
    let last = try #require(Int(end))
    let source = try POSIXFileIO.readUTF8(at: "\(root)/\(path)")
    let lines = source.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
    try #require(first > 0 && first <= last && last <= lines.count)
    let referenced = lines[(first - 1)..<last].joined().filter { !$0.isWhitespace }
    let code = try #require(panel.firstMatch(of: #/<pre><code>([\s\S]*?)</code></pre>/#))
    let excerpt = code.output.1.replacing(/<[^>]*>/, with: "")
      .replacing("&lt;", with: "<").replacing("&gt;", with: ">").replacing("&amp;", with: "&")
      .filter { !$0.isWhitespace }
    // An expression excerpt can omit its enclosing function's return keyword.
    #expect(!excerpt.isEmpty)
    #expect(referenced == excerpt || referenced == "return\(excerpt)", "Stale excerpt for \(path)")
  }
}
