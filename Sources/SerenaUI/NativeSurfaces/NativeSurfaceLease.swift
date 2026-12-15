internal import SerenaHostSPI
private import Synchronization

/// A copied placement batch may outlive the binding it was prepared for. Admit each
/// operation separately, so a retired entry can never start a new driver call.
internal final class NativeSurfaceLease: Sendable {
  private struct State: Sendable {
    var users = 0
    var retired = false
    var completion: (@Sendable () -> Void)?
  }
  private let state = Mutex(State())

  func use(_ operation: () -> Void) {
    let admitted = state.withLock {
      guard !$0.retired else { return false }
      $0.users += 1
      return true
    }
    guard admitted else { return }
    operation()
    let completion = state.withLock { current -> (@Sendable () -> Void)? in
      current.users -= 1
      guard current.users == 0 else { return nil }
      let pending = current.completion
      current.completion = nil
      return pending
    }
    completion?()
  }

  /// Called under the binding table lock. Return true when the caller can dismantle
  /// synchronously after unlocking, otherwise the last user owns the completion.
  func retire(afterUse: @escaping @Sendable () -> Void) -> Bool {
    state.withLock {
      $0.retired = true
      guard $0.users != 0 else { return true }
      $0.completion = afterUse
      return false
    }
  }
}
