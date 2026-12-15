private import Synchronization

/// A spoken message for the active desktop accessibility session.
public struct AccessibilityAnnouncement: Sendable, Equatable {
  public enum Priority: Int, Sendable, Equatable {
    case low = 10
    case medium = 50
    case high = 90
  }

  package let text: String
  package let priority: Priority
  private static let recipients = Mutex<[ObjectIdentifier: @Sendable (Self) -> Void]>([:])

  /// Posts localized text to the active screen reader. High priority can interrupt speech.
  public static func post(_ text: String, priority: Priority = .medium) {
    guard !text.isEmpty, !text.utf8.contains(0) else { return }
    let announcement = Self(text: text, priority: priority)
    let handlers = recipients.withLock { Array($0.values) }
    for send in handlers { send(announcement) }
  }

  /// One bounded mailbox per desktop run. Never invoke the user or OS callback under a lock.
  package final class Mailbox: Sendable {
    private let items = Mutex<[AccessibilityAnnouncement]>([])

    package init(wake: @escaping @Sendable () -> Void) {
      AccessibilityAnnouncement.recipients.withLock { recipients in
        recipients[ObjectIdentifier(self)] = { [weak self] item in
          guard let self else { return }
          self.items.withLock {
            if $0.count == 64 { $0.removeFirst() }
            $0.append(item)
          }
          wake()
        }
      }
    }

    deinit {
      _ = AccessibilityAnnouncement.recipients.withLock {
        $0.removeValue(forKey: ObjectIdentifier(self))
      }
    }

    package func drain() -> [AccessibilityAnnouncement] {
      items.withLock {
        var result: [AccessibilityAnnouncement] = []
        swap(&$0, &result)
        return result
      }
    }
  }
}
