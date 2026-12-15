import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender
import SerenaText
import Testing

@testable import SerenaRuntime

@Suite("Incremental commit layout")
struct IncrementalCommitLayoutTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("A text edit in a fixed row skips root work and matches forced-full frames")
  @AppActor
  func retainedList() async throws {
    let local = await AppSession.start(width: 240, height: 144, preferNativeWebGPU: false)
    let full = await AppSession.start(width: 240, height: 144, preferNativeWebGPU: false)
    let frames = [
      Frame("A", .root),
      Frame("Overview", .region),
      Frame("Overview", .cached),
      Frame("Summary", .region),
      Frame("Summary", .root, swapped: true),
      Frame("A", .root, swapped: true, width: 268),
      Frame("A", .root, width: 268, first: 2_000),
      Frame("Details", .region, width: 268, first: 2_000),
    ]
    var initial: RGBA8Framebuffer?
    for (index, frame) in frames.enumerated() {
      let root = makeList(frame)
      let time = Double(index) / 60
      full.layoutStore.invalidateAll()
      for session in [local, full] {
        await session.commit(root: root, viewport: SIMD2(frame.width, 144), at: time)
        _ = try await session.pipeline.renderFrame(at: time)
      }
      checkWork(frame.work, actual: local.lastLayoutStats, forced: full.lastLayoutStats)
      #expect(local.liveLayoutNodeCount == 385)
      let snapshot = try #require(local.snapshot())
      #expect(snapshot == full.snapshot())
      #expect(snapshot.children[frame.swapped ? 1 : 2].children.first?.text == frame.title)
      let point = SIMD2<Float>(6, 60)
      let picked = await local.pipeline.pick(at: point)
      let expected = await full.pipeline.pick(at: point)
      #expect(!picked.isEmpty)
      #expect(picked == expected)
      let image = await local.pipeline.framebuffer()
      let reference = await full.pipeline.framebuffer()
      #expect(image == reference, "pixel mismatch on frame \(index)")
      if index == 0 { initial = image }
      if index == 1 { #expect(image != initial) }
    }
    let offset = await local.pipeline.scrollOffset(for: 1)
    #expect(offset?.y == 48_000)
  }

  @Test("Duplicate identities fence both the ambiguous commit and the next clean baseline")
  @AppActor
  func duplicateIdentity() async {
    let session = await AppSession.start(width: 240, height: 144, preferNativeWebGPU: false)
    let viewport = SIMD2<Float>(240, 144)
    let clean = makeList(Frame("A", .root))
    var ambiguous = makeList(Frame("Summary", .root))
    let duplicate = ambiguous.children[2]
    ambiguous.children.append(duplicate)
    let restored = makeList(Frame("Details", .root))
    for (index, root) in [clean, ambiguous, restored].enumerated() {
      _ = session.buildCommit(root: root, viewport: viewport, at: Double(index))
      #expect(session.lastLayoutStats.rootSolves == 1)
      #expect(session.lastLayoutStats.subtreeSolves == 0)
      #expect(session.lastLayoutStats.computedNodes == 385)
    }
    #expect(session.snapshot()?.children[2].children.first?.text == "Details")
    _ = session.buildCommit(root: clean, viewport: viewport, at: 3)
    #expect(session.lastLayoutStats.rootSolves == 0)
    #expect(session.lastLayoutStats.subtreeSolves == 1)
  }

  private enum Work { case root, region, cached }

  private struct Frame {
    let title: String
    let work: Work
    let swapped: Bool
    let width: Float
    let first: Int

    init(
      _ title: String, _ work: Work, swapped: Bool = false, width: Float = 240, first: Int = 0
    ) {
      self.title = title
      self.work = work
      self.swapped = swapped
      self.width = width
      self.first = first
    }
  }

  private func checkWork(_ work: Work, actual: LayoutPassStats, forced: LayoutPassStats) {
    #expect(forced.rootSolves == 1)
    #expect(forced.computedNodes == 385)
    switch work {
    case .root:
      #expect(actual.rootSolves == 1)
      #expect(actual.subtreeSolves == 0)
    case .region:
      #expect(actual.rootSolves == 0)
      #expect(actual.subtreeSolves == 1)
      #expect(actual.computedNodes == 2)
      #expect(actual.measuredNodes == 3)
      #expect(forced.measuredNodes == 513)
      #expect(actual.leafMeasurements == 1)
      #expect(forced.leafMeasurements == 128)
    case .cached:
      #expect(actual.rootSolves == 0 && actual.subtreeSolves == 0)
      #expect(actual.measuredNodes == 0 && actual.leafMeasurements == 0)
      #expect(actual.cacheHits == 1)
    }
  }

  private func makeList(_ frame: Frame) -> NodeDescriptor {
    var rows: [NodeDescriptor] = []
    let labelStyle = TextStyle(fontSize: 12, color: .white)
    for index in 0..<128 {
      let base = UInt64(frame.first + index + 1) * 10
      let title = index == 2 ? frame.title : "Row"
      let text = NodeDescriptor(
        id: NodeID(base + 1), role: "text", label: title,
        style: CompactStyle(height: .points(18)), text: (title, labelStyle)
      )
      let marker = NodeDescriptor(
        id: NodeID(base + 2), role: "button", label: "Select",
        style: CompactStyle(width: .points(12), height: .points(12)),
        visual: NodeVisual(background: .blue)
      )
      rows.append(
        NodeDescriptor(
          id: NodeID(base), role: "row",
          style: CompactStyle(
            direction: .row, alignItems: .center, gap: 4,
            width: .points(210), height: .points(24), flexShrink: 0
          ),
          children: [text, marker]
        )
      )
    }
    if frame.swapped { rows.swapAt(1, 2) }
    var list = NodeDescriptor(
      id: 1, role: "list", style: CompactStyle(alignItems: .start, height: .points(144)),
      visual: NodeVisual(background: .black, clipToBounds: true),
      scrollEnabled: true, scrollAxisLock: .vertical, scrollShowsIndicators: false,
      scrollContentSizeOverride: SIMD2(210, 96_000),
      virtualScrollBaseOffset: Double(frame.first * 24), children: rows
    )
    list.scrollJumpGeneration = UInt64(frame.first)
    return list
  }
}
