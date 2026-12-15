#if os(macOS) || os(Linux)
  import Subprocess
  import Testing

  #if canImport(FoundationEssentials)
    private import FoundationEssentials
  #else
    private import Foundation
  #endif

  extension MainActorSDKBoundaryTests {
    private static let explicitIsolationPositiveSource = """
      import Observation

      @globalActor
      actor AppActor {
        static let shared = AppActor()
      }

      protocol View: SendableMetatype {
        associatedtype Body: View
        @AppActor var body: Body { get }
      }

      struct Text: View {
        let content: String
        @AppActor var body: Text { self }
      }

      @MainActor
      final class ExternalAccountSDK {
        var cachedName: String = "Ada"
        func displayName() async throws -> String { cachedName }
      }

      @AppActor
      @Observable
      final class Profile {
        private(set) var name = ""
        private var request = 0

        func reload(from sdk: ExternalAccountSDK) async throws {
          request += 1
          let token = request
          let value = try await sdk.displayName()
          try Task.checkCancellation()
          guard request == token else { return }
          name = value
        }
      }

      struct ProfileView: View {
        let profile: Profile

        var body: Text {
          Text(content: profile.name)
        }
      }
      """

    private static let invalidExplicitReadSuffix = """
      struct InvalidSyncSDKReadView: View {
        let sdk: ExternalAccountSDK

        var body: Text {
          Text(content: sdk.cachedName)
        }
      }
      """

    private static let explicitIsolationNegativeSource =
      explicitIsolationPositiveSource + "\n" + invalidExplicitReadSuffix

    private static let defaultMainActorPositiveSource = """
      import Observation

      @globalActor
      actor AppActor {
        static let shared = AppActor()
      }

      protocol View: SendableMetatype {
        associatedtype Body: View
        @AppActor var body: Body { get }
      }

      struct Text: View {
        let content: String
        @AppActor var body: Text { self }
      }

      // Implicitly @MainActor when compiled with `-default-isolation MainActor`.
      final class DefaultMainActorSDK {
        var cachedName: String = "Ada"
        func displayName() async throws -> String { cachedName }
      }

      @AppActor
      @Observable
      final class Profile {
        private(set) var name = ""
        private var request = 0

        func reload(from sdk: DefaultMainActorSDK) async throws {
          request += 1
          let token = request
          let value = try await sdk.displayName()
          try Task.checkCancellation()
          guard request == token else { return }
          name = value
        }
      }

      struct ProfileView: View {
        let profile: Profile

        var body: Text {
          Text(content: profile.name)
        }
      }
      """

    private static let invalidDefaultReadSuffix = """
      struct InvalidDefaultMainActorReadView: View {
        let sdk: DefaultMainActorSDK

        var body: Text {
          Text(content: sdk.cachedName)
        }
      }
      """

    private static let defaultMainActorNegativeSource =
      defaultMainActorPositiveSource + "\n" + invalidDefaultReadSuffix

    private static func runTypecheck(
      compiler: Executable, flags: [String], source: String, file: URL
    ) async throws -> (succeeded: Bool, stderr: String) {
      try Data(source.utf8).write(to: file)
      let result = try await Subprocess.run(
        compiler,
        arguments: Arguments(["-typecheck"] + flags + [file.path]),
        output: .discarded,
        error: .string(limit: 16_384)
      )
      return (result.terminationStatus.isSuccess, result.standardError)
    }

    @Test("Compiler enforces @AppActor vs @MainActor in Swift 5, Swift 6, and default-MainActor")
    func compilerDiagnosticsAcrossLanguageModes() async throws {
      let swiftc = try await Executable.name("swiftc").resolveExecutablePath(in: .inherit)
      let compiler = Executable.path(swiftc)
      let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("serena-isolation-\(UUID().uuidString)")
      try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: tempDir) }

      let modes: [(label: String, flags: [String], positive: String, negative: String)] = [
        (
          "Swift 6",
          ["-swift-version", "6", "-warnings-as-errors"],
          Self.explicitIsolationPositiveSource,
          Self.explicitIsolationNegativeSource
        ),
        (
          "Swift 5 complete concurrency",
          ["-swift-version", "5", "-strict-concurrency=complete", "-warnings-as-errors"],
          Self.explicitIsolationPositiveSource,
          Self.explicitIsolationNegativeSource
        ),
        (
          "Swift 6 default-MainActor isolation",
          ["-swift-version", "6", "-default-isolation", "MainActor", "-warnings-as-errors"],
          Self.defaultMainActorPositiveSource,
          Self.defaultMainActorNegativeSource
        ),
      ]

      for (index, mode) in modes.enumerated() {
        let okResult = try await Self.runTypecheck(
          compiler: compiler,
          flags: mode.flags,
          source: mode.positive,
          file: tempDir.appendingPathComponent("ok-\(index).swift")
        )
        #expect(okResult.succeeded, "\(mode.label) positive failed: \(okResult.stderr)")

        let badResult = try await Self.runTypecheck(
          compiler: compiler,
          flags: mode.flags,
          source: mode.negative,
          file: tempDir.appendingPathComponent("bad-\(index).swift")
        )
        #expect(!badResult.succeeded, "\(mode.label) negative must fail")
        #expect(
          badResult.stderr.contains("main actor-isolated")
            && badResult.stderr.contains("AppActor"),
          "\(mode.label) unexpected diagnostic: \(badResult.stderr)"
        )
      }

      // Control: without `-default-isolation MainActor`, the unannotated SDK snippet compiles,
      // proving mode 3's rejection comes strictly from default MainActor isolation.
      let controlResult = try await Self.runTypecheck(
        compiler: compiler,
        flags: ["-swift-version", "6", "-warnings-as-errors"],
        source: Self.defaultMainActorNegativeSource,
        file: tempDir.appendingPathComponent("control-default-isolation.swift")
      )
      #expect(
        controlResult.succeeded,
        "Default-isolation control failed: \(controlResult.stderr)"
      )
    }
  }
#endif
