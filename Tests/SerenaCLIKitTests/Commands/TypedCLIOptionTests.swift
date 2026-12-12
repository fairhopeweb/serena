import ArgumentParser
import Logging
import SerenaFileWatching
import Testing

@testable import SerenaCLIKit

@Suite("Typed Serena CLI options and diagnostics")
struct TypedCLIOptionTests {
  @Test("Option groups decode domain values before conversion, preserving aliases and case")
  func typedValues() throws {
    let dev = try DevCLIOptions.parse([
      "--watch-mode=PoLL", "--poll-ms", "12", "--inspector-tcp=[::1]:0",
      "--", "--poll-ms=not-an-integer", "--help",
    ])
    #expect(dev.watchMode == .poll)
    #expect(dev.pollIntervalMs == 12)
    #expect(dev.inspectorTCP?.host == "::1")
    #expect(dev.inspectorTCP?.port == 0)
    let resolved = try dev.toDevOptions()
    #expect(resolved.pollIntervalMs == NativeFileWatcher.minPollIntervalMs)
    #expect(resolved.passThroughArguments == ["--poll-ms=not-an-integer", "--help"])

    let mcp = try MCPCLIOptions.parse(["--inspector-tcp=localhost:9222"])
    #expect(mcp.tcpEndpoint?.host == "localhost")
    #expect(mcp.tcpEndpoint?.port == 9222)
    let initOptions = try InitCLIOptions.parse(["Demo", "--template=Three-Pane"])
    #expect(initOptions.template == .threePane)
    let package = try PackageCLIOptions.parse(["--format=AppImage", "--sign", "AD-HOC"])
    #expect(package.format == .appImage)
    #expect(package.sign == .adHoc)
    let global = try SerenaGlobalOptions.parse(["--log-level", " WaRn "])
    #expect(global.logLevel == .warning)
  }

  @Test("Malformed typed values fail during ArgumentParser parsing, without running commands")
  func invalidTypedValues() {
    assertRejected(DevCLIOptions.self, "--poll-ms", "1.5")
    assertRejected(DevCLIOptions.self, "--poll-ms", String(Int.max) + "0")
    assertRejected(DevCLIOptions.self, "--watch-mode", "timer")
    assertRejected(DevCLIOptions.self, "--inspector-tcp", "65536")
    assertRejected(MCPCLIOptions.self, "--tcp", "0")
    assertRejected(MCPCLIOptions.self, "--inspector-tcp", "192.0.2.1:9222")
    assertRejected(InitCLIOptions.self, "--template", "missing")
    assertRejected(PackageCLIOptions.self, "--format", "zip")
    assertRejected(PackageCLIOptions.self, "--sign", "")
    assertRejected(SerenaGlobalOptions.self, "--log-level", "loud")
  }

  @Test("Programmatic parsing preserves missing, empty, unknown and positional diagnostics")
  func syntaxDiagnostics() {
    #expect(throws: PackageError.missingValue(flag: "--socket")) {
      try MCPOptions.parse(["--socket", "--workspace", "."])
    }
    #expect(throws: PackageError.missingValue(flag: "--poll-ms")) {
      try DevOptions.parse(["--watch", "Assets", "--once", "--poll-ms="])
    }
    #expect(throws: PackageError.emptyValue(flag: "--poll-ms")) {
      try DevOptions.parse(["--poll-ms", ""])
    }
    #expect(throws: PackageError.unknownFlag("--don’t'know")) {
      try InitOptions.parse(["Demo", "--don’t'know=foo"])
    }
    #expect(throws: PackageError.unknownFlag("--no-verify=...")) {
      try PackageOptions.parse(["--no-verify=true"])
    }
    #expect(throws: PackageError.unexpectedArgument("O'Brien=extra")) {
      try InitOptions.parse(["--template", "settings", "Demo", "O'Brien=extra"])
    }
    #expect(throws: PackageError.unexpectedArgument("--flag")) {
      try PackageOptions.parse(["--sign", "-", "--", "--flag"])
    }
  }

  @Test("Typed errors retain original input, distinguish server and client ports, and skip help")
  func valueDiagnostics() throws {
    #expect(throws: PackageError.invalidFormat("A'B=C")) {
      try PackageOptions.parse(["--no-strip", "--format=A'B=C"])
    }
    #expect(
      throws: PackageError.invalidConfiguration("Invalid --poll-ms 'nan'; expected an integer")
    ) {
      try DevOptions.parse(["--poll-ms=nan", "--", "--bogus"])
    }
    let modeError = PackageError.invalidConfiguration(
      "Invalid --watch-mode 'timer'; expected 'native' or 'poll'"
    )
    #expect(throws: modeError) { try DevOptions.parse(["--watch-mode", "timer"]) }
    let portError = PackageError.invalidConfiguration(
      "Invalid TCP port '0'; expected integer digits in 1...65535"
    )
    #expect(throws: portError) { try MCPOptions.parse(["--inspector-tcp=0"]) }
    #expect(try DevOptions.parse(["--inspector-tcp=0"]).inspectorTCPPort == 0)
    #expect(try InitOptions.parse(["-h"]).showHelp)
    #expect(try DevOptions.parse(["--help"]).showHelp)
    #expect(try MCPOptions.parse(["--help"]).showHelp)
  }

  @Test("Diagnostic option names, aliases, and arities agree with the native parser")
  func diagnosticArities() throws {
    try checkArity(PackageCLIOptions.self)
    try checkArity(InitCLIOptions.self)
    try checkArity(DevCLIOptions.self)
    try checkArity(MCPCLIOptions.self)
  }

  private func checkArity<Group: CLIOptionGroup>(_ group: Group.Type) throws {
    let samples = ["--format": "app", "--template": "counter", "--watch-mode": "native"]
    for option in group.diagnostics.options {
      _ = try group.parse([option, samples[option] ?? "123"])
      #expect(throws: PackageError.missingValue(flag: option)) {
        try group.parseOptions([option])
      }
    }
    for flag in group.diagnostics.flags {
      _ = try group.parse([flag])
      #expect(throws: PackageError.unknownFlag("\(flag)=...")) {
        try group.parseOptions(["\(flag)=true"])
      }
    }
  }

  private func assertRejected<Options: ParsableArguments>(
    _ type: Options.Type, _ flag: String, _ value: String
  ) {
    do {
      _ = try type.parse([flag, value])
      Issue.record("Expected \(flag) to reject '\(value)'")
    } catch {
      #expect(type.exitCode(for: error) == .validationFailure)
      #expect(type.message(for: error).contains(flag))
    }
  }
}
