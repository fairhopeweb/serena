import Testing

extension ImportPolicyAuditTests {
  private static let nonApplePlatforms: Set<String> = ["os(Linux)", "os(Windows)"]

  internal static let mainLoopFoundationLeaves: Set<String> = [
    "Sources/SerenaMainLoop/MainLoopOwner.swift"
  ]

  internal static let mainLoopDispatchLeaves: Set<String> = [
    "Sources/SerenaMainLoop/MainLoopOwner.swift",
    "Sources/SerenaMainLoop/MainLoopLinuxDisplaySource.swift",
    "Sources/SerenaMainLoop/MainLoopLinuxSignals.swift",
  ]

  internal static func mainLoopImportViolation(
    for parsed: ParsedImport, guards: [GuardKind], requireCanImport: Bool
  ) -> String? {
    let module = parsed.module
    guard parsed.isPrivateImport else {
      return "SerenaMainLoop import \(module) must be strictly private without @_exported"
    }
    if module == "Foundation" && !Self.guardsGuarantee(guards, allowed: ["os(Linux)"]) {
      return "SerenaMainLoop Foundation must be guarded by #if os(Linux)"
    }
    guard Self.guardsGuarantee(guards, allowed: Self.nonApplePlatforms) else {
      return "SerenaMainLoop import \(module) must be guarded by #if os(Linux) or #if os(Windows)"
    }
    if requireCanImport, !Self.guardsGuarantee(guards, allowed: ["canImport(\(module))"]) {
      return "SerenaMainLoop import \(module) must be guarded by #if canImport(\(module))"
    }
    return nil
  }

  @Test("SerenaMainLoop permits strictly private non-Apple Foundation and Dispatch guards")
  func mainLoopImportPolicyPositiveCases() {
    let ownerPath = "Sources/SerenaMainLoop/MainLoopOwner.swift"
    let ownerValidCases = [
      "#if os(Linux)\nprivate import Foundation\n#endif",
      "#if os(Windows)\nprivate import CSerenaWindowsMainLoop\n#endif",
      "#if os(macOS)\n#elseif os(Linux)\nprivate import Foundation\n#endif",
      "#if (os(Linux) || os(Windows)) && canImport(Dispatch)\nprivate import Dispatch\n#endif",
      "#if os(Linux) && canImport(Dispatch)\nprivate import Dispatch\n#endif",
      "#if os(Linux)\n#if canImport(Dispatch)\nprivate import Dispatch\n#endif\n#endif",
      "#if canImport(Dispatch)\n#if os(Windows)\nprivate import Dispatch\n#endif\n#endif",
      "#if (os(Linux) && canImport(Dispatch)) || (os(Windows) && canImport(Dispatch))\n"
        + "private import Dispatch\n#endif",
    ]
    for code in ownerValidCases {
      let violations = Self.auditFile(relativePath: ownerPath, contents: code)
      #expect(violations.isEmpty, "Unexpected violation for \(code): \(violations)")
    }
    let linuxSource = "Sources/SerenaMainLoop/MainLoopLinuxDisplaySource.swift"
    let linuxDispatch = "#if os(Linux) && canImport(Dispatch)\nprivate import Dispatch\n#endif"
    #expect(Self.auditFile(relativePath: linuxSource, contents: linuxDispatch).isEmpty)
  }

  @Test("SerenaMainLoop rejects non-leaf files, lookalikes, leakage, and non-private imports")
  func mainLoopImportPolicyLocationAndVisibilityNegativeCases() {
    let ownerPath = "Sources/SerenaMainLoop/MainLoopOwner.swift"
    let linuxSource = "Sources/SerenaMainLoop/MainLoopLinuxDisplaySource.swift"
    let guardedFoundation = "#if os(Linux) || os(Windows)\nprivate import Foundation\n#endif"
    let guardedDispatch =
      "#if (os(Linux) || os(Windows)) && canImport(Dispatch)\nprivate import Dispatch\n#endif"

    for path in [
      "Sources/SerenaMainLoop/MainLoopDeadline.swift",
      "Sources/SerenaMainLoopExtra/Foo.swift",
      "Sources/SerenaHost/SerenaMainLoop/Foo.swift",
      "Sources/SerenaMainLoop/../SerenaHost/Foo.swift",
      "Sources/SerenaHost/Sample.swift",
      "Sources/SerenaDesktop/Sample.swift",
      "Sources/SerenaUI/Sample.swift",
      "Examples/Demo/Sample.swift",
      "Examples/SerenaMainLoop/Foo.swift",
    ] {
      let fViolations = Self.auditFile(relativePath: path, contents: guardedFoundation)
      #expect(
        fViolations.contains { $0.contains("bare import Foundation") },
        "Expected Foundation rejection for \(path), got: \(fViolations)"
      )
      let dViolations = Self.auditFile(relativePath: path, contents: guardedDispatch)
      #expect(
        dViolations.contains { $0.contains("restricted") },
        "Expected Dispatch rejection for \(path), got: \(dViolations)"
      )
    }

    // MainLoopLinuxDisplaySource is a Dispatch leaf only, never a Foundation leaf.
    let linuxSourceFoundation = Self.auditFile(
      relativePath: linuxSource, contents: guardedFoundation
    )
    #expect(linuxSourceFoundation.contains { $0.contains("bare import Foundation") })

    for modifier in [
      "internal ", "package ", "public ", "fileprivate ", "", "@_exported ",
      "@_exported private ", "@_exported\nprivate ",
    ] {
      let fCode = "#if os(Linux)\n\(modifier)import Foundation\n#endif"
      let fViolations = Self.auditFile(relativePath: ownerPath, contents: fCode)
      #expect(
        fViolations.contains { $0.contains("strictly private") },
        "Expected strictly private error for \(fCode), got: \(fViolations)"
      )
      let dCode = "#if os(Linux) && canImport(Dispatch)\n\(modifier)import Dispatch\n#endif"
      let dViolations = Self.auditFile(relativePath: ownerPath, contents: dCode)
      #expect(
        dViolations.contains { $0.contains("strictly private") },
        "Expected strictly private error for \(dCode), got: \(dViolations)"
      )
    }

    for selective in [
      "#if os(Linux)\nimport class Foundation.RunLoop\n#endif",
      "#if os(Linux)\ninternal import class Foundation.RunLoop\n#endif",
    ] {
      let violations = Self.auditFile(relativePath: ownerPath, contents: selective)
      #expect(
        violations.contains { $0.contains("strictly private") },
        "Expected strictly private error for \(selective), got: \(violations)"
      )
    }
  }

  @Test("SerenaMainLoop rejects unguarded, negated, #else, precedence, and Apple-inclusive guards")
  func mainLoopImportPolicyGuardNegativeCases() {
    let ownerPath = "Sources/SerenaMainLoop/MainLoopOwner.swift"
    let weakGuards: [(code: String, expected: String)] = [
      ("private import Foundation", "os(Linux)"),
      ("#if os(Windows)\nprivate import Foundation\n#endif", "os(Linux)"),
      ("#if os(Linux) || os(Windows)\nprivate import Foundation\n#endif", "os(Linux)"),
      ("#if os(Linux)\nprivate import CSerenaWindowsMainLoop\n#endif", "restricted"),
      ("#if os(Windows)\npublic import CSerenaWindowsMainLoop\n#endif", "restricted"),
      ("#if os(Linux)\nprivate import CSerenaMainLoopSignals\n#endif", "restricted"),
      ("#if canImport(Foundation)\nprivate import Foundation\n#endif", "os(Linux)"),
      ("#if os(macOS) || os(Linux)\nprivate import Foundation\n#endif", "os(Linux)"),
      ("#if os(macOS)\nprivate import Foundation\n#endif", "os(Linux)"),
      ("#if os(macOS)\n#else\nprivate import Foundation\n#endif", "os(Linux)"),
      ("#if os(Linux) || os(Windows)\n#else\nprivate import Foundation\n#endif", "os(Linux)"),
      ("#if !os(macOS)\nprivate import Foundation\n#endif", "os(Linux)"),
      ("#if !os(Linux)\nprivate import Foundation\n#endif", "os(Linux)"),
      ("#if !(os(Linux) || os(Windows))\nprivate import Foundation\n#endif", "os(Linux)"),
      ("#if os(Linux)\n#else\nprivate import Foundation\n#endif", "os(Linux)"),
      ("#if os(Linux)\n#elseif os(macOS)\nprivate import Foundation\n#endif", "os(Linux)"),
      ("#if os(Linux) || os(Windows)\nprivate import Dispatch\n#endif", "canImport"),
      ("#if canImport(Dispatch)\nprivate import Dispatch\n#endif", "os(Linux)"),
      ("#if os(macOS) && canImport(Dispatch)\nprivate import Dispatch\n#endif", "os(Linux)"),
      (
        "#if os(Linux) || os(Windows) && canImport(Dispatch)\nprivate import Dispatch\n#endif",
        "canImport"
      ),
      (
        "#if !(os(Linux) && canImport(Dispatch))\nprivate import Dispatch\n#endif",
        "os(Linux)"
      ),
      (
        "#if (os(macOS) || os(Linux)) && canImport(Dispatch)\nprivate import Dispatch\n#endif",
        "os(Linux)"
      ),
      (
        "#if (os(Linux) && canImport(Dispatch)) || os(Windows)\nprivate import Dispatch\n#endif",
        "canImport"
      ),
      (
        "#if os(Linux)\n#if canImport(Dispatch)\n#else\nprivate import Dispatch\n#endif\n#endif",
        "canImport"
      ),
    ]
    for entry in weakGuards {
      let violations = Self.auditFile(relativePath: ownerPath, contents: entry.code)
      #expect(
        violations.contains { $0.contains(entry.expected) },
        "Expected '\(entry.expected)' for \(entry.code), got: \(violations)"
      )
    }
  }
}
