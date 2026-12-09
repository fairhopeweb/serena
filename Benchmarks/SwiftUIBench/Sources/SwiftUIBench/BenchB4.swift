import Foundation
import Observation
import SwiftUI

struct SpringCard {
  let baseX: Double
  let baseY: Double
  let phase: Double
  let red: Double
  let green: Double
  let blue: Double
  var posX: Double
  var posY: Double
  var velX: Double
  var velY: Double
}

@MainActor
@Observable
final class SpringSceneModel {
  var tick: Int = 0
  @ObservationIgnored var cards: [SpringCard] = []
  @ObservationIgnored let cardWidth: CGFloat = 32.0
  @ObservationIgnored let cardHeight: CGFloat = 20.0
  @ObservationIgnored private var simTime: Double = 0.0

  init(columns: Int, rows: Int, viewportWidth: Double, viewportHeight: Double) {
    let count = columns * rows
    var list: [SpringCard] = []
    list.reserveCapacity(count)

    let padX = 16.0
    let padY = 16.0
    let usableW = max(viewportWidth - padX * 2.0 - Double(cardWidth), 1.0)
    let usableH = max(viewportHeight - padY * 2.0 - Double(cardHeight), 1.0)
    let stepX = columns > 1 ? usableW / Double(columns - 1) : 0.0
    let stepY = rows > 1 ? usableH / Double(rows - 1) : 0.0

    for r in 0..<rows {
      for c in 0..<columns {
        let idx = r * columns + c
        let bx = padX + Double(c) * stepX
        let by = padY + Double(r) * stepY
        let phase = Double(idx) * 0.13
        let hue = Double(idx % 360) / 360.0
        let rgb = Self.hsvToRGB(hue: hue, saturation: 0.72, value: 0.92)
        list.append(
          SpringCard(
            baseX: bx,
            baseY: by,
            phase: phase,
            red: rgb.0,
            green: rgb.1,
            blue: rgb.2,
            posX: bx,
            posY: by,
            velX: 0.0,
            velY: 0.0
          )
        )
      }
    }
    self.cards = list
  }

  func step(dt: Double) {
    simTime += dt
    let stiffness = 180.0
    let damping = 14.0
    let ampX = 14.0
    let ampY = 10.0

    for i in cards.indices {
      let angle = simTime * 3.2 + cards[i].phase
      let targetX = cards[i].baseX + cos(angle) * ampX
      let targetY = cards[i].baseY + sin(angle * 1.3) * ampY

      let dx = targetX - cards[i].posX
      let dy = targetY - cards[i].posY
      let ax = stiffness * dx - damping * cards[i].velX
      let ay = stiffness * dy - damping * cards[i].velY

      cards[i].velX += ax * dt
      cards[i].velY += ay * dt
      cards[i].posX += cards[i].velX * dt
      cards[i].posY += cards[i].velY * dt
    }
    tick &+= 1
  }

  private static func hsvToRGB(
    hue: Double,
    saturation: Double,
    value: Double
  ) -> (Double, Double, Double) {
    let h = (hue - floor(hue)) * 6.0
    let sector = Int(h)
    let f = h - Double(sector)
    let p = value * (1.0 - saturation)
    let q = value * (1.0 - saturation * f)
    let t = value * (1.0 - saturation * (1.0 - f))
    switch sector % 6 {
    case 0:
      return (value, t, p)
    case 1:
      return (q, value, p)
    case 2:
      return (p, value, t)
    case 3:
      return (p, q, value)
    case 4:
      return (t, p, value)
    default:
      return (value, p, q)
    }
  }
}

struct SpringCanvasView: View {
  let model: SpringSceneModel
  let width: CGFloat
  let height: CGFloat
  let tracker: EvalTracker

  var body: some View {
    let tick = model.tick
    let _ = tracker.recordBodyEval(id: tick)
    Canvas(opaque: true, colorMode: .linear, rendersAsynchronously: false) { context, size in
      _ = tick
      context.fill(
        Path(CGRect(origin: .zero, size: size)),
        with: .color(Color(red: 0.06, green: 0.07, blue: 0.09))
      )
      let cardW = model.cardWidth
      let cardH = model.cardHeight
      let cards = model.cards
      for idx in cards.indices {
        let card = cards[idx]
        let rect = CGRect(x: card.posX, y: card.posY, width: cardW, height: cardH)
        let rounded = Path(roundedRect: rect, cornerRadius: 4.0, style: .continuous)
        context.fill(
          rounded,
          with: .color(Color(red: card.red, green: card.green, blue: card.blue))
        )
      }
    }
    .frame(width: width, height: height)
  }
}

@MainActor
func runBenchB4() -> BenchResult {
  let width: CGFloat = 1280
  let height: CGFloat = 800
  let columns = 40
  let rows = 25
  let cardCount = columns * rows
  let warmupFrames = 20
  let measuredFrames = 120
  let dt = 1.0 / 120.0

  let model = SpringSceneModel(
    columns: columns,
    rows: rows,
    viewportWidth: Double(width),
    viewportHeight: Double(height)
  )
  let tracker = EvalTracker()

  let host = HeadlessSwiftUIHost(
    width: width,
    height: height,
    scaleFactor: 2.0,
    enableOffscreenMetal: true,
    rootView: SpringCanvasView(
      model: model,
      width: width,
      height: height,
      tracker: tracker
    )
  )
  defer { host.close() }

  host.flushAndRenderMetalFrame(forceInitialLayout: true)

  for _ in 0..<warmupFrames {
    model.step(dt: dt)
    host.flushAndRenderMetalFrame()
  }

  let postWarmupPixels = host.samplePixels()

  let clock = ContinuousClock()
  var samples: [Double] = []
  samples.reserveCapacity(measuredFrames)
  tracker.measuring = true
  let totalStart = clock.now

  for _ in 0..<measuredFrames {
    let start = clock.now
    model.step(dt: dt)
    host.flushAndRenderMetalFrame()
    samples.append(durationMs(clock.now - start))
  }

  let totalElapsedMs = durationMs(clock.now - totalStart)
  tracker.measuring = false

  let finalPixels = host.samplePixels()
  let pixelsChanged = postWarmupPixels.checksum != finalPixels.checksum
  let stats = SampleStats(samplesMs: samples)
  let fps = totalElapsedMs > 0.0 ? (Double(measuredFrames) * 1_000.0) / totalElapsedMs : 0.0
  let dropped = samples.filter { $0 > 12.0 }.count
  let rss = currentPhysFootprintMiB()
  let maxRSS = currentRuMaxRSSMiB()
  let notes =
    "path=Canvas+CARendererMetal2x,cards=\(cardCount),body_evals=\(tracker.measuredBodyEvals),"
    + "nonzero_pixels=\(finalPixels.nonZero)/\(finalPixels.totalSampled),"
    + "distinct_colors=\(finalPixels.distinctColors),"
    + "pixels_changed=\(pixelsChanged),ru_maxrss_mib=\(formatDouble(maxRSS))"

  return BenchResult(
    bench: "b4",
    p50Ms: stats.p50Ms,
    p95Ms: stats.p95Ms,
    p99Ms: stats.p99Ms,
    meanMs: stats.meanMs,
    minMs: stats.minMs,
    maxMs: stats.maxMs,
    fps: fps,
    droppedFrames: dropped,
    totalFrames: measuredFrames,
    realizedNodes: cardCount,
    rssMiB: rss,
    notes: notes
  )
}
