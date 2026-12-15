/// Thread-0 service owned by one desktop session.
package protocol AppBadgeDriver: Sendable {
  func setBadge(_ label: String?)
  func shutdown()
}
