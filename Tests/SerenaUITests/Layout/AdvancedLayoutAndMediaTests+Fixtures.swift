import Observation
import SerenaCore
import SerenaImage
import SerenaLayout
import SerenaRender
import SerenaRuntime
import Synchronization
@testable import SerenaUI

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

// MARK: - Shared Helpers

internal func makeSolidPNGBytes(
  width: Int,
  height: Int,
  rgba: (UInt8, UInt8, UInt8, UInt8)
) -> [UInt8] {
  var fb = RGBA8Framebuffer(width: width, height: height)
  let pixelCount = width * height
  for i in 0..<pixelCount {
    let base = i * 4
    fb.bytes[base] = rgba.0
    fb.bytes[base + 1] = rgba.1
    fb.bytes[base + 2] = rgba.2
    fb.bytes[base + 3] = rgba.3
  }
  return PNGCodec.encode(fb)
}

internal func phase26FindDescriptor(_ node: NodeDescriptor, key: String) -> NodeDescriptor? {
  if node.key == key { return node }
  for child in node.children {
    if let match = phase26FindDescriptor(child, key: key) { return match }
  }
  return nil
}

@AppActor
internal func commitUntil(
  host: SerenaAppHost<some View>,
  timeoutMs: Int = 2_000,
  stepMs: Int = 5,
  condition: @AppActor () -> Bool
) async -> Bool {
  var elapsed = 0
  while elapsed <= timeoutMs {
    if host.needsCommit {
      _ = await host.commit(at: Double(elapsed) * 0.001)
    }
    if condition() {
      return true
    }
    try? await Task.sleep(for: .milliseconds(stepMs))
    elapsed += stepMs
  }
  if host.needsCommit {
    _ = await host.commit(at: Double(elapsed) * 0.001)
  }
  return condition()
}

internal final class AtomicCounter: Sendable {
  private let count = Mutex<Int>(0)

  var value: Int { count.withLock { $0 } }

  @discardableResult
  func increment() -> Int {
    count.withLock { c in
      c += 1
      return c
    }
  }
}

internal final class AsyncGate: Sendable {
  private struct State: Sendable {
    var released = false
    var waiters: [CheckedContinuation<Void, Never>] = []
  }

  private let state = Mutex<State>(State())

  func wait() async {
    await withCheckedContinuation { cont in
      let immediate = state.withLock { s -> Bool in
        if s.released { return true }
        s.waiters.append(cont)
        return false
      }
      if immediate { cont.resume() }
    }
  }

  func release() {
    let toResume = state.withLock { s -> [CheckedContinuation<Void, Never>] in
      s.released = true
      let pending = s.waiters
      s.waiters.removeAll()
      return pending
    }
    for cont in toResume { cont.resume() }
  }
}

// MARK: - Grid Test Views

internal struct Phase26GridBasicView: View {
  var body: some View {
    Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 8) {
      GridRow {
        Box().frame(width: 40, height: 20).id("r0c0").gridColumnAlignment(.trailing)
        Box().frame(width: 50, height: 20).id("r0c1")
        Box().frame(width: 30, height: 20).id("r0c2")
      }
      Divider().id("full-divider")
      GridRow(alignment: .bottom) {
        Box().frame(width: 90, height: 40).id("r2c0")
        Box().frame(width: 20, height: 12).id("r2c1")
        Box().frame(width: 30, height: 20).id("r2c2")
      }
      GridRow {
        Box().frame(width: 170, height: 18).gridCellColumns(2).id("r3span")
        Box().frame(width: 30, height: 18).id("r3c2")
      }
    }
    .id("test-grid")
  }
}

internal struct Phase26GridUnsizedView: View {
  var body: some View {
    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
      GridRow {
        Box().frame(width: 60, height: 24).id("sized-c0")
        Box().frame(width: 40, height: 24).id("sized-c1")
      }
      GridRow {
        Color.red.frame(height: 10).gridCellUnsizedAxes(.horizontal).id("unsized-h")
        Color.blue.gridCellUnsizedAxes(.vertical).frame(width: 40).id("unsized-v")
      }
      GridRow {
        Box().frame(width: 50, height: 20).id("short-row-c0")
      }
    }
    .id("unsized-grid")
  }
}

// MARK: - ViewThatFits Test Views

@AppActor
internal final class AppearTracker {
  var appearedKeys: [String] = []
}

internal struct Phase26ViewThatFitsHorizontalView: View {
  let tracker: AppearTracker

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) {
        Box().frame(width: 120, height: 24)
        Box().frame(width: 120, height: 24)
      }
      .id("vtf-wide")
      .onAppear { tracker.appearedKeys.append("vtf-wide") }

      Box().frame(width: 120, height: 24)
        .id("vtf-medium")
        .onAppear { tracker.appearedKeys.append("vtf-medium") }

      Box().frame(width: 80, height: 24)
        .id("vtf-compact")
        .onAppear { tracker.appearedKeys.append("vtf-compact") }
    }
    .id("vtf-root")
  }
}

internal struct Phase26ViewThatFitsParentConstrainedView: View {
  let parentWidth: Float

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("Header")
      ViewThatFits(in: .horizontal) {
        Box().frame(width: 240, height: 20).id("parent-wide")
        Box().frame(width: 90, height: 32).id("parent-compact")
      }
      .id("parent-vtf")
    }
    .frame(width: parentWidth, height: 100)
  }
}

internal struct Phase26ViewThatFitsAxesView: View {
  let axes: Axis.Set

  var body: some View {
    ViewThatFits(in: axes) {
      Box().frame(width: 100, height: 120).id("tall-narrow")
      Box().frame(width: 80, height: 30).id("short-compact")
    }
    .frame(width: 150, height: 50)
  }
}

// MARK: - Custom Layout Fixtures

internal final class FlowCacheCounter: Sendable {
  let makeCount = AtomicCounter()
  let updateCount = AtomicCounter()
}

internal struct Phase26FlowLayout: Layout {
  struct Cache {
    var cachedSizes: [SIMD2<Float>] = []
    var generation: Int = 0
  }

  let spacing: Float
  let counter: FlowCacheCounter

  func makeCache(subviews: LayoutSubviews) -> Cache {
    counter.makeCount.increment()
    return Cache(
      cachedSizes: subviews.map { $0.sizeThatFits(.unspecified) },
      generation: 1
    )
  }

  func updateCache(_ cache: inout Cache, subviews: LayoutSubviews) {
    counter.updateCount.increment()
    cache.cachedSizes = subviews.map { $0.sizeThatFits(.unspecified) }
    cache.generation += 1
  }

  func sizeThatFits(
    proposal: ProposedViewSize,
    subviews: LayoutSubviews,
    cache: inout Cache
  ) -> SIMD2<Float> {
    let maxW = proposal.width ?? .infinity
    var x: Float = 0
    var y: Float = 0
    var lineH: Float = 0
    var maxLineW: Float = 0
    for (idx, subview) in subviews.enumerated() {
      let s =
        idx < cache.cachedSizes.count
        ? cache.cachedSizes[idx]
        : subview.sizeThatFits(.unspecified)
      if x > 0 && x + s.x > maxW {
        maxLineW = max(maxLineW, x - spacing)
        x = 0
        y += lineH + spacing
        lineH = 0
      }
      x += s.x + spacing
      lineH = max(lineH, s.y)
    }
    if x > 0 { maxLineW = max(maxLineW, x - spacing) }
    return SIMD2(maxLineW, y + lineH)
  }

  func placeSubviews(
    in bounds: LayoutRect,
    proposal: ProposedViewSize,
    subviews: LayoutSubviews,
    cache: inout Cache
  ) {
    var x = bounds.x
    var y = bounds.y
    var lineH: Float = 0
    let maxX = bounds.x + bounds.width
    for (idx, subview) in subviews.enumerated() {
      let s =
        idx < cache.cachedSizes.count
        ? cache.cachedSizes[idx]
        : subview.sizeThatFits(.unspecified)
      if x > bounds.x && x + s.x > maxX {
        x = bounds.x
        y += lineH + spacing
        lineH = 0
      }
      subview.place(at: SIMD2(x, y), anchor: .topLeading, proposal: ProposedViewSize(s))
      x += s.x + spacing
      lineH = max(lineH, s.y)
    }
  }
}

internal struct Phase26RadialLayout: Layout {
  let radius: Float

  func sizeThatFits(
    proposal: ProposedViewSize,
    subviews: LayoutSubviews,
    cache: inout Void
  ) -> SIMD2<Float> {
    let diameter = radius * 2 + 40
    return SIMD2(diameter, diameter)
  }

  func placeSubviews(
    in bounds: LayoutRect,
    proposal: ProposedViewSize,
    subviews: LayoutSubviews,
    cache: inout Void
  ) {
    let cx = bounds.x + bounds.width * 0.5
    let cy = bounds.y + bounds.height * 0.5
    let count = max(1, subviews.count)
    let offsets: [(Float, Float)] = [(0, -1), (1, 0), (0, 1), (-1, 0)]
    for (idx, subview) in subviews.enumerated() {
      let dir = idx < offsets.count ? offsets[idx] : (0, 0)
      let pos = SIMD2(cx + dir.0 * radius, cy + dir.1 * radius)
      _ = count
      subview.place(at: pos, anchor: .center, proposal: .unspecified)
    }
  }
}

@AppActor
@Observable
internal final class Phase26LayoutModel {
  var isCompact = false
  var tick = 0
  var showFlow = true
}

internal struct Phase26StatefulChild: View {
  let key: String
  @State private var mountToken = 42

  var body: some View {
    Text("\(key):\(mountToken)")
      .frame(width: 50, height: 20)
      .id(key)
  }
}

internal struct Phase26AnyLayoutSwitchView: View {
  let model: Phase26LayoutModel

  var body: some View {
    let activeLayout: AnyLayout =
      model.isCompact
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
      : AnyLayout(HStackLayout(alignment: .center, spacing: 10))

    activeLayout {
      Phase26StatefulChild(key: "any-a")
      Phase26StatefulChild(key: "any-b")
    }
    .id("any-container")
  }
}

internal struct Phase26FlowHostView: View {
  let model: Phase26LayoutModel
  let counter: FlowCacheCounter

  var body: some View {
    VStack(alignment: .leading) {
      if model.showFlow {
        Phase26FlowLayout(spacing: 8, counter: counter) {
          Box().frame(width: 70, height: 24).id("f0")
          Box().frame(width: 70, height: 24).id("f1")
          Box().frame(width: 70, height: 24).id("f2")
          Box().frame(width: 70, height: 24).id("f3")
        }
        .frame(width: 180)
        .id("flow-box")
      }
      Text("tick:\(model.tick)")
    }
  }
}

// MARK: - TimelineView & AsyncImage Fixtures

@AppActor
internal func tickTimeline(_ host: SerenaAppHost<some View>, by step: Duration) async throws {
  // Register before advancing, then wait for the timeline's state write before committing.
  await host.clock.waitForWaiters(count: 1)
  try Task.checkCancellation()
  let (wakes, signal) = AsyncStream<Void>.makeStream()
  host.setOnWakeNeeded { signal.yield() }
  defer { host.setOnWakeNeeded(nil) }
  var iterator = wakes.makeAsyncIterator()
  host.clock.advance(by: step)
  _ = await iterator.next()
  try Task.checkCancellation()
  // Lifecycle reconciliation runs on AppActor. No scheduled tick needs a render submission.
  _ = host.buildSceneCommit()
}

@AppActor
@Observable
internal final class Phase26TimelineModel {
  var mounted = true
  var paused = false
  var recordedDates: [Date] = []
  var recordedCadences: [TimelineViewCadence] = []
}

internal struct Phase26PeriodicTimelineHost: View {
  let model: Phase26TimelineModel
  let start: Date
  let interval: Double

  var body: some View {
    VStack {
      if model.mounted {
        TimelineView(.periodic(from: start, by: interval)) { context in
          let _ = {
            if model.recordedDates.last != context.date {
              model.recordedDates.append(context.date)
              model.recordedCadences.append(context.cadence)
            }
          }()
          Text("t:\(context.date.timeIntervalSinceReferenceDate)")
            .id("timeline-label")
        }
      }
    }
  }
}

internal struct Phase26AnimationTimelineHost: View {
  let model: Phase26TimelineModel

  var body: some View {
    VStack {
      if model.mounted {
        TimelineView(.animation(minimumInterval: 0.015, paused: model.paused)) { context in
          let _ = {
            if model.recordedDates.last != context.date {
              model.recordedDates.append(context.date)
              model.recordedCadences.append(context.cadence)
            }
          }()
          Text("anim:\(context.cadence.rawValue)")
            .id("anim-label")
        }
      }
    }
  }
}

internal struct Phase26ExplicitTimelineHost: View {
  let model: Phase26TimelineModel
  let dates: [Date]

  var body: some View {
    TimelineView(.explicit(dates)) { context in
      let _ = {
        if model.recordedDates.last != context.date {
          model.recordedDates.append(context.date)
        }
      }()
      Text("exp:\(model.recordedDates.count)")
        .id("explicit-label")
    }
  }
}

@AppActor
@Observable
internal final class Phase26AsyncImageModel {
  var url: URL?
  var scale: Float = 1
  var phases: [String] = []
}

internal struct Phase26AsyncImageHost: View {
  let model: Phase26AsyncImageModel
  let loader: AsyncImageLoader
  let cache: ImageCache

  var body: some View {
    AsyncImage(url: model.url, scale: model.scale) { phase in
      switch phase {
      case .empty:
        Text("phase:empty").id("img-phase")
      case .success(let image):
        VStack {
          Text("phase:success:\(image.framebuffer.width)x\(image.framebuffer.height)")
            .id("img-phase")
          image.id("img-loaded")
        }
      case .failure(let error):
        Text("phase:failure:\(error)").id("img-phase")
      }
    }
    .environment(\.asyncImageLoader, loader)
    .environment(\.imageCache, cache)
  }
}

internal struct Phase26DuplicateAsyncImagesHost: View {
  let url: URL
  let loader: AsyncImageLoader
  let cache: ImageCache

  var body: some View {
    HStack(spacing: 8) {
      AsyncImage(
        url: url,
        content: { image in image.id("dup-img-1") },
        placeholder: { Text("loading-1").id("dup-ph-1") }
      )
      AsyncImage(
        url: url,
        content: { image in image.id("dup-img-2") },
        placeholder: { Text("loading-2").id("dup-ph-2") }
      )
    }
    .environment(\.asyncImageLoader, loader)
    .environment(\.imageCache, cache)
  }
}
