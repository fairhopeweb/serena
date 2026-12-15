import MainActorSDKFixture
import Observation
import Serena
import Testing

/// Presentation model on `@AppActor` that calls an unmodified `@MainActor` SDK asynchronously
/// with `Sendable` values and request-token fencing.
@AppActor
@Observable
private final class Profile {
  private(set) var name = ""
  private var request = 0

  func reload(from sdk: ExternalAccountSDK) async throws {
    AppActor.preconditionIsolated()
    request += 1
    let token = request
    let value = try await sdk.displayName()
    AppActor.preconditionIsolated()
    try Task.checkCancellation()
    guard request == token else { return }
    name = value
  }

  func applyDeliveredName(_ value: String) {
    AppActor.preconditionIsolated()
    request += 1
    name = value
  }
}

private struct ProfileView: View {
  let profile: Profile

  var body: some View {
    AppActor.preconditionIsolated()
    return VStack(alignment: .leading, spacing: 6) {
      Text(profile.name)
        .id("profile-name")
    }
    .id("profile-root")
    .accessibilityLabel("Account profile")
  }
}

@Suite("Zero-Serena @MainActor SDK consumer boundary")
struct MainActorSDKBoundaryTests {
  @Test("Real suspension and background reply update @AppActor Profile and View")
  @AppActor
  func suspendedBackgroundReplyUpdatesProfileAndView() async throws {
    AppActor.preconditionIsolated()
    let sdk = await MainActor.run {
      MainActor.preconditionIsolated()
      return ExternalAccountSDK(initialName: "Ada")
    }
    let profile = Profile()
    let host = await SerenaAppHost.start(
      root: ProfileView(profile: profile), width: 320, height: 120
    )
    _ = await host.commit()
    #expect(host.semanticTree.node(forKey: "profile-name")?.label == "")

    let gate = SDKReplyGate()
    await MainActor.run { sdk.enqueueGate(gate) }
    let reload = Task { @AppActor in
      try await profile.reload(from: sdk)
    }
    await gate.waitUntilArrived()

    #expect(await sdk.activeRequestCount == 1)
    #expect(profile.name.isEmpty)

    let backgroundReply = Task.detached {
      gate.resolve(.success("Ada Lovelace"))
    }
    await backgroundReply.value
    try await reload.value

    AppActor.preconditionIsolated()
    #expect(profile.name == "Ada Lovelace")
    #expect(await sdk.cachedName == "Ada Lovelace")
    #expect(await sdk.activeRequestCount == 0)
    #expect(await sdk.backgroundFetchCount == 1)

    _ = await host.commit()
    #expect(host.semanticTree.node(forKey: "profile-name")?.label == "Ada Lovelace")

    // Verify a plain awaited call also suspends through the background fetch path.
    await MainActor.run { sdk.enqueueValue("Grace Hopper") }
    try await profile.reload(from: sdk)
    #expect(profile.name == "Grace Hopper")
    #expect(await sdk.backgroundFetchCount == 2)
    _ = await host.commit()
    #expect(host.semanticTree.node(forKey: "profile-name")?.label == "Grace Hopper")
  }

  @Test("Delayed @MainActor SDK delivery preserves isolation and reaches @AppActor")
  @AppActor
  func delayedMainActorDelivery() async {
    let sdk = await MainActor.run { ExternalAccountSDK(initialName: "Ada") }
    let profile = Profile()

    let delivered = await withCheckedContinuation { continuation in
      Task { @MainActor in
        sdk.scheduleDelayedDelivery(value: "Katherine Johnson", after: .milliseconds(10)) {
          value in
          MainActor.preconditionIsolated()
          continuation.resume(returning: value)
        }
      }
    }

    AppActor.preconditionIsolated()
    profile.applyDeliveredName(delivered)
    #expect(profile.name == "Katherine Johnson")
    #expect(await sdk.deliveredCallbacks == ["Katherine Johnson"])
    #expect(await sdk.cachedName == "Katherine Johnson")
  }

  @Test("Out-of-order replies are dropped by stale-reply token fencing")
  @AppActor
  func staleReplyTokenFencingDropsOutOfOrderCompletion() async throws {
    let sdk = await MainActor.run { ExternalAccountSDK(initialName: "Initial") }
    let profile = Profile()
    let olderGate = SDKReplyGate()
    let newerGate = SDKReplyGate()
    await MainActor.run {
      sdk.enqueueGate(olderGate)
      sdk.enqueueGate(newerGate)
    }

    let first = Task { @AppActor in
      try await profile.reload(from: sdk)
    }
    await olderGate.waitUntilArrived()

    let second = Task { @AppActor in
      try await profile.reload(from: sdk)
    }
    await newerGate.waitUntilArrived()
    #expect(await sdk.activeRequestCount == 2)

    let completeNewer = Task.detached {
      newerGate.resolve(.success("Newer Profile"))
    }
    await completeNewer.value
    try await second.value
    #expect(profile.name == "Newer Profile")

    let completeOlder = Task.detached {
      olderGate.resolve(.success("Stale Profile"))
    }
    await completeOlder.value
    try await first.value

    AppActor.preconditionIsolated()
    #expect(profile.name == "Newer Profile")
    #expect(await sdk.requestCount == 2)
    #expect(await sdk.activeRequestCount == 0)
  }

  @Test("SDK error propagation and task cancellation leave prior @AppActor state intact")
  @AppActor
  func errorPropagationAndCooperativeCancellation() async throws {
    let sdk = await MainActor.run { ExternalAccountSDK(initialName: "Stable User") }
    let profile = Profile()
    try await profile.reload(from: sdk)
    #expect(profile.name == "Stable User")

    let failingGate = SDKReplyGate()
    await MainActor.run { sdk.enqueueGate(failingGate) }
    let failingTask = Task { @AppActor in
      try await profile.reload(from: sdk)
    }
    await failingGate.waitUntilArrived()
    let reject = Task.detached {
      failingGate.resolve(.failure(.fetchFailed("upstream-offline")))
    }
    await reject.value
    await #expect(throws: ExternalAccountSDK.SDKError.fetchFailed("upstream-offline")) {
      try await failingTask.value
    }
    #expect(profile.name == "Stable User")
    #expect(await sdk.activeRequestCount == 0)

    let cancelledGate = SDKReplyGate()
    await MainActor.run { sdk.enqueueGate(cancelledGate) }
    let cancelledTask = Task { @AppActor in
      try await profile.reload(from: sdk)
    }
    await cancelledGate.waitUntilArrived()
    cancelledTask.cancel()
    await #expect(throws: CancellationError.self) {
      try await cancelledTask.value
    }
    #expect(profile.name == "Stable User")
    #expect(await sdk.activeRequestCount == 0)
    #expect(await sdk.cancelledRequestCount == 1)

    let scheduled = await MainActor.run {
      sdk.scheduleDelayedDelivery(value: "Cancelled Delivery", after: .seconds(30)) { _ in }
    }
    scheduled.cancel()
    await scheduled.value
    #expect(await sdk.deliveredCallbacks.isEmpty)
  }

  @Test("MainThreadBridge declines work outside a live desktop session with .inactive")
  @AppActor
  func mainThreadBridgeInactiveOutsideLiveSession() async {
    let session: MainThreadBridge.Session? = MainThreadBridge.currentSession
    let captured = await Task.detached { session?.run {} }.value
    #expect(captured == nil)
    let response = try? await session?.runAsync { 42 }
    #expect(response == nil)

    let accepted = MainThreadBridge.run {
      Issue.record("MainThreadBridge.run must not invoke closures outside a live session")
    }
    #expect(!accepted)

    await #expect(throws: MainThreadBridge.Error.inactive) {
      try await MainThreadBridge.runAsync {
        Issue.record("MainThreadBridge.runAsync must not invoke closures outside a live session")
        return 42
      }
    }

    // Exhaustive switch proves `.inactive` is the sole public `MainThreadBridge.Error` case.
    let error: MainThreadBridge.Error = .inactive
    switch error {
    case .inactive:
      break
    }
  }
}
