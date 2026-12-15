private import SerenaCore
private import SerenaInspector

/// Codesign, notarization and Gatekeeper checks share one scoped identity and command runner.
internal struct MacOSSigning: Sendable {
  internal let options: PackageOptions
  internal var timeout: Duration = .seconds(60)
  internal var retryDelay: Duration = .seconds(5)
  internal var command:
    @Sendable (String, [String]) async throws(PackageError) ->
      PackageCommandOutput = { (name, arguments) async throws(PackageError) in
        try await PackageCommandRunner.runAllowingFailure(name, arguments: arguments)
      }

  internal func sign(
    _ path: String, entitlements: String? = nil, preserve: Bool = false, image: Bool = false
  ) async throws(PackageError) {
    var args = ["--force"]
    if let keychain = options.keychainPath { args += ["--keychain", keychain] }
    let identity: String
    switch options.sign {
    case .none: return
    case .adHoc: identity = "-"
    case .localDevelopment(let local):
      identity = local
      args.append("--timestamp=none")
    case .identity(let developer):
      identity = developer
      if !image { args += ["--options", "runtime"] }
      args.append("--timestamp")
    }
    if let entitlements {
      args += ["--entitlements", entitlements]
    } else if preserve {
      args.append("--preserve-metadata=entitlements")
    }
    args += ["--sign", identity, path]
    for attempt in 1...4 {
      let result = try await codesign(args)
      if result.succeeded { return }
      let detail = (result.stderr + "\n" + result.stdout).trimmingASCIIWhitespace()
      guard case .identity = options.sign, attempt < 4, detail.lowercased().contains("timestamp")
      else {
        throw .commandFailed(
          command: "codesign \(path)", status: result.statusDescription, stderr: detail)
      }
      do {
        try await Task.sleep(for: retryDelay)
      } catch {
        throw .commandFailed(command: "codesign", status: "cancelled", stderr: path)
      }
    }
  }

  internal func verify(_ path: String, expectedTeamID: String? = nil) async throws(PackageError) {
    let check = try await codesign(["--verify", "--strict", "--verbose=1", path])
    guard check.succeeded else {
      throw .commandFailed(
        command: "codesign --verify \(path)", status: check.statusDescription, stderr: check.stderr)
    }
    guard let expectedTeamID else { return }
    // codesign -d selects just the host slice by default. Verify every vendor architecture.
    let lipo = try await command("lipo", ["-archs", path])
    let slices = lipo.stdout.split(whereSeparator: \.isWhitespace).map(String.init)
    guard lipo.succeeded, !slices.isEmpty else {
      throw .verificationFailed(reason: "Cannot read architectures for '\(path)'")
    }
    for arch in slices {
      let output = try await codesign(["--architecture", arch, "-dv", path])
      let teams = (output.stderr + "\n" + output.stdout).split(separator: "\n")
        .filter { $0.hasPrefix("TeamIdentifier=") }
      guard output.succeeded, teams == ["TeamIdentifier=\(expectedTeamID)"] else {
        throw .verificationFailed(
          reason: "'\(path)' (\(arch)) must be signed by team \(expectedTeamID)")
      }
    }
  }

  /// Subprocess tears down the child on cancellation, including a blocked keychain prompt.
  private func codesign(_ args: [String]) async throws(PackageError) -> PackageCommandOutput {
    do {
      return try await withThrowingTaskGroup(of: PackageCommandOutput.self) { group in
        group.addTask { try await command("codesign", args) }
        group.addTask {
          try await Task.sleep(for: timeout)
          throw PackageError.commandFailed(
            command: "codesign", status: "timeout", stderr: args.last ?? "")
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw CancellationError() }
        return first
      }
    } catch let failure as PackageError {
      throw failure
    } catch {
      throw .commandFailed(command: "codesign", status: "cancelled", stderr: args.last ?? "")
    }
  }

  internal func notarize(_ artifact: String, app: String? = nil) async throws(PackageError) {
    guard options.notarizing else { return }
    let zip =
      PackageFileSystem.makeTemporaryPath(
        in: options.outputDirectory, prefix: "notarize") + ".zip"
    let standalone = options.format == .app
    defer { if standalone { try? PackageFileSystem.removeItemIfExists(at: zip) } }
    if standalone {
      try await run("ditto", ["-c", "-k", "--keepParent", artifact, zip])
    }
    try await submit(standalone ? zip : artifact)
    let outputs = [artifact] + (app.map { [$0] } ?? [])
    for target in outputs {
      try await run("xcrun", ["stapler", "staple", target])
      try await run("xcrun", ["stapler", "validate", target])
    }
    for target in outputs {
      let type: [String]
      if target.hasSuffix(".dmg") {
        type = ["open", "--context", "context:primary-signature"]
      } else {
        type = [target.hasSuffix(".pkg") ? "install" : "exec"]
      }
      try await run("spctl", ["--assess", "-vv", "--type"] + type + [target])
    }
  }

  private func submit(_ path: String) async throws(PackageError) {
    var auth: [String]
    if let profile = options.notarizeProfile {
      auth = ["--keychain-profile", profile]
      if let keychain = options.keychainPath { auth += ["--keychain", keychain] }
    } else if let key = options.notarizeKey, let id = options.notarizeKeyID,
      let issuer = options.notarizeIssuer
    {
      auth = ["--key", key, "--key-id", id, "--issuer", issuer]
    } else {
      throw .invalidConfiguration("Missing notarization credentials")
    }
    let submission = try await command(
      "xcrun",
      ["notarytool", "submit", path] + auth + [
        "--wait", "--timeout", "30m", "--output-format", "json",
      ]
    )
    let response = try? JSONValue.parse(submission.stdout)
    let id = response?["id"]?.stringValue
    let status = response?["status"]?.stringValue
    guard submission.succeeded, status == "Accepted", id?.isEmpty == false else {
      var details = submission.stderr + "\n" + submission.stdout
      if let id, (try? PackageOptions.validateSafeToken(id, field: "submission ID")) != nil,
        let log = try? await command("xcrun", ["notarytool", "log", id] + auth)
      {
        details += "\n" + log.stdout + "\n" + log.stderr
      }
      throw .commandFailed(
        command: "notarytool submit \(path)", status: status ?? submission.statusDescription,
        stderr: details.trimmingASCIIWhitespace())
    }
  }

  private func run(_ name: String, _ arguments: [String]) async throws(PackageError) {
    let result = try await command(name, arguments)
    guard result.succeeded else {
      throw .commandFailed(
        command: ([name] + arguments).joined(separator: " "), status: result.statusDescription,
        stderr: result.stderr.isEmpty ? result.stdout : result.stderr)
    }
  }
}
