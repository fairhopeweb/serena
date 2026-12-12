internal import SerenaCore
internal import SerenaHostSPI

/// No batch means standalone payloads are delivered immediately. An open batch owns all
/// pending data, so completion or cancellation cannot leak position or content into the next.
internal enum SDL3DropMachine: PureStateMachine {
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
  }

  static func step(state: inout Batch?, event: Event) -> Effects<FileDropEvent> {
    switch event {
    case .begin:
      if state == nil {
        state = Batch()
      } else {
        state?.paths.removeAll(keepingCapacity: true)
        state?.text = nil
        state?.position = nil
      }
    case .position(let point):
      state?.record(point, explicit: true)
    case .file(let path, let point):
      state?.record(point)
      guard let path, !path.isEmpty else { return .none }
      guard let count = state?.paths.count else {
        return .one(FileDropEvent(paths: [path], text: nil, position: sanitized(point)))
      }
      if count < SDL3EventTranslator.maxDropPathCount { state?.paths.append(path) }
    case .text(let chunk, let point):
      state?.record(point)
      guard let chunk, !chunk.isEmpty else { return .none }
      guard state != nil else {
        let text = truncateUTF8(chunk, maxBytes: SDL3EventTranslator.maxDropTextBytes)
        return .one(FileDropEvent(paths: [], text: text, position: sanitized(point)))
      }
      state?.appendText(chunk)
    case .complete:
      guard let batch = state else { return .none }
      state = nil
      guard !batch.paths.isEmpty || batch.text != nil else { return .none }
      return .one(
        FileDropEvent(paths: batch.paths, text: batch.text, position: batch.position ?? .zero)
      )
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
