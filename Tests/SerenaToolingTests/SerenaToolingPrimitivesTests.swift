import Observation
import SerenaCore
import SerenaRender
import SerenaRuntime
import SerenaTooling
import SerenaUI
import Testing

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Android)
  import Android
#endif

@AppActor
@Observable
private final class RetargetSwitchModel {
  var isOn: Bool = false
}

private struct RetargetSwitchView: View {
  let model: RetargetSwitchModel

  var body: some View {
    VStack(spacing: 12) {
      Toggle("Switch", isOn: Binding(get: { model.isOn }, set: { model.isOn = $0 }))
        .id("switch")
    }
    .padding(16)
  }
}

private func uniqueTempPath(_ label: String, ext: String) -> String {
  let pid: Int32
  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
    pid = Int32(getpid())
  #else
    pid = 0
  #endif
  let suffix = UInt32.random(in: 100_000...999_999)
  let base = POSIXFileIO.temporaryDirectory
  let sep = base.hasSuffix("/") || base.hasSuffix("\\") ? "" : "/"
  return "\(base)\(sep)serena-tooling-\(label)-\(pid)-\(suffix).\(ext)"
}

@Suite("SerenaTooling Primitives, ContactStrip, FileIO & Retarget Continuity")
struct SerenaToolingPrimitivesTests {
  @Test("POSIXFileIO reads, writes, stats, checks UTF-8, and cleans up files")
  func posixFileIORoundTrip() throws {
    let binPath = uniqueTempPath("fileio-bin", ext: "bin")
    let txtPath = uniqueTempPath("fileio-txt", ext: "txt")
    defer {
      POSIXFileIO.removeIfExists(at: binPath)
      POSIXFileIO.removeIfExists(at: txtPath)
    }

    let payload: [UInt8] = [0x00, 0x89, 0x50, 0x4E, 0x47, 0xFF, 0xFE]
    try POSIXFileIO.writeBytes(payload, to: binPath)
    #expect(POSIXFileIO.fileExists(at: binPath))
    #expect(try POSIXFileIO.readBytes(at: binPath) == payload)
    #expect(POSIXFileIO.modificationTime(at: binPath) != nil)
    #expect(POSIXFileIO.fileStat(at: binPath)?.size == Int64(payload.count))

    do {
      _ = try POSIXFileIO.readUTF8(at: binPath)
      Issue.record("Expected invalidUTF8 for binary bytes")
    } catch {
      #expect(error == .invalidUTF8(path: binPath))
    }

    let message = "Serena zero-Foundation POSIX I/O ✓"
    try POSIXFileIO.writeUTF8(message, to: txtPath)
    #expect(try POSIXFileIO.readUTF8(at: txtPath) == message)
    #expect(POSIXFileIO.removeIfExists(at: txtPath))
    #expect(!POSIXFileIO.fileExists(at: txtPath))
    #expect(!POSIXFileIO.removeIfExists(at: txtPath))
  }

  @Test("ContactStripComposer tiles frames with separator borders, empty cells, and validation")
  func contactStripCompositionAndErrors() throws {
    let red = RGBA8Pixel(r: 255, g: 0, b: 0, a: 255)
    let green = RGBA8Pixel(r: 0, g: 255, b: 0, a: 255)
    let blue = RGBA8Pixel(r: 0, g: 0, b: 255, a: 255)
    let sep = RGBA8Pixel(r: 10, g: 20, b: 30, a: 255)
    let bg = RGBA8Pixel(r: 5, g: 6, b: 7, a: 255)

    let frames = [
      RGBA8Framebuffer(width: 4, height: 3, clear: red),
      RGBA8Framebuffer(width: 4, height: 3, clear: green),
      RGBA8Framebuffer(width: 4, height: 3, clear: blue),
    ]
    let sheet = try ContactStripComposer.compose(
      frames,
      columns: 2,
      separatorWidth: 1,
      includeOuterBorder: false,
      separatorColor: sep,
      backgroundColor: bg
    )
    #expect(sheet.width == 9)
    #expect(sheet.height == 7)
    #expect(sheet.pixel(x: 0, y: 0) == red)
    #expect(sheet.pixel(x: 4, y: 0) == sep)
    #expect(sheet.pixel(x: 5, y: 0) == green)
    #expect(sheet.pixel(x: 0, y: 3) == sep)
    #expect(sheet.pixel(x: 0, y: 4) == blue)
    #expect(sheet.pixel(x: 5, y: 4) == bg)

    let png = try ContactStripComposer.encodePNG(frames, columns: 2, separatorWidth: 1)
    let meta = try PNGCodec.validate(png)
    #expect(meta.width == 9 && meta.height == 7)

    #expect(throws: ContactStripError.emptyFrames) {
      _ = try ContactStripComposer.compose([])
    }
    let mismatched = [
      RGBA8Framebuffer(width: 4, height: 3, clear: red),
      RGBA8Framebuffer(width: 5, height: 3, clear: green),
    ]
    #expect(
      throws: ContactStripError.mismatchedDimensions(
        expectedWidth: 4,
        expectedHeight: 3,
        actualWidth: 5,
        actualHeight: 3,
        frameIndex: 1
      )
    ) {
      _ = try ContactStripComposer.compose(mismatched)
    }
  }

  @Test("VideoRecorder formats ffmpeg arguments for MP4, WebM, and odd viewport dimensions")
  func videoRecorderArgumentGeneration() {
    let mp4Args = VideoRecorder.buildFFmpegArguments(
      width: 320,
      height: 240,
      fps: 60.0,
      outputPath: "/tmp/demo.mp4"
    )
    #expect(mp4Args.contains("rawvideo"))
    #expect(mp4Args.contains("rgba"))
    #expect(mp4Args.contains("320x240"))
    #expect(mp4Args.contains("libx264"))
    #expect(mp4Args.contains("yuv420p"))
    #expect(!mp4Args.contains("-vf"))

    let oddWebmArgs = VideoRecorder.buildFFmpegArguments(
      width: 321,
      height: 241,
      fps: 30.0,
      outputPath: "/tmp/demo.webm"
    )
    #expect(oddWebmArgs.contains("-vf"))
    #expect(oddWebmArgs.contains("pad=ceil(iw/2)*2:ceil(ih/2)*2"))
    #expect(oddWebmArgs.contains("libvpx-vp9"))
  }

  @Test("TokenPatch supports grouped palette/radii/spacing and RGB array/object colors")
  func tokenPatchAllColorFormats() throws {
    let json = """
      {
        "colorScheme": "dark",
        "palette": {
          "background": "#0f0",
          "surface": [0.2, 0.3, 0.4, 1.0],
          "accent": {"r": 0.9, "g": 0.1, "b": 0.2}
        },
        "radii": {"md": 12},
        "spacing": {"md": 18}
      }
      """
    let patch = try TokenPatch.parse(json)
    let themed = patch.apply(to: .light)
    #expect(themed.colorScheme == .dark)
    #expect(themed.palette.canvas == Color.srgb(red: 0, green: 1, blue: 0))
    #expect(themed.palette.surface == Color.srgb(red: 0.2, green: 0.3, blue: 0.4))
    #expect(themed.palette.accent == Color.srgb(red: 0.9, green: 0.1, blue: 0.2))
    #expect(themed.radii.md == 12.0)
    #expect(themed.spacing.md == 18.0)
  }

  @Test("HeadlessSession switch mid-flight retarget produces smooth hitch-free motion trace")
  @AppActor
  func switchMidFlightRetargetMotionTrace() async throws {
    let model = RetargetSwitchModel()
    let session = try await HeadlessSession(size: (240, 120), scale: 1.0) {
      RetargetSwitchView(model: model)
    }
    #expect(try await session.press(id: "switch"))
    _ = try await session.advance(by: .milliseconds(60), fps: 120.0)
    #expect(try await session.press(id: "switch"))

    let trace = try await session.recordTrace(for: .milliseconds(200), fps: 120.0)
    #expect(!trace.hasHitch)
    #expect(trace.frameCount >= 24)
    #expect(trace.maxVelocityJump(id: "switch.knob").isFinite)
  }
}
