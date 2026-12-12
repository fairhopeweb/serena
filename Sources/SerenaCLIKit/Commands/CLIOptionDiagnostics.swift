internal import ArgumentParser

/// ArgumentParser keeps its parse errors private. Only on rejection, use the original argv
/// (never rendered diagnostic text) to retain the programmatic `PackageError` cases.
internal struct CLIOptionDiagnostics: Sendable {
  let options: Set<String>
  var flags: Set<String> = []
  var positionalCount = 0
  var passthrough = false
  var parseTCP: (@Sendable (String) throws(PackageError) -> (host: String, port: Int))?

  func diagnose(_ arguments: [String]) -> PackageError? {
    var remaining = arguments[...]
    var positionals = positionalCount
    while let token = remaining.popFirst() {
      if token == "--" {
        guard !passthrough else { return nil }
        return remaining.dropFirst(positionals).first.map(PackageError.unexpectedArgument)
      }
      guard Self.isOption(token) else {
        guard positionals > 0 else { return .unexpectedArgument(token) }
        positionals -= 1
        continue
      }
      let parts = token.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      let flag = String(parts[0])
      if flags.contains(flag) {
        guard parts.count == 1 else { return .unknownFlag("\(flag)=...") }
        continue
      }
      guard options.contains(flag) else { return .unknownFlag(flag) }
      let value: String
      if parts.count == 2 {
        guard !parts[1].isEmpty else { return .missingValue(flag: flag) }
        value = String(parts[1])
      } else {
        guard let next = remaining.popFirst(), !Self.isOption(next) else {
          return .missingValue(flag: flag)
        }
        value = next
      }
      guard !value.isEmpty else { return .emptyValue(flag: flag) }
      if let error = invalidValue(flag, value) { return error }
    }
    return nil
  }

  private static func isOption(_ token: String) -> Bool {
    token.hasPrefix("-") && token != "-"
  }

  private func invalidValue(_ flag: String, _ value: String) -> PackageError? {
    switch flag {
    case "--format" where PackageFormat(argument: value) == nil:
      return .invalidFormat(value)
    case "--template" where InitTemplate(argument: value) == nil:
      let allowed = InitTemplate.allCases.map(\.rawValue).joined(separator: ", ")
      return .invalidConfiguration("Invalid --template '\(value)'; expected one of: \(allowed)")
    case "--watch-mode" where DevWatchMode(argument: value) == nil:
      return .invalidConfiguration("Invalid --watch-mode '\(value)'; expected 'native' or 'poll'")
    case "--poll-ms" where Int(argument: value) == nil:
      return .invalidConfiguration("Invalid --poll-ms '\(value)'; expected an integer")
    case "--tcp", "--inspector-tcp":
      do {
        _ = try parseTCP?(value)
      } catch {
        return error
      }
      return nil
    default:
      return nil
    }
  }
}

internal protocol CLIOptionGroup: ParsableArguments {
  static var diagnostics: CLIOptionDiagnostics { get }
}

extension CLIOptionGroup {
  /// A clean parser exit denotes a help request. Never inspect arguments on a successful parse.
  internal static func parseOptions(_ arguments: [String]) throws(PackageError) -> Self? {
    do {
      return try parse(arguments)
    } catch {
      if exitCode(for: error).isSuccess { return nil }
      throw diagnostics.diagnose(arguments) ?? .invalidConfiguration(message(for: error))
    }
  }

  internal static func nonEmpty(_ value: String?, flag: String) throws(PackageError) -> String? {
    guard value != "" else { throw .emptyValue(flag: flag) }
    return value
  }
}
