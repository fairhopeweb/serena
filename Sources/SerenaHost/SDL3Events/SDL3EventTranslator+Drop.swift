internal import SerenaCore
internal import SerenaHostSPI

/// No batch means standalone payloads are delivered immediately. An open batch owns all
/// pending data, so completion or cancellation cannot leak position or content into the next.
internal enum DragDropMachine: PureStateMachine {
  enum Phase: Sendable {
    case idle
    case hovering(FileDragEvent)
    case dropped
    case cancelled
  }

  struct State: Sendable {
    var phase: Phase = .idle
    var batch = Batch()
    var hovering: Bool {
      if case .hovering = phase { return true }
      return false
    }
  }

  struct Batch: Sendable {
    var paths: [String] = []
    var text: String?
    var position: SIMD2<Float>?

    mutating func record(_ point: SIMD2<Float>, explicit: Bool = false) {
      guard point.x.isFinite, point.y.isFinite else { return }
      // A zero payload position may mean SDL didn't supply one. DROP_POSITION is authoritative.
      if explicit || position == nil || point != .zero { position = point }
    }

    mutating func appendText(_ chunk: String) {
      let used = text.map { $0.utf8.count + 1 } ?? 0
      let bounded = truncateUTF8(chunk, maxBytes: SDL3EventTranslator.maxDropTextBytes - used)
      guard !bounded.isEmpty else { return }
      if text == nil {
        text = bounded
      } else {
        text?.append("\n")
        text?.append(bounded)
      }
    }
  }

  enum Event: Sendable {
    case begin
    case position(SIMD2<Float>)
    case file(String?, SIMD2<Float>)
    case text(String?, SIMD2<Float>)
    case complete
    case cancel
  }

  static func step(state: inout State, event: Event) -> Effects<HostEvent> {
    switch event {
    case .begin:
      let interrupted = state.hovering
      state.phase = .hovering(.init(position: .zero))
      state.batch = Batch()
      if interrupted { return .one(.fileDragLeave) }
    case .position(let point):
      guard state.hovering, point.x.isFinite, point.y.isFinite else { return .none }
      state.batch.record(point, explicit: true)
      // SDL reports MIME data only at delivery. Advertise all possible file kinds until then.
      let drag = FileDragEvent(position: point, kinds: [.file, .text, .image, .video])
      state.phase = .hovering(drag)
      return .one(.fileDragHover(drag))
    case .file(let path, let point):
      guard let path, !path.isEmpty else { return .none }
      guard state.hovering else {
        state.phase = .dropped
        return .one(.fileDrop(.init(paths: [path], position: sanitized(point))))
      }
      state.batch.record(point)
      if state.batch.paths.count < SDL3EventTranslator.maxDropPathCount {
        state.batch.paths.append(path)
      }
    case .text(let chunk, let point):
      guard let chunk, !chunk.isEmpty else { return .none }
      guard state.hovering else {
        let text = truncateUTF8(chunk, maxBytes: SDL3EventTranslator.maxDropTextBytes)
        state.phase = .dropped
        return .one(.fileDrop(.init(text: text, position: sanitized(point))))
      }
      state.batch.record(point)
      state.batch.appendText(chunk)
    case .complete, .cancel:
      guard state.hovering else { return .none }
      let batch = state.batch
      state.batch = Batch()
      guard case .complete = event, !batch.paths.isEmpty || batch.text != nil else {
        state.phase = .cancelled
        return .one(.fileDragLeave)
      }
      state.phase = .dropped
      return .one(
        .fileDrop(.init(paths: batch.paths, text: batch.text, position: batch.position ?? .zero)))
    }
    return .none
  }

  private static func sanitized(_ point: SIMD2<Float>) -> SIMD2<Float> {
    SIMD2(SDL3EventTranslator.sanitizeCoord(point.x), SDL3EventTranslator.sanitizeCoord(point.y))
  }

  private static func truncateUTF8(_ text: String, maxBytes: Int) -> String {
    guard maxBytes > 0 else { return "" }
    if text.utf8.count <= maxBytes {
      return text
    }
    var usedBytes = 0
    var result = ""
    result.reserveCapacity(maxBytes)
    for scalar in text.unicodeScalars {
      let scalarBytes = scalar.utf8.count
      if usedBytes + scalarBytes > maxBytes {
        break
      }
      result.unicodeScalars.append(scalar)
      usedBytes += scalarBytes
    }
    return result
  }
}
