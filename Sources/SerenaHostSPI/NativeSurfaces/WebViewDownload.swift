private import SerenaCore
private import Synchronization

#if canImport(FoundationEssentials)
  public import FoundationEssentials
#else
  public import Foundation
#endif

private enum WebViewDownloadMachine: StateMachine {
  struct Destination: Sendable {
    let partial: URL
    let final: URL
  }
  enum State: Sendable {
    case pending
    case downloading(Destination)
    case terminal
  }
  enum Event: Sendable {
    case start(Destination)
    case finish
    case cancel
    case fail
  }
  enum Effect: Sendable {
    case write(URL)
    case publish(Destination)
    case remove(URL)
    case cancel(URL?)
  }

  static func step(
    state: inout State, sequence _: inout AttemptSequence, event: Event
  ) -> Effects<Effect> {
    switch (state, event) {
    case (.pending, .start(let target)):
      state = .downloading(target)
      return .one(.write(target.partial))
    case (.downloading(let target), .finish):
      state = .terminal
      return .one(.publish(target))
    case (.pending, .cancel):
      state = .terminal
      return .one(.cancel(nil))
    case (.downloading(let target), .cancel):
      state = .terminal
      return .one(.cancel(target.partial))
    case (.downloading(let target), .fail):
      state = .terminal
      return .one(.remove(target.partial))
    case (.pending, .fail):
      state = .terminal
      return .none
    default: return .none
    }
  }
}

/// A pending or running download. Canceling never removes the user's final destination.
public final class WebViewDownload: Sendable {
  public let response: WebViewNavigationResponse
  private let machine = Mutex(StateMachineRunner<WebViewDownloadMachine>(initialState: .pending))
  package typealias Stop = @Sendable (@escaping @Sendable () -> Void) -> Void
  private let stop: Stop

  package init(response: WebViewNavigationResponse, stop: @escaping Stop) {
    self.response = response
    self.stop = stop
  }

  public func cancel() {
    if case .one(.cancel(let path)) = machine.withLock({ $0.send(.cancel) }) {
      // WebKit can create the destination after cancellation is requested. Remove the partial
      // only once the native writer confirms that it has stopped.
      stop {
        if let path { try? FileManager.default.removeItem(at: path) }
      }
    }
  }

  package func start(at url: URL) -> URL? {
    guard url.isFileURL, !FileManager.default.fileExists(atPath: url.path) else { return nil }
    let partial = url.deletingLastPathComponent().appendingPathComponent(
      ".serena-\(UUID().uuidString).part"
    )
    let event = WebViewDownloadMachine.Event.start(.init(partial: partial, final: url))
    guard case .one(.write(let path)) = machine.withLock({ $0.send(event) }) else { return nil }
    return path
  }

  package func finish() {
    if case .one(.publish(let target)) = machine.withLock({ $0.send(.finish) }) {
      do { try FileManager.default.moveItem(at: target.partial, to: target.final) } catch {
        try? FileManager.default.removeItem(at: target.partial)
      }
    }
  }

  package func fail() {
    if case .one(.remove(let path)) = machine.withLock({ $0.send(.fail) }) {
      try? FileManager.default.removeItem(at: path)
    }
  }
}
