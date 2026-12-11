import Serena
import SerenaRender
import SerenaTesting
import Testing

@testable import SerenaVoiceHUD

#if canImport(FoundationEssentials)
  internal import FoundationEssentials
#else
  internal import Foundation
#endif

@Suite @AppActor
struct VoiceHUDTests {
  @Test
  func dictationControls() async throws {
    let model = VoiceHUDModel.preset(for: "idle-pill")
    let panel = SerenaVoiceHUDApp.panel
    #expect(panel.overlaySpec.nonActivating)
    #expect(!panel.overlaySpec.passThroughPointer)
    #expect(panel.behindWindowMaterial == .none)
    #expect(panel.contentSizing == .fit)
    let session = try await HeadlessSession(
      width: panel.width, height: panel.height, theme: .dark, reducedMotion: true
    ) {
      VoiceHUDView(model: model)
    }
    try await session.settle()
    let idle = try await session.framebuffer()
    let start = try await session.treeJSON()
    #expect(start.contains("serena-voice-hud-root"))
    #expect(start.contains("Start recording"))
    #if os(macOS)
      #expect(start.contains("Hold Right Option to talk"))
    #else
      #expect(start.contains("Select Record to start"))
      #expect(!start.contains("Right Alt"))
    #endif
    #expect(!start.contains("voice-hud-transcript-text"))
    try await press("voice-hud-record-btn", in: session)

    #expect(model.phase == .recording)
    let recording = try await session.framebuffer()
    #expect(PixelDiff.compare(idle, recording).mismatchedPixels > 1_000)
    let live = try await session.treeJSON()
    #expect(live.contains("Stop recording"))
    #expect(live.contains("voice-hud-waveform"))
    #expect(live.contains("00:00"))
    #expect(live.contains(model.partialTranscript))
    try await press("voice-hud-stop-btn", in: session)

    #expect(model.phase == .transcribing)
    let processing = try await session.framebuffer()
    #expect(PixelDiff.compare(recording, processing).mismatchedPixels > 100)
    let stopped = try await session.treeJSON()
    #expect(stopped.contains("Transcribing"))
    #expect(stopped.contains("Return to standby"))
    #expect(!stopped.contains("voice-hud-stop-btn"))
    try await press("voice-hud-done-btn", in: session)
    #expect(model.phase == .idle)
    #expect(model.elapsedSeconds == 0)
  }

  private func press(_ id: String, in session: HeadlessSession<VoiceHUDView>) async throws {
    let json = try await session.treeJSON()
    let tree = try JSONDecoder().decode(HUDTree.self, from: Data(json.utf8))
    let buttons = tree.tree.buttons
    try #require(buttons.count == 1)
    let button = try #require(buttons.first)
    #expect(button.key == id)
    #expect(button.label?.isEmpty == false)
    let bounds = button.bounds
    #expect(bounds.width >= 24 && bounds.height >= 24)
    #expect(bounds.x >= 0 && bounds.x + bounds.width <= session.viewport.x)
    #expect(bounds.y >= 0 && bounds.y + bounds.height <= session.viewport.y)
    if id == "voice-hud-stop-btn" {
      let center = SIMD2(bounds.x + bounds.width / 2, bounds.y + bounds.height / 2)
      try await session.click(at: center)
    } else {
      let pressed = try await session.press(id: id)
      try #require(pressed)
    }
    try await session.settle()
  }

  @Test
  func shortcutReleaseStopsOnlyItsOwnRecording() {
    let model = VoiceHUDModel.preset(for: "live-panel")
    model.toggleRecording()
    model.holdToTalk(pressed: true)
    model.holdToTalk(pressed: false)
    #expect(model.phase == .recording)
    model.toggleRecording()
    model.toggleRecording()

    model.holdToTalk(pressed: true)
    #expect(model.phase == .recording)
    model.toggleRecording()
    model.toggleRecording()
    model.toggleRecording()
    model.holdToTalk(pressed: false)
    #expect(model.phase == .recording)
    model.toggleRecording()
    model.holdToTalk(pressed: true)
    model.holdToTalk(pressed: false)
    #expect(model.phase == .transcribing)
  }

  @Test
  func livePanelFencesSamplesAndSeconds() throws {
    let model = VoiceHUDModel.preset(for: "live-panel")
    #expect(model.phase == .idle)
    model.toggleRecording()
    let first = try #require(model.recordingAttempt)
    let initial = model.audioBars[1]
    model.sample(at: .milliseconds(50), for: first)
    #expect(model.audioBars[1] != initial)
    #expect(model.formattedTimer == "00:00")
    model.sample(at: .milliseconds(61_200), for: first)
    #expect(model.formattedTimer == "01:01")
    model.toggleRecording()
    #expect(model.recordingAttempt == nil)
    model.toggleRecording()
    model.toggleRecording()
    let second = try #require(model.recordingAttempt)
    #expect(first != second)
    model.sample(at: .seconds(62), for: first)
    #expect(model.formattedTimer == "00:00")
    #expect(model.audioBars[1] == initial)
  }

  @Test
  func recordingPreview() async throws {
    let model = VoiceHUDModel.preset(for: "recording-dark")
    let session = try await HeadlessSession(width: 960, height: 540, theme: .dark) {
      VoiceHUDShowcaseBackdropView(model: model)
    }
    try await session.settle()
    let png = try await session.snapPNG()
    #expect(png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
    let tree = try await session.treeJSON()
    #expect(tree.contains("voice-hud-showcase-root"))
    #expect(tree.contains("voice-hud-transcript-text"))
    #expect(tree.contains("00:14"))
    let before = try await session.framebuffer()
    model.applyAudioSample(levels: Array(repeating: 0, count: LiveBars.capacity))
    try await session.advance(by: .milliseconds(16))
    let after = try await session.framebuffer()
    let diff = PixelDiff.compare(before, after)
    #expect(diff.mismatchedPixels > 100)
    #expect(diff.mismatchedPixels <= 160 * 40)
  }
}

/// Window-space hit regions, including offsets introduced by the control’s ancestors.
private struct HUDTree: Decodable {
  let tree: Node

  struct Node: Decodable {
    let key: String?
    let label: String?
    let role: String
    let bounds: Bounds
    let children: [Node]?

    var buttons: [Node] {
      (role == "button" ? [self] : []) + (children ?? []).flatMap(\.buttons)
    }
  }

  struct Bounds: Decodable {
    let x, y, width, height: Float
  }
}
