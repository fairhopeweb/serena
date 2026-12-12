private import SerenaRuntime
internal import SerenaUI

/// A commit can replace handlers while leaving every visible node unchanged. Bind the
/// revision to the host's commit, not the encoded tree, frame counter, or RPC connection.
internal struct InspectorTreeRevision {
  let windowID: String
  let token: String
  let pending: Bool
  private let closing: Bool

  @AppActor
  init(_ host: SerenaAppHost<some View>) {
    windowID = host.inspectionWindowID
    token = "\(windowID):\(host.session.commitCount)"
    pending = host.hasPendingSemanticChanges
    closing = host.isCloseRequested
  }

  func validate(_ expected: JSONValue?) throws {
    if closing { throw rejection("windowClosed", recovery: "Reconnect to a live window") }
    guard let expected else { return }
    guard let value = expected.stringValue, !value.isEmpty else {
      throw JSONRPCError.makeInvalidParams(
        "Parameter 'expectedRevision' must be a non-empty string"
      )
    }
    guard !pending, value == token else {
      throw rejection(
        pending ? "pendingChanges" : "staleRevision", recovery: "Wait for changes to settle"
      )
    }
  }

  private func rejection(_ reason: String, recovery: String) -> JSONRPCError {
    JSONRPCError(
      code: JSONRPCError.staleRevision,
      message: "Action rejected (\(reason)). \(recovery), then call tree.dump "
        + "(serena_tree_dump), check the target, and use its semanticRevision as expectedRevision.",
      data: .object([
        "reason": .string(reason), "refreshMethod": .string("tree.dump"),
        "refreshTool": .string("serena_tree_dump"),
      ])
    )
  }
}
