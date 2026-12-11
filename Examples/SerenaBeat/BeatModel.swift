import Observation
import Serena

/// Each letter is a separate working pattern. Switching banks preserves edits and mute states.
enum Bank: String, CaseIterable {
  case a = "A"
  case b = "B"
  case c = "C"
  case d = "D"

  var title: String {
    switch self {
    case .a: "Night Drive"
    case .b: "Side Street"
    case .c: "Halftime"
    case .d: "After Hours"
    }
  }

  var preset: Pattern {
    switch self {
    case .a:
      Pattern(
        kick: [1, 4, 7, 9, 11, 15], snare: [5, 13], clap: [5, 8, 13, 16],
        hat: [1, 3, 4, 6, 7, 9, 11, 12, 14, 15], open: [3, 7, 11, 15],
        tom: [2, 6, 10, 12, 16])
    case .b:
      Pattern(
        kick: [1, 5, 9, 13], snare: [5, 12, 13], clap: [5, 13],
        hat: [1, 2, 5, 6, 9, 10, 13, 14], open: [3, 7, 11, 15], tom: [4, 8, 10, 16])
    case .c:
      Pattern(
        kick: [1, 6, 8, 12, 15], snare: [9], clap: [9, 16],
        hat: [1, 3, 5, 7, 9, 11, 13, 14, 15, 16], open: [5, 12], tom: [3, 8, 13])
    case .d:
      Pattern(
        kick: [1, 4, 8, 10, 13], snare: [3, 7, 11, 15], clap: [4, 10, 13],
        hat: [2, 5, 6, 9, 12, 13, 16], open: [1, 7, 14], tom: [5, 8, 11, 16])
    }
  }
}

enum Drum: String, CaseIterable {
  case kick, snare, clap, hat, open, tom

  var title: String {
    switch self {
    case .kick: "Kick"
    case .snare: "Snare"
    case .clap: "Clap"
    case .hat: "Closed Hat"
    case .open: "Open Hat"
    case .tom: "Tom"
    }
  }
}

struct Pattern: Equatable {
  private var masks: [Drum: UInt16]
  private(set) var muted: Set<Drum> = []

  init(kick: [Int], snare: [Int], clap: [Int], hat: [Int], open: [Int], tom: [Int]) {
    let steps: [Drum: [Int]] = [
      .kick: kick, .snare: snare, .clap: clap, .hat: hat, .open: open, .tom: tom,
    ]
    masks = steps.mapValues { row in
      row.reduce(0) { $0 | (1 << ($1 - 1)) }
    }
  }

  var hitCount: Int {
    masks.reduce(0) { $0 + (muted.contains($1.key) ? 0 : $1.value.nonzeroBitCount) }
  }

  func active(_ drum: Drum, _ step: Int) -> Bool {
    (masks[drum] ?? 0) & (1 << step) != 0
  }

  mutating func toggle(_ drum: Drum, _ step: Int) {
    masks[drum, default: 0] ^= 1 << step
  }

  mutating func mute(_ drum: Drum) {
    if !muted.insert(drum).inserted { muted.remove(drum) }
  }

  mutating func clear() {
    masks = masks.mapValues { _ in 0 }
    muted.removeAll()
  }

  /// Shift a single hit per voice, preserving the downbeat, density, and muted tracks.
  mutating func vary() {
    for drum in Drum.allCases where !muted.contains(drum) {
      let steps = (drum == .kick ? 1 : 0)..<16
      guard let from = steps.filter({ active(drum, $0) }).randomElement(),
        let to = steps.filter({ !active(drum, $0) }).randomElement()
      else { continue }
      toggle(drum, from)
      toggle(drum, to)
    }
  }
}

/// The playhead is a discrete sixteenth-note position. A tempo change starts a fresh run;
/// callbacks from canceled runs cannot advance it.
enum Transport: StateMachine {
  struct State: Sendable {
    var run: Attempt?
    var position = 6
    var bpm = 124
  }

  enum Event: Sendable {
    case play, pause, stop
    case adjust(Int)
    case seek(Int)
    case advance(Attempt, Int)
  }

  enum Effect: Sendable, Equatable {
    case schedule(Attempt, Duration)
    case cancel
  }

  static func step(
    state: inout State, sequence: inout AttemptSequence, event: Event
  ) -> Effects<Effect> {
    switch event {
    case .play:
      guard state.run == nil else { return .none }
    case .pause, .stop:
      if case .stop = event { state.position = 0 }
      state.run = nil
      return .one(.cancel)
    case .adjust(let delta):
      let tempo = min(max(state.bpm + min(max(delta, -200), 200), 40), 240)
      guard tempo != state.bpm else { return .none }
      state.bpm = tempo
      guard state.run != nil else { return .none }
    case .seek(let position):
      guard (0..<16).contains(position) else { return .none }
      state.position = position
      guard state.run != nil else { return .none }
    case .advance(let token, let count):
      guard token == state.run, count > 0 else { return .none }
      state.position = (state.position + count % 16) % 16
      return .none
    }
    let token = sequence.next()
    state.run = token
    return .one(.schedule(token, .seconds(15.0 / Double(state.bpm))))
  }
}

@AppActor
@Observable
final class BeatModel {
  private(set) var bank = Bank.a
  private var patterns: [Bank: Pattern] = [:]
  private var history: [Bank: [Pattern]] = [:]
  private var transport = StateMachineRunner<Transport>(initialState: .init())
  @ObservationIgnored private var clockTask: Task<Void, Never>?

  var pattern: Pattern { patterns[bank] ?? bank.preset }
  var canUndo: Bool { history[bank]?.isEmpty == false }
  var position: Int { transport.state.position }
  var tempo: Int { transport.state.bpm }
  var playing: Bool { transport.state.run != nil }

  func select(_ bank: Bank) { self.bank = bank }

  func edit(_ change: (inout Pattern) -> Void) {
    let original = pattern
    var updated = original
    change(&updated)
    guard updated != original else { return }
    history[bank, default: []].append(original)
    if history[bank, default: []].count > 64 { history[bank]?.removeFirst() }
    patterns[bank] = updated
  }

  func undo() {
    if let previous = history[bank]?.popLast() { patterns[bank] = previous }
  }

  func send(_ event: Transport.Event) {
    let effects = transport.send(event)
    effects.forEachEffect { effect in
      clockTask?.cancel()
      clockTask = nil
      guard case .schedule(let token, let period) = effect else { return }
      clockTask = Task { @AppActor [weak self] in
        let origin = ContinuousClock.now
        var elapsed = 0
        while !Task.isCancelled {
          let deadline = origin + period * (elapsed + 1)
          do {
            try await Task.sleep(until: deadline, clock: .continuous)
          } catch { return }
          guard let self else { return }
          // Wake on the absolute grid, skipping missed frames rather than accumulating drift.
          let ticks = Int(origin.duration(to: .now) / period)
          self.send(.advance(token, ticks - elapsed))
          elapsed = ticks
        }
      }
    }
  }
}
