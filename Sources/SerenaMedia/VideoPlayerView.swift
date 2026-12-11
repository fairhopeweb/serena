internal import SerenaCore
internal import SerenaRender
public import SerenaUI

/// Declarative `SerenaUI.View` rendering a `MediaPlayer`'s active `RGBA8Framebuffer` with an
/// optional accessible transport bar overlay (play/pause, mute, scrub slider, timecode, and
/// 16-band spectrum meter).
public struct VideoPlayerView: View {
  public let player: MediaPlayer
  public let showsControls: Bool
  public let maxFrameWidth: Int
  public let maxFrameHeight: Int

  @State private var revision: UInt64 = 0
  @Environment(\.theme) private var theme

  public init(
    player: MediaPlayer,
    showsControls: Bool = true,
    maxFrameWidth: Int = 640,
    maxFrameHeight: Int = 360
  ) {
    self.player = player
    self.showsControls = showsControls
    self.maxFrameWidth = min(max(maxFrameWidth, 16), MacMediaBridge.maxVideoDimension)
    self.maxFrameHeight = min(max(maxFrameHeight, 16), MacMediaBridge.maxVideoDimension)
  }

  @UIActor
  public var body: some View {
    let _ = revision
    let frame = player.currentFrame(maxWidth: maxFrameWidth, maxHeight: maxFrameHeight)
    let isPlaying = player.state == .playing
    let spec = player.spec
    let duration = max(player.durationSeconds, 0.0)
    let currentTime = player.currentTimeSeconds
    let bars = player.liveBars.snapshot()

    ZStack(alignment: .bottom) {
      videoSurface(frame: frame)
      if showsControls {
        transportOverlay(
          isPlaying: isPlaying,
          isMuted: spec.isMuted,
          currentTime: currentTime,
          duration: duration,
          bars: bars
        )
      }
    }
    .background(Color(red: 0.05, green: 0.06, blue: 0.08))
    .cornerRadius(10)
    .accessibilityLabel("Video player")
  }

  @UIActor
  @ViewBuilder
  private func videoSurface(frame: RGBA8Framebuffer?) -> some View {
    if let frame {
      Image(framebuffer: frame)
        .resizable()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityLabel("Video frame")
    } else {
      Canvas { ctx, size in
        ctx.fillRect(.zero, size: size, color: Color(red: 0.07, green: 0.08, blue: 0.11))
        let cx = size.x * 0.5
        let cy = size.y * 0.5
        let badgeSize: Float = min(min(size.x, size.y) * 0.22, 56.0)
        ctx.fillRect(
          SIMD2(cx - badgeSize * 0.5, cy - badgeSize * 0.5),
          size: SIMD2(badgeSize, badgeSize),
          color: Color(red: 0.18, green: 0.21, blue: 0.27),
          cornerRadius: badgeSize * 0.25
        )
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .accessibilityLabel("Empty video surface")
    }
  }

  @UIActor
  private func transportOverlay(
    isPlaying: Bool,
    isMuted: Bool,
    currentTime: Double,
    duration: Double,
    bars: InlineArray<16, Float>
  ) -> some View {
    let scrubMax = max(duration, 0.001)
    let scrubBinding = Binding<Double>(
      get: { min(max(currentTime, 0.0), scrubMax) },
      set: { nextTime in
        player.seek(to: nextTime)
        revision &+= 1
      }
    )

    return VStack(spacing: 6) {
      Slider(
        value: scrubBinding,
        in: 0.0...scrubMax,
        liveProgress: player.liveProgress
      )
      .accessibilityLabel("Playback timeline scrubber")

      HStack(spacing: 10) {
        Button(isPlaying ? "Pause" : "Play") {
          if player.state == .playing {
            player.pause()
          } else {
            player.play()
          }
          revision &+= 1
        }
        .accessibilityLabel(isPlaying ? "Pause playback" : "Play video")

        Button(isMuted ? "Unmute" : "Mute") {
          var next = player.spec
          next.isMuted.toggle()
          player.updateSpec(next)
          revision &+= 1
        }
        .accessibilityLabel(isMuted ? "Unmute audio" : "Mute audio")

        Text("\(Self.formatTime(currentTime)) / \(Self.formatTime(duration))")
          .foregroundStyle(Color(red: 0.92, green: 0.94, blue: 0.98))
          .accessibilityLabel("Playback position")

        Spacer()

        spectrumStrip(bars: bars)
      }
    }
    .padding(10)
    .background(Color(red: 0.04, green: 0.05, blue: 0.07, alpha: 0.82))
  }

  @UIActor
  private func spectrumStrip(bars: InlineArray<16, Float>) -> some View {
    let accent = theme.palette.accent
    return Canvas { ctx, size in
      let count = 16
      let gap: Float = 2.0
      let barW = max((size.x - gap * Float(count - 1)) / Float(count), 1.0)
      for idx in 0..<count {
        let level = min(max(bars[idx], 0.08), 1.0)
        let barH = max(size.y * level, 2.0)
        let x = Float(idx) * (barW + gap)
        let y = size.y - barH
        ctx.fillRect(
          SIMD2(x, y),
          size: SIMD2(barW, barH),
          color: accent,
          cornerRadius: 1.0
        )
      }
    }
    .frame(width: 78, height: 18)
    .accessibilityLabel("Audio spectrum meter")
  }

  internal static func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite && seconds > 0.0 else { return "00:00" }
    let maxDisplay = Double(Int.max / 2)
    let total = Int(min(seconds.rounded(.down), maxDisplay))
    let mins = total / 60
    let secs = total % 60
    let mStr = mins < 10 ? "0\(mins)" : "\(mins)"
    let sStr = secs < 10 ? "0\(secs)" : "\(secs)"
    return "\(mStr):\(sStr)"
  }
}
