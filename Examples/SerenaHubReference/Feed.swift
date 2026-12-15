import Observation
import Serena

/// An integer key is a message sequence number. List can splice a Range directly, including
/// when several edits coalesce before a commit. Only live messages need mutable storage.
@AppActor @Observable
final class ReferenceFeed {
  let thread: String
  let list: ListController
  let initialCount: Int
  private(set) var keys: Range<Int>
  private(set) var zoom = 14
  var hover: HoverTip?
  @ObservationIgnored var inlineHit: HoverTip?
  @ObservationIgnored var viewport = LayoutRect()
  @ObservationIgnored private var messages: [Int: FeedMessage] = [:]
  @ObservationIgnored private(set) var builds = 0
  @ObservationIgnored private var playback = StateMachineRunner<FeedReplay>(initialState: nil)
  @ObservationIgnored private(set) var replayTask: Task<Void, Never>?
  @ObservationIgnored var replayClock: any Clock<Duration> = ContinuousClock()

  init(count: Int = 20_000, thread: String = "Document review") {
    let count = max(0, count)
    self.thread = thread
    initialCount = count
    keys = 0..<count
    list = ListController(count: count, estimatedRowHeight: 84, spacing: 2, overscan: 12)
    if count > 0 {
      messages[count - 1] = FeedMessage("All three checks passed.")
    }
  }

  func stream(_ token: String) {
    guard !token.isEmpty else { return }
    if let last = keys.last, let reply = messages[last], !reply.sent {
      reply.text += token
    } else {
      append(FeedMessage(token))
    }
  }

  /// Playback belongs to this thread so changing the active conversation never redirects tokens.
  func replayAnswer() {
    stopReplay()
    playback.send(.start)
    guard let attempt = playback.state else { return }
    append(FeedMessage("I"))
    latest()
    replayTask = replay(attempt, using: replayClock)
  }

  private func replay<C: Clock>(_ attempt: Attempt, using clock: C) -> Task<Void, Never>
  where C.Duration == Duration {
    let start = clock.now
    return Task { @AppActor [weak self] in
      let response = """
        checked the latest hourly totals. One run uses the singular label. \
        Both zero and multiple runs use the plural label.
        """
      for (index, token) in response.split(separator: " ").enumerated() {
        let deadline = start.advanced(by: .milliseconds(100 * (index + 1)))
        do {
          try await clock.sleep(until: deadline, tolerance: nil)
        } catch { return }
        guard let self else { return }
        let effects = playback.send(.token(attempt, " " + token))
        effects.forEachEffect(stream)
      }
      guard let self, playback.state == attempt else { return }
      playback.send(.finish(attempt))
      replayTask = nil
    }
  }

  private func stopReplay() {
    replayTask?.cancel()
    replayTask = nil
    if let attempt = playback.state { playback.send(.finish(attempt)) }
  }

  func send(_ text: String, attachments: [ComposerAttachment] = []) {
    guard !text.isEmpty || !attachments.isEmpty else { return }
    stopReplay()
    append(FeedMessage(text, sent: true, attachments: attachments))
    latest()
  }

  func latest() {
    if let key = keys.last { list.scrollTo(id: key, anchor: .bottom) }
  }

  private func append(_ message: FeedMessage) {
    let key = keys.upperBound
    guard keys.count < Int.max - 1 else { return }
    messages[key] = message
    keys = keys.lowerBound..<(key + 1)
  }

  func prependHistory() {
    guard keys.count < Int.max - 50 else { return }
    keys = (keys.lowerBound - 50)..<keys.upperBound
  }

  func deleteOldest() {
    guard keys.lowerBound < 0 else { return }
    keys = keys.dropFirst()
  }

  func adjustZoom(_ delta: Int) {
    zoom = min(24, max(10, zoom + delta.signum()))
    list.invalidateMeasurements()
  }

  func message(_ key: Int) -> FeedMessage? { messages[key] }

  func rowID(_ key: Int) -> String { "message.\(thread).\(key)" }

  func buildRow(_ key: Int) -> some View {
    builds += 1
    return ObservedSubtree(id: rowID(key)) {
      FeedRow(model: self, key: key)
    }
  }
}

private enum FeedReplay: StateMachine {
  enum Event: Sendable {
    case start
    case token(Attempt, String)
    case finish(Attempt)
  }

  static func step(
    state: inout Attempt?, sequence: inout AttemptSequence, event: Event
  ) -> Effects<String> {
    switch event {
    case .start: state = sequence.next()
    case .token(let attempt, let text) where state == attempt: return .one(text)
    case .finish(let attempt) where state == attempt: state = nil
    default: break
    }
    return .none
  }
}

@AppActor @Observable
final class FeedMessage {
  var text: String
  let sent: Bool
  let attachments: [ComposerAttachment]
  @ObservationIgnored var insertion: AnyTransition

  init(_ text: String, sent: Bool = false, attachments: [ComposerAttachment] = []) {
    self.text = text
    self.sent = sent
    self.attachments = attachments
    insertion = sent ? FeedMotion.sendFlight : .identity
  }
}

struct FeedView<Composer: View>: View {
  let model: ReferenceFeed
  let composer: Composer

  var body: some View {
    VStack(spacing: 0) {
      FeedToolbar(model: model)
      List(
        model.keys, id: \.self, controller: model.list, autoMeasureRowHeights: true,
        rowCopyText: { model.plainText($0) }
      ) { key in
        model.buildRow(key)
      }
      .defaultScrollAnchor(.bottom)
      .scrollIndicatorStyle(
        .init(thumbWidth: 4, opacity: 0.34, hoverOpacity: 0.78, cornerRadius: 2)
      )
      .accessibilityLabel("Messages in \(model.thread)")
      .id("feed.\(model.thread)")
      // Scrolling can update an inline hit under a stationary pointer. Only fresh
      // pointer movement in the viewport should reveal the tip again.
      .onContinuousHover(coordinateSpace: .global) { phase in
        switch phase {
        case .active:
          if model.hover != model.inlineHit { model.hover = model.inlineHit }
        case .ended:
          if model.hover != nil { model.hover = nil }
        }
      }
      .safeAreaInset(edge: .bottom, spacing: 0) {
        composer.frame(width: .percent(1))
      }
      .onScrollGeometryChange(for: Float.self, of: { $0.contentOffset.y }) { _, _ in
        if model.hover != nil { model.hover = nil }
      }
      .frame(height: 0).fillCrossAxis().flexGrow(1)
    }
    .frame(width: .percent(1), height: .percent(1))
    .onGeometryChange(for: LayoutRect.self, of: { $0.frame }) { _, frame in
      model.viewport = frame
      if model.hover != nil { model.hover = nil }
    }
    .overlay(alignment: .topLeading) {
      ObservedSubtree(id: "hint.\(model.thread)") {
        FeedHint(model: model)
      }
    }
  }
}

private struct FeedToolbar: View {
  let model: ReferenceFeed

  var body: some View {
    let primary: EventModifiers = KeyModifiers.primaryEditing == .meta ? .command : .control
    HStack(spacing: 10) {
      Text(model.thread).font(ReferenceFonts.shared.font(14, weight: 630))
        .lineLimit(1).flexShrink(1)
        .accessibilityRole(.heading)
      Spacer()
      Menu("History") {
        Button("Replay answer") { model.replayAnswer() }.id("feed.replay")
        Button("Load 50 older messages") { model.prependHistory() }
          .id("feed.prepend")
        Button("Remove oldest loaded message") { model.deleteOldest() }
          .disabled(model.keys.lowerBound >= 0).id("feed.delete")
        Button("Jump to midpoint") {
          model.list.scrollTo(id: model.initialCount / 2)
        }
      }
      .id("feed.history")
      Button("Latest") { model.latest() }.frame(minHeight: 24)
      Button("A−") { model.adjustZoom(-1) }
        .frame(width: 24, height: 24)
        .keyboardShortcut("-", modifiers: primary, preemptsTextInput: true)
        .accessibilityLabel("Decrease message text size")
      Button("A+") { model.adjustZoom(1) }
        .frame(width: 24, height: 24)
        .keyboardShortcut("=", modifiers: primary, preemptsTextInput: true)
        .accessibilityLabel("Increase message text size")
    }
    .buttonStyle(.plain)
    .font(ReferenceFonts.shared.font(12, weight: 550))
    .padding(horizontal: 16)
    .frame(height: 44).flexShrink(0)
    .fillCrossAxis()
  }
}
