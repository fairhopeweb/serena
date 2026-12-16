/// The desktop worker paces input bursts without submitting unchanged frames between
/// samples. Gesture timeouts and indicator transitions remain driven by the display clock.
package enum RenderFrameDemand: Equatable, Sendable {
  case idle
  case nativeInput
  case deadline(Double)
  case animation

  package var requiresTick: Bool {
    switch self {
    case .idle, .nativeInput: false
    case .deadline, .animation: true
    }
  }

  internal mutating func wake(by deadline: Double) {
    if case .deadline(let earlier) = self, earlier <= deadline { return }
    self = .deadline(deadline)
  }
}
