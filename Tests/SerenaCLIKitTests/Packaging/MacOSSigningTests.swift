import Synchronization
import Testing

@testable import SerenaCLIKit

@Suite("macOS signing and notarization")
struct MacOSSigningTests {
  private final class Recorder: Sendable {
    private let calls = Mutex<[[String]]>([])

    var commands: [[String]] { calls.withLock { $0 } }

    func record(_ name: String, _ args: [String]) {
      calls.withLock { $0.append([name] + args) }
    }
  }

  private static func result(
    stdout: String = "", stderr: String = "", success: Bool = true
  ) -> PackageCommandOutput {
    PackageCommandOutput(
      stdout: stdout, stderr: stderr, succeeded: success, statusDescription: success ? "0" : "1")
  }

  @Test("Explicit local identity selects the scoped keychain without a remote timestamp")
  func localSigning() async throws {
    let options = try PackageOptions.parse([
      "--format", "app", "--local-dev-identity", "Local Signing", "--keychain", "Local.keychain-db",
    ])
    #expect(options.sign == .localDevelopment("Local Signing"))
    let recorder = Recorder()
    let signer = MacOSSigning(options: options) { name, arguments in
      recorder.record(name, arguments)
      return Self.result()
    }
    try await signer.sign("Service.xpc", preserve: true)
    try await signer.sign("runner", entitlements: "Runner.plist")
    try await signer.sign("App.app")
    #expect(
      recorder.commands.first == [
        "codesign", "--force", "--keychain", "Local.keychain-db", "--timestamp=none",
        "--preserve-metadata=entitlements", "--sign", "Local Signing", "Service.xpc",
      ])
    #expect(recorder.commands[1].contains("Runner.plist"))
    #expect(!recorder.commands.joined().contains("--deep"))
    #expect(!recorder.commands.joined().contains("--timestamp"))
  }

  @Test(
    "Conflicting credentials and partial credentials are rejected",
    arguments: [
      ["--local-dev-identity", "Local", "--sign", "Other"],
      ["--local-dev-identity", "Local", "--notarize-profile", "prod"],
      ["--notarize-key", "key"],
      ["--notarize-key", "key", "--notarize-key-id", "id"],
      ["--notarize-issuer", "issuer"],
      ["--keychain", " -bad"],
      [
        "--notarize-key", "key", "--notarize-key-id", "id", "--notarize-issuer", "issuer",
        "--notarize-profile", "prod",
      ],
    ])
  func credentials(_ arguments: [String]) {
    #expect(throws: PackageError.self) { try PackageOptions.parse(arguments) }
  }

  @Test("Only timestamp service failures get four attempts")
  func retries() async throws {
    let options = PackageOptions(sign: .identity("Test"))
    for (detail, attempts) in [("A timestamp was expected but was not found", 4), ("bad key", 1)] {
      let recorder = Recorder()
      let signer = MacOSSigning(options: options, retryDelay: .zero) { name, args in
        recorder.record(name, args)
        return Self.result(stderr: detail, success: false)
      }
      await #expect(throws: PackageError.self) { try await signer.sign("App.app") }
      #expect(recorder.commands.count == attempts)
    }
    let recorder = Recorder()
    let signer = MacOSSigning(options: options, retryDelay: .zero) { name, args in
      recorder.record(name, args)
      return recorder.commands.count == 1
        ? Self.result(stderr: "timestamp server error", success: false) : Self.result()
    }
    try await signer.sign("Demo.dmg", image: true)
    #expect(recorder.commands.count == 2)
    #expect(recorder.commands[0].contains("--timestamp"))
  }

  @Test("A blocked codesign is cancelled on timeout")
  func timeout() async {
    let signer = MacOSSigning(options: PackageOptions(sign: .adHoc), timeout: .milliseconds(10)) {
      _, _ in
      try? await Task.sleep(for: .seconds(5))
      return Self.result()
    }
    await #expect(
      throws: PackageError.commandFailed(
        command: "codesign", status: "timeout", stderr: "App.app")
    ) {
      try await signer.sign("App.app")
    }
  }

  @Test("Upstream TeamIdentifier is an exact line and the signature must verify")
  func upstream() async throws {
    let expected = "HX7739G8FX"
    let recorder = Recorder()
    let signer = MacOSSigning(options: PackageOptions()) { name, args in
      recorder.record(name, args)
      if name == "lipo" { return Self.result(stdout: "arm64 x86_64") }
      if args.last == "mixed", args.contains("x86_64") {
        return Self.result(stderr: "TeamIdentifier=INVALID\n")
      }
      return Self.result(stderr: "TeamIdentifier=\(expected)\n", success: args.last != "bad")
    }
    try await signer.verify("node", expectedTeamID: expected)
    #expect(
      recorder.commands == [
        ["codesign", "--verify", "--strict", "--verbose=1", "node"], ["lipo", "-archs", "node"],
        ["codesign", "--architecture", "arm64", "-dv", "node"],
        ["codesign", "--architecture", "x86_64", "-dv", "node"],
      ])
    await #expect(throws: PackageError.self) {
      try await signer.verify("node", expectedTeamID: "HX7739")
    }
    await #expect(throws: PackageError.self) {
      try await signer.verify("mixed", expectedTeamID: expected)
    }
    await #expect(throws: PackageError.self) {
      try await signer.verify("bad", expectedTeamID: expected)
    }
  }

  @Test("One API-key submission staples and validates both outputs before Gatekeeper checks")
  func singleSubmission() async throws {
    let options = try PackageOptions.parse([
      "--sign", "Test", "--format", "dmg", "--notarize-key", "Key.p8",
      "--notarize-key-id", "KEYID", "--notarize-issuer", "issuer",
    ])
    let recorder = Recorder()
    let signer = MacOSSigning(options: options) { name, args in
      recorder.record(name, args)
      return Self.result(stdout: #"{"status":"Accepted","id":"abc"}"#)
    }
    try await signer.notarize("Demo.dmg", app: "Demo.app")
    #expect(
      recorder.commands == [
        [
          "xcrun", "notarytool", "submit", "Demo.dmg", "--key", "Key.p8", "--key-id", "KEYID",
          "--issuer", "issuer", "--wait", "--timeout", "30m", "--output-format", "json",
        ],
        ["xcrun", "stapler", "staple", "Demo.dmg"],
        ["xcrun", "stapler", "validate", "Demo.dmg"],
        ["xcrun", "stapler", "staple", "Demo.app"],
        ["xcrun", "stapler", "validate", "Demo.app"],
        [
          "spctl", "--assess", "-vv", "--type", "open", "--context", "context:primary-signature",
          "Demo.dmg",
        ],
        ["spctl", "--assess", "-vv", "--type", "exec", "Demo.app"],
      ])
  }

  @Test("Rejections retrieve the submission log even on a nonzero exit", arguments: [true, false])
  func rejection(success: Bool) async {
    let options = PackageOptions(
      format: .dmg, sign: .identity("Test"), notarizeProfile: "release", keychainPath: "ci.keychain"
    )
    let recorder = Recorder()
    let signer = MacOSSigning(options: options) { name, args in
      recorder.record(name, args)
      if args.contains("log") { return Self.result(stdout: "bad helper entitlements") }
      return Self.result(stdout: #"{"status":"Invalid","id":"123"}"#, success: success)
    }
    do {
      try await signer.notarize("Demo.dmg", app: "Demo.app")
      Issue.record("Invalid submission was accepted")
    } catch {
      #expect(error.description.contains("bad helper entitlements"))
    }
    #expect(recorder.commands.count == 2)
    #expect(
      recorder.commands.last == [
        "xcrun", "notarytool", "log", "123", "--keychain-profile", "release",
        "--keychain", "ci.keychain",
      ])
  }
}
