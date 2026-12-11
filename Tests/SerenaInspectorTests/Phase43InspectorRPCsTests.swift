import Observation
import SerenaA11y
import SerenaCore
import SerenaLayout
import SerenaRender
import SerenaRuntime
import SerenaUI
import Testing

@testable import SerenaInspector

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@AppActor
@Observable
private final class Phase43AuditModel {
  var title: String = "Initial"
  var showIssues: Bool = false
  var accentToggle: Bool = false
}

private struct Phase43AuditView: View {
  let model: Phase43AuditModel
  @Environment(\.theme) private var theme

  var body: some View {
    VStack(spacing: theme.spacing.md) {
      Text(model.title)
        .font(theme.typography.headline)
        .id("p43-title")
      Button("Primary Action") {
        model.accentToggle.toggle()
      }
      .frame(minWidth: 120, minHeight: 36)
      .id("p43-primary-btn")

      if model.showIssues {
        Button(action: {}) {
          Rectangle()
            .fill(theme.palette.accent)
            .frame(width: 40, height: 40)
        }
        .id("p43-unlabeled-btn")

        Button("Tiny") {}
          .frame(width: 14, height: 14)
          .id("p43-tiny-btn")

        Text("Dup A").id("p43-dup-key")
        Text("Dup B").id("p43-dup-key")
      }
    }
    .padding(theme.spacing.lg)
    .background(theme.palette.canvas)
    .id("p43-root")
  }
}

private struct Phase43SceneView: View {
  let name: String
  @Environment(\.theme) private var theme

  var body: some View {
    VStack(spacing: theme.spacing.sm) {
      Text("Scene: \(name)").id("scene-label-\(name)")
      Button("Action \(name)") {}.frame(minWidth: 100, minHeight: 32).id("scene-btn-\(name)")
    }
    .padding(theme.spacing.md)
    .background(theme.palette.surface)
    .id("scene-root-\(name)")
  }
}

@AppActor
private final class Phase43SceneBox {
  let host: SerenaAppHost<Phase43SceneView>
  var active: String = "home"

  init(host: SerenaAppHost<Phase43SceneView>) {
    self.host = host
  }

  func controller() -> InspectorSceneController {
    InspectorSceneController(
      listScenes: { [self] in
        [
          InspectorSceneSummary(
            id: "home", title: "Home", description: "Main screen", isActive: self.active == "home"
          ),
          InspectorSceneSummary(
            id: "settings",
            title: "Settings",
            description: "Preferences",
            isActive: self.active == "settings"
          ),
        ]
      },
      switchScene: { [self] target in
        guard target == "home" || target == "settings" else { return false }
        self.active = target
        self.host.root = Phase43SceneView(name: target)
        return true
      }
    )
  }
}

@Suite("Wave 43A: Extended Inspector RPCs")
struct Phase43InspectorRPCsTests {
  init() { ensureTestGPUBackendRegistered() }
  @Test("a11y.audit passes clean trees and flags unlabeled buttons, duplicate keys, and bad focus")
  @AppActor
  func a11yAuditDetectionAndPassing() async throws {
    let model = Phase43AuditModel()
    let host = await SerenaAppHost.start(
      root: Phase43AuditView(model: model),
      width: 320,
      height: 240,
      scale: 1.0,
      preferNativeWebGPU: false
    )
    let adapter = AppHostInspectorAdapter(host: host)
    _ = try await adapter.commitAndRender(recordTrace: false)

    // Clean state passes with 0 errors and 0 warnings.
    let clean = try await adapter.handle(method: "a11y.audit", params: .object([:]))
    #expect(clean["passed"]?.boolValue == true)
    #expect(clean["errorCount"]?.intValue == 0)
    #expect(clean["warningCount"]?.intValue == 0)
    #expect((clean["nodeCount"]?.intValue ?? 0) > 0)

    // Enable unlabeled button, tiny target, and duplicate key.
    model.showIssues = true
    _ = try await adapter.commitAndRender(recordTrace: false)
    let audited = try await adapter.handle(method: "a11y.audit", params: .object([:]))
    #expect(audited["passed"]?.boolValue == false)
    #expect((audited["errorCount"]?.intValue ?? 0) >= 2)
    #expect((audited["warningCount"]?.intValue ?? 0) >= 1)

    let issues = try #require(audited["issues"]?.arrayValue)
    let codes = Set(issues.compactMap { $0["code"]?.stringValue })
    #expect(codes.contains("missing-label"))
    #expect(codes.contains("duplicate-key"))
    #expect(codes.contains("small-hit-target"))

    let missingLabelIssue = try #require(
      issues.first { $0["code"]?.stringValue == "missing-label" }
    )
    #expect(missingLabelIssue["severity"]?.stringValue == "error")
    #expect(missingLabelIssue["key"]?.stringValue == "p43-unlabeled-btn")

    let tinyIssue = try #require(
      issues.first { $0["code"]?.stringValue == "small-hit-target" }
    )
    #expect(tinyIssue["severity"]?.stringValue == "warning")

    // Verify disabled/hidden focused node is detected as error.
    let disabledFocusedNode = SemanticNode(
      id: SemanticNodeID(99),
      key: "disabled-focused",
      role: .button,
      label: "Disabled",
      bounds: LayoutRect(x: 10, y: 10, width: 80, height: 32),
      states: [.focusable, .focused, .disabled]
    )
    let rootNode = SemanticNode(
      id: SemanticNodeID(1),
      role: .window,
      bounds: LayoutRect(x: 0, y: 0, width: 320, height: 240),
      children: [SemanticNodeID(99)]
    )
    let syntheticTree = SemanticTree(
      rootID: SemanticNodeID(1),
      focusedID: SemanticNodeID(99),
      nodeList: [rootNode, disabledFocusedNode]
    )
    let focusAudit = InspectorVisualAuditCodec.auditSemanticTree(
      syntheticTree,
      layoutRect: { _ in nil }
    )
    #expect(focusAudit["passed"]?.boolValue == false)
    let focusIssues = try #require(focusAudit["issues"]?.arrayValue)
    #expect(focusIssues.contains { $0["code"]?.stringValue == "focused-disabled-or-hidden" })
  }

  @Test("layout.overlay draws bounding boxes onto a PNG copy and returns structured annotations")
  @AppActor
  func layoutOverlayReturnsValidPNGAndAnnotations() async throws {
    let model = Phase43AuditModel()
    let host = await SerenaAppHost.start(
      root: Phase43AuditView(model: model),
      width: 240,
      height: 180,
      scale: 1.0,
      preferNativeWebGPU: false
    )
    let adapter = AppHostInspectorAdapter(host: host)
    _ = try await adapter.commitAndRender(recordTrace: false)

    let rawBefore = await host.pipeline.framebuffer()
    let overlay = try await adapter.handle(method: "layout.overlay", params: .object([:]))
    let rawAfter = await host.pipeline.framebuffer()
    #expect(rawBefore == rawAfter)

    #expect(overlay["width"]?.intValue == 240)
    #expect(overlay["height"]?.intValue == 180)
    let annotations = try #require(overlay["annotations"]?.arrayValue)
    #expect(overlay["nodeCount"]?.intValue == Int64(annotations.count))
    #expect(annotations.contains { $0["key"]?.stringValue == "p43-primary-btn" })

    let pngBase64 = try #require(overlay["pngBase64"]?.stringValue)
    let pngBytes = try Base64Codec.decode(pngBase64)
    let decoded = try PNGCodec.decode(pngBytes)
    #expect(decoded.width == 240)
    #expect(decoded.height == 180)
    // Overlay outlines must differ from the unannotated framebuffer.
    let diff = PixelDiff.compare(rawBefore, decoded)
    #expect(diff.mismatchedPixels > 0)
  }
}

extension Phase43InspectorRPCsTests {
  @Test("pixel.diff supports baselineBase64, baselinePath, mismatch diff PNG, and validation")
  @AppActor
  func pixelDiffExactMatchMismatchAndSafety() async throws {
    let model = Phase43AuditModel()
    let host = await SerenaAppHost.start(
      root: Phase43AuditView(model: model),
      width: 200,
      height: 140,
      scale: 1.0,
      preferNativeWebGPU: false
    )
    let adapter = AppHostInspectorAdapter(host: host)
    _ = try await adapter.commitAndRender(recordTrace: false)

    let capture = try await adapter.handle(method: "capture.png", params: .object([:]))
    let baselineBase64 = try #require(capture["data"]?.stringValue)

    try await verifyPixelDiffExactMatches(adapter: adapter, baselineBase64: baselineBase64)
    try await verifyPixelDiffMismatchAndValidation(adapter: adapter, baselineBase64: baselineBase64)
  }

  @AppActor
  private func verifyPixelDiffExactMatches(
    adapter: AppHostInspectorAdapter<Phase43AuditView>,
    baselineBase64: String
  ) async throws {
    let exact = try await adapter.handle(
      method: "pixel.diff",
      params: .object(["baselineBase64": .string(baselineBase64)])
    )
    #expect(exact["matched"]?.boolValue == true)
    #expect(exact["maxChannelDelta"]?.intValue == 0)
    #expect(exact["changedPixels"]?.intValue == 0)
    #expect(exact["totalPixels"]?.intValue == Int64(28_000))
    #expect(exact["psnr"]?.isNull == true)
    let exactDiffB64 = try #require(exact["diffPngBase64"]?.stringValue)
    let exactDiffFB = try PNGCodec.decode(try Base64Codec.decode(exactDiffB64))
    #expect(exactDiffFB.width == 200 && exactDiffFB.height == 140)

    let tmpDir = FileManager.default.temporaryDirectory.path
    let baselinePath = "\(tmpDir)/serena-p43-diff-\(UInt32.random(in: 100_000...999_999)).png"
    defer { try? FileManager.default.removeItem(atPath: baselinePath) }
    try Data(try Base64Codec.decode(baselineBase64)).write(to: URL(fileURLWithPath: baselinePath))

    let viaPath = try await adapter.handle(
      method: "pixel.diff",
      params: .object([
        "baselinePath": .string(baselinePath),
        "includeDiffPng": .bool(false),
      ])
    )
    #expect(viaPath["matched"]?.boolValue == true)
    #expect(viaPath["diffPngBase64"] == nil)
  }

  @AppActor
  private func verifyPixelDiffMismatchAndValidation(
    adapter: AppHostInspectorAdapter<Phase43AuditView>,
    baselineBase64: String
  ) async throws {
    _ = try await adapter.handle(method: "theme.set", params: .object(["mode": .string("dark")]))
    let mismatch = try await adapter.handle(
      method: "pixel.diff",
      params: .object(["baselineBase64": .string(baselineBase64), "channelTolerance": .int(0)])
    )
    #expect(mismatch["matched"]?.boolValue == false)
    #expect((mismatch["changedPixels"]?.intValue ?? 0) > 0)
    #expect((mismatch["maxChannelDelta"]?.intValue ?? 0) > 0)
    let psnr = try #require(mismatch["psnr"]?.doubleValue)
    #expect(psnr.isFinite && psnr >= 0.0)

    let diffB64 = try #require(mismatch["diffPngBase64"]?.stringValue)
    let diffFB = try PNGCodec.decode(try Base64Codec.decode(diffB64))
    var sawMagenta = false
    for y in 0..<diffFB.height where !sawMagenta {
      for x in 0..<diffFB.width {
        let px = diffFB.pixel(x: x, y: y)
        if px.r == 255 && px.g == 0 && px.b == 220 {
          sawMagenta = true
          break
        }
      }
    }
    #expect(sawMagenta)

    await #expect(throws: JSONRPCError.self) {
      _ = try await adapter.handle(
        method: "pixel.diff",
        params: .object(["baselinePath": .string("/tmp/bad\0path.png")])
      )
    }
    let tinyPNG = PNGCodec.encode(RGBA8Framebuffer(width: 8, height: 8, clear: .black))
    await #expect(throws: JSONRPCError.self) {
      _ = try await adapter.handle(
        method: "pixel.diff",
        params: .object(["baselineBase64": .string(Base64Codec.encode(tinyPNG))])
      )
    }
  }

  @Test("capture.strip tiles frames horizontally with 2-px separators and clamps frameCount")
  @AppActor
  func captureStripTilingAndClamping() async throws {
    let model = Phase43AuditModel()
    let host = await SerenaAppHost.start(
      root: Phase43AuditView(model: model),
      width: 120,
      height: 80,
      scale: 1.0,
      preferNativeWebGPU: false
    )
    let adapter = AppHostInspectorAdapter(host: host)
    _ = try await adapter.commitAndRender(recordTrace: false)

    let strip = try await adapter.handle(
      method: "capture.strip",
      params: .object(["frameCount": .int(3), "stepSeconds": .double(0.05)])
    )
    #expect(strip["frameCount"]?.intValue == 3)
    #expect(strip["stepSeconds"]?.doubleValue == 0.05)
    #expect(strip["width"]?.intValue == Int64(364))
    #expect(strip["height"]?.intValue == 80)

    let pngBytes = try Base64Codec.decode(try #require(strip["pngBase64"]?.stringValue))
    let decoded = try PNGCodec.decode(pngBytes)
    #expect(decoded.width == 364)
    #expect(decoded.height == 80)
    // Verify 2-px dark separator between tile 0 and tile 1 at x = 120, 121.
    let sepPx = decoded.pixel(x: 120, y: 10)
    #expect(sepPx == RGBA8Pixel(r: 32, g: 36, b: 44, a: 255))

    // Lower clamp: frameCount 0 -> 1.
    let single = try await adapter.handle(
      method: "capture.strip",
      params: .object(["frameCount": .int(0)])
    )
    #expect(single["frameCount"]?.intValue == 1)
    #expect(single["width"]?.intValue == 120)
  }

  @Test("tokens.patch, theme.set, and window.resize update live theme, overrides, and viewport")
  @AppActor
  func tokensPatchThemeSetAndWindowResize() async throws {
    let model = Phase43AuditModel()
    let host = await SerenaAppHost.start(
      root: Phase43AuditView(model: model),
      width: 240,
      height: 160,
      scale: 1.0,
      preferNativeWebGPU: false
    )
    let adapter = AppHostInspectorAdapter(host: host)
    _ = try await adapter.commitAndRender(recordTrace: false)

    // Patch via object.
    let patchRes = try await adapter.handle(
      method: "tokens.patch",
      params: .object([
        "patch": .object([
          "palette": .object(["accent": .string("#ff0055")]),
          "radii": .object(["md": .double(14.0)]),
          "spacing": .object(["lg": .double(28.0)]),
        ])
      ])
    )
    #expect(patchRes["applied"]?.boolValue == true)
    let fields = Set(patchRes["updatedFields"]?.arrayValue?.compactMap(\.stringValue) ?? [])
    #expect(fields == ["palette.accent", "radii.md", "spacing.lg"])
    #expect(host.environment.theme.radii.md == 14.0)
    #expect(host.environment.theme.spacing.lg == 28.0)

    // Patch via JSON string.
    let jsonPatchRes = try await adapter.handle(
      method: "tokens.patch",
      params: .object(["json": .string("{\"spacing\":{\"sm\":11}}")])
    )
    #expect(jsonPatchRes["applied"]?.boolValue == true)
    #expect(host.environment.theme.spacing.sm == 11.0)

    // theme.set to dark preserves custom radii/spacing overrides by default.
    let darkRes = try await adapter.handle(
      method: "theme.set",
      params: .object(["mode": .string("dark")])
    )
    #expect(darkRes["mode"]?.stringValue == "dark")
    #expect(darkRes["applied"]?.boolValue == true)
    #expect(host.environment.theme.colorScheme == .dark)
    #expect(host.environment.theme.radii.md == 14.0)

    // theme.set to light with preserveOverrides: false resets overrides.
    let lightRes = try await adapter.handle(
      method: "theme.set",
      params: .object(["mode": .string("light"), "preserveOverrides": .bool(false)])
    )
    #expect(lightRes["mode"]?.stringValue == "light")
    #expect(host.environment.theme.colorScheme == .light)
    #expect(host.environment.theme.radii.md == Theme.light.radii.md)

    // window.resize updates viewport and rendered framebuffer + clamps < 64.
    let resizeRes = try await adapter.handle(
      method: "window.resize",
      params: .object(["width": .int(360), "height": .int(220)])
    )
    #expect(resizeRes["width"]?.intValue == 360)
    #expect(resizeRes["height"]?.intValue == 220)
    #expect(host.environment.viewportSize == SIMD2(360, 220))
    let resizedFB = await host.pipeline.framebuffer()
    #expect(resizedFB.width == 360 && resizedFB.height == 220)

    let clampedRes = try await adapter.handle(
      method: "window.resize",
      params: .object(["width": .int(10), "height": .int(120)])
    )
    #expect(clampedRes["width"]?.intValue == 64)
    #expect(clampedRes["height"]?.intValue == 120)
  }

  @Test("scene.list and scene.switch work cleanly with and without InspectorSceneController")
  @AppActor
  func sceneListAndSceneSwitch() async throws {
    let host = await SerenaAppHost.start(
      root: Phase43SceneView(name: "home"),
      width: 240,
      height: 160,
      scale: 1.0,
      preferNativeWebGPU: false
    )

    // Without scene controller -> clean empty defaults.
    let bareAdapter = AppHostInspectorAdapter(host: host)
    let emptyList = try await bareAdapter.handle(method: "scene.list", params: .object([:]))
    #expect(emptyList["activeScene"]?.isNull == true)
    #expect(emptyList["scenes"]?.arrayValue?.isEmpty == true)
    let noSwitch = try await bareAdapter.handle(
      method: "scene.switch",
      params: .object(["id": .string("settings")])
    )
    #expect(noSwitch["switched"]?.boolValue == false)

    // With scene controller -> lists scenes and switches live root view.
    let box = Phase43SceneBox(host: host)
    let adapter = AppHostInspectorAdapter(host: host, sceneController: box.controller())
    _ = try await adapter.commitAndRender(recordTrace: false)

    let list = try await adapter.handle(method: "scene.list", params: .object([:]))
    #expect(list["activeScene"]?.stringValue == "home")
    #expect(list["scenes"]?.arrayValue?.count == 2)

    let switched = try await adapter.handle(
      method: "scene.switch",
      params: .object(["id": .string("settings")])
    )
    #expect(switched["switched"]?.boolValue == true)
    #expect(switched["activeScene"]?.stringValue == "settings")

    let tree = try await adapter.handle(method: "tree.dump", params: .object([:]))
    #expect(tree.encode().contains("scene-label-settings"))

    let missing = try await adapter.handle(
      method: "scene.switch",
      params: .object(["id": .string("nonexistent")])
    )
    #expect(missing["switched"]?.boolValue == false)
    #expect(missing["activeScene"]?.stringValue == "settings")
  }
}
