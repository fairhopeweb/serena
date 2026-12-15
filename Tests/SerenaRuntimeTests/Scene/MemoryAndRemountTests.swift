import SerenaCore
import SerenaLayout
import SerenaMotion
import SerenaRender
import SerenaText
import Testing

@testable import SerenaRuntime

@Suite("Hot/Cold Struct Budgets, SharedGlyphInstances, RSS, & CommitKind")
struct MemoryAndRemountTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("NodeVisual <= 80 B, NodeDescriptor <= 240 B, GPUInstance == 128 B")
  func structMemoryLayoutBudgets() {
    #expect(MemoryLayout<NodeVisual>.size <= 80)
    #expect(MemoryLayout<NodeDescriptor>.size <= 240)
    #expect(MemoryLayout<GPUInstance>.size == 128)
  }

  @Test("NodeVisual and NodeDescriptor hot+cold round-trip equality and zero cold alloc defaults")
  func hotColdRoundTripAndDefaults() {
    var hotOnly = NodeVisual(
      background: .blue,
      borderColor: .white,
      borderWidth: 1.5,
      cornerRadii: SIMD4(4, 6, 8, 10),
      opacity: 0.9,
      clipToBounds: true
    )
    #expect(!hotOnly.hasColdState)

    // Writing default values to cold fields must not allocate cold storage.
    hotOnly.shadowSigma = 0
    hotOnly.offset = .zero
    hotOnly.scale = SIMD2(1, 1)
    hotOnly.focusRingColor = .clear
    hotOnly.focusRingWidth = 0
    hotOnly.focusRingOutset = 2.0
    #expect(!hotOnly.hasColdState)

    // Mutating a cold field isolates CoW copies and compares equal when reset back to default.
    var mutated = hotOnly
    mutated.shadowColor = .black
    mutated.shadowSigma = 8
    mutated.shadowOffset = SIMD2(0, 4)
    mutated.backdropBlurSigma = 12
    mutated.layerBlurSigma = 3
    mutated.clipFade = SIMD4(4, 0, 4, 0)
    mutated.zIndex = 5
    mutated.offset = SIMD2(10, -4)
    mutated.scale = SIMD2(1.25, 0.75)
    mutated.scaleAnchor = SIMD2(0.25, 0.75)
    mutated.rotationRadians = 0.5
    mutated.rotationAnchor = SIMD2(0.1, 0.9)
    mutated.focusRingColor = .blue
    mutated.focusRingWidth = 2.5
    mutated.focusRingOutset = 3.0
    #expect(mutated.hasColdState)
    #expect(!hotOnly.hasColdState)
    #expect(mutated != hotOnly)

    var reset = hotOnly
    reset.shadowSigma = 6
    #expect(reset.hasColdState)
    reset.shadowSigma = 0
    #expect(reset == hotOnly)

    let liveOpacity = Live<Float>(0.5)
    var withLiveA = NodeVisual(live: .init(opacity: liveOpacity))
    let withLiveB = NodeVisual(live: .init(opacity: liveOpacity))
    let withLiveC = NodeVisual(live: .init(opacity: Live<Float>(0.5)))
    #expect(withLiveA == withLiveB)
    #expect(withLiveA != withLiveC)
    withLiveA.liveOpacity = nil
    #expect(withLiveA == NodeVisual.empty)
  }

  @Test("NodeDescriptor round-trips cold fields and resets cacheToken on mutation")
  func descriptorColdRoundTrip() {
    let style = TextStyle(fontSize: 14, color: .white)
    var desc = NodeDescriptor(
      id: 42,
      key: "card-42",
      role: "button",
      label: "Press",
      style: CompactStyle(width: .points(120), height: .points(40)),
      visual: NodeVisual(background: .blue, shadow: .init(sigma: 8), layer: .init(zIndex: 5)),
      text: ("Hello", style),
      scrollEnabled: true,
      scrollAxisLock: .vertical,
      scrollShowsIndicators: false,
      virtualScrollBaseOffset: 120.0,
      gridColumns: [.fr(1), .points(80)],
      cacheToken: 99
    )
    #expect(desc.key == "card-42")
    #expect(desc.role == "button")
    #expect(desc.label == "Press")
    #expect(desc.text?.0 == "Hello")
    #expect(desc.scrollEnabled == true)
    #expect(desc.scrollAxisLock == .vertical)
    #expect(desc.scrollShowsIndicators == false)
    #expect(desc.virtualScrollBaseOffset == 120.0)
    #expect(desc.gridColumns == [.fr(1), .points(80)])
    #expect(desc.cacheToken == 99)

    desc.label = "Updated"
    #expect(desc.cacheToken == 0)
    #expect(desc.label == "Updated")
  }

  @Test("AppSession and RenderPipeline share one SharedGlyphInstances buffer with zero duplication")
  @AppActor
  func sharedGlyphInstancesZeroDuplication() async {
    let session = await AppSession.start(width: 300, height: 100, preferNativeWebGPU: false)
    let textStyle = TextStyle(fontSize: 16, color: .white)
    let root = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(300), height: .points(100)),
      children: [
        NodeDescriptor(
          id: 2,
          style: CompactStyle(width: .points(200), height: .points(32)),
          text: ("Shared Glyph Buffer", textStyle)
        )
      ]
    )

    _ = await session.commit(root: root, viewport: SIMD2(300, 100), scale: 1.0, at: 0.0)
    let cachedShared = session.subtreeCache.emittedTextCacheByNodeID[2]?.sharedInstances
    let pipelineShared = await session.pipeline.sceneTree.payloadsByID[2]?.sharedTextInstances

    #expect(cachedShared != nil)
    #expect(pipelineShared != nil)
    #expect((cachedShared?.count ?? 0) > 0)
    #expect(cachedShared === pipelineShared)

    let memSnap = MemoryRegistry.shared.snapshot()
    #expect(memSnap.retainedTreesBytes > 0)
    #expect(memSnap.glyphAtlasBytes > 0)
  }

  @Test("AppSession tracks CommitKind (.full, .delta, .remount) accurately")
  @AppActor
  func appSessionCommitKindSemantics() async {
    let session = await AppSession.start(width: 300, height: 200, preferNativeWebGPU: false)

    let cleanBranch = NodeDescriptor(
      id: 10,
      style: CompactStyle(width: .points(120), height: .points(40)),
      visual: NodeVisual(background: .blue),
      cacheToken: 101
    )
    let dynamic1 = NodeDescriptor(
      id: 20,
      style: CompactStyle(width: .points(120), height: .points(40)),
      visual: NodeVisual(background: .red)
    )
    let root1 = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(300), height: .points(200)),
      children: [cleanBranch, dynamic1]
    )

    _ = await session.commit(root: root1, viewport: SIMD2(300, 200), scale: 1.0, at: 0.0)
    #expect(session.lastCommitKind == .full)

    // Incremental update keeping cleanBranch produces `.delta`.
    let dynamic2 = NodeDescriptor(
      id: 20,
      style: CompactStyle(width: .points(140), height: .points(40)),
      visual: NodeVisual(background: .green)
    )
    let root2 = NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(300), height: .points(200)),
      children: [cleanBranch, dynamic2]
    )
    _ = await session.commit(root: root2, viewport: SIMD2(300, 200), scale: 1.0, at: 0.016)
    #expect(session.lastCommitKind == .delta)

    // Scroll-remount build produces `.remount`.
    let remountCommit = session.buildCommitForPipeline(
      root: root2,
      viewport: SIMD2(300, 200),
      scale: 1.0,
      at: 0.032,
      isScrollRemount: true
    )
    let remountID = remountCommit.commitID
    #expect(remountCommit.kind == .remount)
    #expect(session.lastCommitKind == .remount)
    let applied = await session.pipeline.applyIfMatchingBase(remountCommit)
    #expect(applied)
    session.markPipelineCommitApplied(remountID)

    // Full resync resets CommitKind back to `.full`.
    let resync = session.buildFullResyncCommit(root: root2)
    #expect(resync.kind == .full)
    #expect(session.lastCommitKind == .full)
  }

  private static func makeFiveThousandCardRoot(
    groupCount: Int,
    cardsPerGroup: Int,
    mutatedGroup0Token: UInt64? = nil
  ) -> NodeDescriptor {
    let titleStyle = TextStyle(fontSize: 12, color: .white)
    let countStyle = TextStyle(fontSize: 12, color: .cyan)
    let cardVisual = NodeVisual(background: Color.srgb(red: 0.14, green: 0.16, blue: 0.21))
    let dotVisual = NodeVisual(background: .green)
    var groupNodes: [NodeDescriptor] = []
    groupNodes.reserveCapacity(groupCount)

    var nextID: UInt64 = 2
    for g in 0..<groupCount {
      let groupID = NodeID(nextID)
      nextID += 1
      let isCleanReused = (mutatedGroup0Token != nil && g > 0)
      var cards: [NodeDescriptor] = []
      if !isCleanReused {
        cards.reserveCapacity(cardsPerGroup)
        for c in 0..<cardsPerGroup {
          let cardID = NodeID(nextID)
          let dotID = NodeID(nextID + 1)
          let titleID = NodeID(nextID + 2)
          let spacerID = NodeID(nextID + 3)
          let countID = NodeID(nextID + 4)
          nextID += 5
          cards.append(
            NodeDescriptor(
              id: cardID,
              key: "card-\(g)-\(c)",
              style: CompactStyle(
                direction: .row,
                padding: EdgeInsets(top: 4, leading: 8, bottom: 4, trailing: 8),
                columnGap: 8
              ),
              visual: cardVisual,
              children: [
                NodeDescriptor(
                  id: dotID, style: CompactStyle(width: .points(8), height: .points(8)),
                  visual: dotVisual
                ),
                NodeDescriptor(id: titleID, text: ("Card \(g)-\(c)", titleStyle)),
                NodeDescriptor(id: spacerID, style: CompactStyle(flexGrow: 1)),
                NodeDescriptor(id: countID, text: ("\(c)", countStyle)),
              ]
            )
          )
        }
      } else {
        nextID += UInt64(cardsPerGroup * 5)
      }
      let token = (g == 0) ? (mutatedGroup0Token ?? UInt64(g + 1)) : UInt64(g + 1)
      groupNodes.append(
        NodeDescriptor(
          id: groupID,
          style: CompactStyle(direction: .column, rowGap: 2),
          children: cards,
          cacheToken: token
        )
      )
    }

    return NodeDescriptor(
      id: 1,
      style: CompactStyle(width: .points(1_440), height: .points(900)),
      children: groupNodes
    )
  }

  @Test("5,000-card (~25,051 nodes) retained tree stays compact and deduplicates glyph storage")
  @AppActor
  func fiveThousandCardRetainedMemoryBudget() async {
    let session = await AppSession.start(width: 1_440, height: 900, preferNativeWebGPU: false)
    let groupCount = 50
    let cardsPerGroup = 100

    do {
      let root = Self.makeFiveThousandCardRoot(groupCount: groupCount, cardsPerGroup: cardsPerGroup)
      _ = await session.commit(root: root, viewport: SIMD2(1_440, 900), scale: 1.0, at: 0.0)
    }
    #expect(session.liveLayoutNodeCount == 25_051)
    #expect(session.lastCommitKind == .full)
    #expect(session.layoutStore.explanationCapacity == 0)

    // Mutate one group -> incremental `.delta` commit reusing 49 clean groups.
    do {
      let root2 = Self.makeFiveThousandCardRoot(
        groupCount: groupCount, cardsPerGroup: cardsPerGroup, mutatedGroup0Token: 10_001
      )
      _ = await session.commit(root: root2, viewport: SIMD2(1_440, 900), scale: 1.0, at: 0.016)
    }
    #expect(session.lastCommitKind == .delta)
    #expect(session.liveLayoutNodeCount == 25_051)
    #expect(session.layoutStore.explanationCapacity == 0)

    // Deterministic per-session retained byte budget (immune to concurrent GPU suites in-process).
    let layoutArenaBytes = session.layoutStore.estimatedArenaBytes
    let payloadCount = await session.pipeline.sceneTree.payloadsByID.count
    let payloadTableBytes =
      UInt64(payloadCount) &* UInt64(MemoryLayout<PresentedNodePayload>.stride)
    var seenGlyphBuffers: Set<ObjectIdentifier> = []
    var uniqueGlyphBytes: UInt64 = 0
    for entry in session.subtreeCache.emittedTextCacheByNodeID.values {
      let buf = entry.sharedInstances
      if seenGlyphBuffers.insert(ObjectIdentifier(buf)).inserted {
        uniqueGlyphBytes &+=
          UInt64(buf.instances.count) &* UInt64(MemoryLayout<GPUInstance>.stride)
      }
    }
    let glyphAtlasBytes = UInt64(max(session.textEmitter.textSystem.atlas.bytesUsed, 0))
    let totalRetainedBytes =
      layoutArenaBytes &+ payloadTableBytes &+ uniqueGlyphBytes &+ glyphAtlasBytes
    let retainedMiB = Double(totalRetainedBytes) / (1024.0 * 1024.0)

    #expect(payloadCount == 25_051)
    #expect(seenGlyphBuffers.count < session.subtreeCache.emittedTextCacheByNodeID.count)
    #expect(layoutArenaBytes < 24 * 1024 * 1024)
    #expect(retainedMiB < 64.0)
    #expect(ProcessMetrics.physFootprintBytes() > 0)
    #expect(MemoryRegistry.shared.snapshot().retainedTreesBytes >= layoutArenaBytes)

    // Snapshot stays accurate without retaining `lastCommittedRoot`.
    let snap = session.snapshot()
    #expect(snap?.children.count == groupCount)
    #expect(snap?.children.first?.children.count == cardsPerGroup)
  }
}

extension MemoryAndRemountTests {
  @Test("Reading descriptor defaults preserves nil cold storage and the cache token")
  func projectedDescriptorDefaults() {
    let node = NodeDescriptor(
      id: 1, provenance: NodeDescriptorCold.defaultProvenance, cacheToken: 7
    )
    #expect(!node.cold.isAllocated)
    #expect(node.key == nil)
    #expect(node.role == "view")
    #expect(node.label == nil)
    #expect(node.provenance == SourceProvenance(fileID: "", line: 0, column: 0))
    #expect(node.text == nil)
    #expect(node.textSpans.isEmpty)
    #expect(node.editingSelections.isEmpty)
    #expect(node.motionSpec == nil)
    #expect(node.motion == nil)
    #expect(node.transition == nil)
    #expect(node.loopSpecs.isEmpty)
    #expect(node.textContentTransition == .none)
    #expect(node.travelMode == .local)
    #expect(!node.scrollEnabled)
    #expect(node.scrollAxisLock == .none)
    #expect(node.scrollShowsIndicators)
    #expect(node.scrollContentSizeOverride == nil)
    #expect(node.virtualScrollBaseOffset == 0)
    #expect(node.gridColumns.isEmpty)
    #expect(node.gridRows.isEmpty)
    #expect(node.customLayout == nil)
    #expect(node.maskDescriptor.isEmpty)
    #expect(node.cacheToken == 7)
    #expect(!node.cold.isAllocated)
  }

  @Test("Projected descriptor fields preserve nested values and isolate shared mutations")
  func projectedDescriptorPayload() {
    let style = TextStyle(fontSize: 14, color: .white)
    let span = TextSpan(range: 0..<3, color: .blue, weight: .bold)
    let selection = EditingSelection(selectionRanges: [0..<3], head: TextCaret(byteOffset: 3))
    let spec = MotionAnimationSpec(curve: .linear(duration: 0.4))
    let loop = LoopSpec(property: .opacity, from: 0.2, to: 1, duration: 0.4)
    let layout = CustomLayoutBox(cacheKey: 42) { _, _, _, _ in .zero }
    let source = SourceProvenance()
    var node = NodeDescriptor(
      id: 1, text: ("abc", style), textSpans: [span], motionSpec: spec, transition: .fade,
      loopSpecs: [loop], textContentTransition: .interpolate, travelMode: .screen,
      scrollContentSizeOverride: SIMD2(220, 90), gridRows: [.points(24)], customLayout: layout,
      provenance: source, maskDescriptor: [NodeDescriptor(id: 2, key: "mask")]
    )
    node.editingSelections = [selection]
    node.cacheToken = 11
    var copy = node
    #expect(copy.provenance == source)
    #expect(copy.text?.1 == style)
    #expect(copy.textSpans == [span])
    #expect(copy.editingSelections == [selection])
    #expect(copy.motionSpec == spec)
    #expect(copy.motion == spec.curve)
    #expect(copy.transition == .fade)
    #expect(copy.loopSpecs == [loop])
    #expect(copy.textContentTransition == .interpolate)
    #expect(copy.travelMode == .screen)
    #expect(copy.scrollContentSizeOverride == SIMD2(220, 90))
    #expect(copy.gridRows == [.points(24)])
    #expect(copy.customLayout === layout)
    #expect(copy.maskDescriptor.first?.key == "mask")
    #expect(copy.cold.sharesStorage(with: node.cold))
    #expect(copy.cacheToken == 11)

    copy.editingSelections.removeAll()
    #expect(copy.cacheToken == 0)
    #expect(!copy.cold.sharesStorage(with: node.cold))
    copy.maskDescriptor[0].key = "changed"
    #expect(copy.editingSelections.isEmpty)
    #expect(copy.maskDescriptor.first?.key == "changed")
    #expect(node.editingSelections == [selection])
    #expect(node.maskDescriptor.first?.key == "mask")
    #expect(node.cacheToken == 11)
  }

  @Test("NodeVisual and NodeDescriptor setters sanitize NaN/infinity/negative values like init")
  func visualAndDescriptorSetterSanitizationParity() {
    var visual = NodeVisual.empty
    visual.borderWidth = .nan
    #expect(visual.borderWidth == 0)
    visual.borderWidth = -.infinity
    #expect(visual.borderWidth == 0)
    visual.borderWidth = -4.0
    #expect(visual.borderWidth == 0)

    visual.opacity = .nan
    #expect(visual.opacity == 1)
    visual.opacity = .infinity
    #expect(visual.opacity == 1)
    visual.opacity = -2.0
    #expect(visual.opacity == 0)
    visual.opacity = 1.0

    visual.cornerRadii = SIMD4(.nan, .infinity, -.infinity, -6.0)
    #expect(visual.cornerRadii == SIMD4(0, 0, 0, -6.0))
    visual.cornerRadii = .zero

    // Cold setters sanitized to default values must not allocate cold storage.
    visual.shadowSigma = .nan
    visual.shadowSigma = .infinity
    visual.shadowSigma = -5.0
    visual.shadowOffset = SIMD2(.nan, -.infinity)
    visual.backdropBlurSigma = .nan
    visual.backdropBlurSigma = -3.0
    visual.layerBlurSigma = .infinity
    visual.layerBlurSigma = -2.0
    visual.clipFade = SIMD4(.nan, .infinity, -.infinity, -8.0)
    #expect(!visual.hasColdState)
    #expect(visual == visual)
    #expect(visual == NodeVisual.empty)

    // Non-default sanitized values match `init` identically.
    visual.shadowSigma = 4.5
    visual.shadowOffset = SIMD2(3.0, .nan)
    visual.backdropBlurSigma = 6.0
    visual.layerBlurSigma = 2.0
    visual.clipFade = SIMD4(8.0, -1.0, .nan, 4.0)
    let fromInit = NodeVisual(
      shadow: .init(sigma: 4.5, offset: SIMD2(3.0, .nan)),
      layer: .init(backdropBlurSigma: 6.0, blurSigma: 2.0, clipFade: SIMD4(8.0, -1.0, .nan, 4.0))
    )
    #expect(visual == fromInit)
    #expect(visual == visual)

    // NodeDescriptor setters sanitize scroll fields and stay cold-unallocated for defaults.
    var desc = NodeDescriptor(id: 77, provenance: NodeDescriptorCold.defaultProvenance)
    desc.virtualScrollBaseOffset = .nan
    desc.virtualScrollBaseOffset = -.infinity
    desc.virtualScrollBaseOffset = -12.0
    #expect(desc.virtualScrollBaseOffset == 0.0)
    #expect(!desc.cold.isAllocated)

    desc.scrollContentSizeOverride = SIMD2(.nan, -15.0)
    #expect(desc.scrollContentSizeOverride == SIMD2(0.0, 0.0))
    desc.scrollContentSizeOverride = SIMD2(120.0, .infinity)
    #expect(desc.scrollContentSizeOverride == SIMD2(120.0, 0.0))
    desc.virtualScrollBaseOffset = 250.5
    #expect(desc.virtualScrollBaseOffset == 250.5)
  }
}
