#if os(macOS)
  private import AppKit
  package import SerenaHostSPI
  private import Synchronization
  private import UserNotifications

  /// Pure-Swift macOS `UNUserNotificationCenter` driver that guards unbundled CLI/test executables
  /// (returning `.unbundledExecutable` without triggering `NSInternalInconsistencyException`),
  /// maintains a bounded category registry, and delivers action responses with wake outside lock.
  @safe
  package final class MacOSNotificationDriver: OSNotificationDriver, Sendable {
    private static let ringCapacity: Int = 128
    private static let maxCategories: Int = 64

    private struct Storage: Sendable {
      var responses: [OSNotificationResponse] = []
      var wake: (@Sendable () -> Void)?
      var isDestroyed: Bool = false
      var attachedDelegate: Bool = false
      var categoriesByID: [String: [OSNotificationAction]] = [:]
      var categoryOrder: [String] = []
    }

    private final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
      let storage = Mutex(Storage())

      func pushResponse(_ response: OSNotificationResponse) {
        let wake: (@Sendable () -> Void)? = storage.withLock { current in
          guard !current.isDestroyed else { return nil }
          if current.responses.count >= MacOSNotificationDriver.ringCapacity {
            current.responses.removeFirst()
          }
          current.responses.append(response)
          return current.wake
        }
        wake?()
      }

      func upsertCategory(
        id categoryID: String,
        actions: [OSNotificationAction]
      ) -> Set<UNNotificationCategory> {
        let snapshot: [String: [OSNotificationAction]] = storage.withLock { current in
          guard !current.isDestroyed else { return [:] }
          if current.categoriesByID[categoryID] == nil {
            while current.categoryOrder.count >= MacOSNotificationDriver.maxCategories {
              let evicted = current.categoryOrder.removeFirst()
              current.categoriesByID.removeValue(forKey: evicted)
            }
            current.categoryOrder.append(categoryID)
          }
          current.categoriesByID[categoryID] = actions
          return current.categoriesByID
        }
        var built: Set<UNNotificationCategory> = []
        built.reserveCapacity(snapshot.count)
        for (catID, catActions) in snapshot {
          var unActions: [UNNotificationAction] = []
          unActions.reserveCapacity(catActions.count)
          for act in catActions where !act.id.isEmpty && !act.title.isEmpty {
            switch act.style {
            case .button:
              unActions.append(
                UNNotificationAction(identifier: act.id, title: act.title, options: [])
              )
            case .textInput(let btn, let ph):
              unActions.append(
                UNTextInputNotificationAction(
                  identifier: act.id,
                  title: act.title,
                  options: [],
                  textInputButtonTitle: btn.isEmpty ? "Send" : btn,
                  textInputPlaceholder: ph
                )
              )
            }
          }
          built.insert(
            UNNotificationCategory(
              identifier: catID,
              actions: unActions,
              intentIdentifiers: [],
              options: [.customDismissAction]
            )
          )
        }
        return built
      }

      nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        willPresent _: UNNotification,
        withCompletionHandler completionHandler:
          @escaping (UNNotificationPresentationOptions) -> Void
      ) {
        completionHandler([.banner, .list, .sound])
      }

      nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
      ) {
        let nid = response.notification.request.identifier
        let aid = response.actionIdentifier
        let userText: String? = (response as? UNTextInputNotificationResponse)?.userText
        pushResponse(
          OSNotificationResponse(notificationID: nid, actionID: aid, userText: userText)
        )
        completionHandler()
      }
    }

    private let delegate = NotificationDelegate()

    package init() {
      if Self.checkIsBundledApp() {
        UNUserNotificationCenter.current().delegate = delegate
        delegate.storage.withLock { $0.attachedDelegate = true }
      }
    }

    deinit {
      shutdown()
    }

    /// Returns `true` only when executing inside a signed/packaged `.app` bundle with a bundle ID.
    package var isBundledApp: Bool {
      Self.checkIsBundledApp()
    }

    private static func checkIsBundledApp() -> Bool {
      let bundle = Bundle.main
      guard let id = bundle.bundleIdentifier, !id.isEmpty else { return false }
      return bundle.bundleURL.pathExtension == "app"
    }

    package func setWakeForTesting(_ wake: (@Sendable () -> Void)?) {
      delegate.storage.withLock { current in
        guard !current.isDestroyed else { return }
        current.wake = wake
      }
    }

    @discardableResult
    package func simulateResponseForTesting(
      notificationID: String,
      actionID: String,
      userText: String? = nil
    ) -> Bool {
      guard !notificationID.isEmpty && !actionID.isEmpty else { return false }
      let alive = delegate.storage.withLock { !$0.isDestroyed }
      guard alive else { return false }
      delegate.pushResponse(
        OSNotificationResponse(
          notificationID: notificationID, actionID: actionID, userText: userText
        )
      )
      return true
    }

    package func registerCategoryForTesting(_ spec: OSNotificationSpec) -> Int {
      let catID = spec.categoryID.flatMap { $0.isEmpty ? nil : $0 } ?? spec.id
      guard !catID.isEmpty else { return 0 }
      return delegate.upsertCategory(id: catID, actions: spec.actions).count
    }

    package func post(
      _ spec: OSNotificationSpec,
      wake: (@Sendable () -> Void)?
    ) async -> OSNotificationDeliveryStatus {
      if let wake {
        delegate.storage.withLock { current in
          if !current.isDestroyed { current.wake = wake }
        }
      }
      guard isBundledApp else { return .unbundledExecutable }
      guard !spec.id.isEmpty && !spec.title.isEmpty else {
        return .failed("Notification id and title must be non-empty")
      }
      let center = UNUserNotificationCenter.current()
      do {
        let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
        guard granted else { return .permissionDenied }
      } catch {
        return .failed("Notification authorization failed: \(error)")
      }

      let content = UNMutableNotificationContent()
      content.title = spec.title
      if let subtitle = spec.subtitle, !subtitle.isEmpty {
        content.subtitle = subtitle
      }
      if !spec.body.isEmpty {
        content.body = spec.body
      }
      content.sound = .default

      if !spec.actions.isEmpty {
        let catID = spec.categoryID.flatMap { $0.isEmpty ? nil : $0 } ?? spec.id
        let categories = delegate.upsertCategory(id: catID, actions: spec.actions)
        center.setNotificationCategories(categories)
        content.categoryIdentifier = catID
      } else if let catID = spec.categoryID, !catID.isEmpty {
        content.categoryIdentifier = catID
      }

      let request = UNNotificationRequest(identifier: spec.id, content: content, trigger: nil)
      do {
        try await center.add(request)
        return .delivered
      } catch {
        return .failed("macOS notification delivery failed: \(error)")
      }
    }

    package func drainResponses() -> [OSNotificationResponse] {
      delegate.storage.withLock { current in
        guard !current.responses.isEmpty else { return [] }
        var drained: [OSNotificationResponse] = []
        swap(&drained, &current.responses)
        return drained
      }
    }

    package func shutdown() {
      let detach = delegate.storage.withLock { current -> Bool in
        current.isDestroyed = true
        current.wake = nil
        current.responses.removeAll(keepingCapacity: false)
        current.categoriesByID.removeAll(keepingCapacity: false)
        current.categoryOrder.removeAll(keepingCapacity: false)
        let wasAttached = current.attachedDelegate
        current.attachedDelegate = false
        return wasAttached
      }
      if detach && Self.checkIsBundledApp() {
        let center = UNUserNotificationCenter.current()
        if center.delegate === delegate {
          center.delegate = nil
        }
      }
    }
  }
#endif
