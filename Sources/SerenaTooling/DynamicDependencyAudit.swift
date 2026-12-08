/// Classification result produced by auditing Mach-O (`otool -L`) or ELF (`ldd`) dependencies.
public struct DynamicDependencyAuditReport: Sendable, Equatable {
  /// Standard operating system or language runtime shared libraries.
  public let systemDependencies: [String]
  /// Bundle-relative shared library references (`@rpath/`, `@executable_path/`, `@loader_path/`,
  /// or `$ORIGIN` / staged bundle `usr/lib`).
  public let bundleRelativeDependencies: [String]
  /// Unexpected third-party, build-machine, missing, or forbidden hard-linked shared libraries.
  public let externalDependencies: [String]

  /// Returns `true` when zero unexpected or forbidden external dependencies are linked.
  public var isPure: Bool { externalDependencies.isEmpty }

  public init(
    systemDependencies: [String] = [],
    bundleRelativeDependencies: [String] = [],
    externalDependencies: [String] = []
  ) {
    self.systemDependencies = systemDependencies
    self.bundleRelativeDependencies = bundleRelativeDependencies
    self.externalDependencies = externalDependencies
  }
}

/// Pure-Swift dynamic linkage purity auditor for macOS `otool -L` / `otool -l` and Linux `ldd`.
public enum DynamicDependencyAudit {
  private static let macOSSystemPrefixes: [String] = [
    "/System/Library/",
    "/usr/lib/",
  ]

  private static let macOSBundleRelativePrefixes: [String] = [
    "@executable_path/",
    "@loader_path/",
    "@rpath/",
  ]

  private static let linuxAllowedLibraryPrefixes: [String] = [
    "linux-vdso",
    "ld-linux",
    "ld-musl",
    "libc.so",
    "libm.so",
    "libdl.so",
    "libpthread.so",
    "librt.so",
    "libgcc_s.so",
    "libstdc++.so",
    "libswift",
    "libBlocksRuntime",
    "libdispatch",
    "libFoundationEssentials",
    "libFoundationInternationalization",
    "libFoundation.so",
    "lib_FoundationICU",
    "libatomic.so",
    "libutil.so",
  ]

  internal static let linuxSwiftRuntimePrefixes: [String] = [
    "libswift",
    "libBlocksRuntime",
    "libdispatch",
    "libFoundationEssentials",
    "libFoundationInternationalization",
    "libFoundation.so",
    "lib_FoundationICU",
  ]

  private static let linuxForbiddenLibraryPrefixes: [String] = [
    "libSDL3",
    "libwgpu_native",
    "libaccesskit",
    "libwayland-client",
    "libX11",
    "libvulkan",
  ]

  private static let linuxForbiddenPathMarkers: [String] = [
    ".build/",
    "/home/",
    "/home/runner/",
    "/Users/",
    "/usr/local/",
  ]

  /// Parses `otool -L` output for `binaryPath` into OS-safe, bundle-relative, and external libs.
  public static func parseOtoolOutput(
    _ output: String,
    binaryPath: String
  ) -> DynamicDependencyAuditReport {
    var system: [String] = []
    var bundleRelative: [String] = []
    var external: [String] = []
    var seen: Set<String> = []

    let binaryBasename = Self.basename(of: binaryPath)
    let isDylibBinary = binaryPath.hasSuffix(".dylib")
    var isFirstEntryInSection = false

    for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
      let line = Self.stripTrailingCR(String(rawLine))
      let trimmed = Self.trimASCIIWhitespace(line)
      if trimmed.isEmpty {
        continue
      }
      if trimmed.hasSuffix(":") {
        isFirstEntryInSection = true
        continue
      }

      let dependencyPath = Self.stripOtoolMetadataSuffix(trimmed)
      if dependencyPath.isEmpty {
        continue
      }

      let isSelfEntry =
        dependencyPath == binaryPath
        || (isFirstEntryInSection && isDylibBinary
          && Self.basename(of: dependencyPath) == binaryBasename)
      isFirstEntryInSection = false
      if isSelfEntry {
        continue
      }

      guard seen.insert(dependencyPath).inserted else {
        continue
      }

      if Self.hasAnyPrefix(dependencyPath, Self.macOSSystemPrefixes) {
        system.append(dependencyPath)
      } else if Self.hasAnyPrefix(dependencyPath, Self.macOSBundleRelativePrefixes) {
        bundleRelative.append(dependencyPath)
      } else {
        external.append(dependencyPath)
      }
    }

    return DynamicDependencyAuditReport(
      systemDependencies: system,
      bundleRelativeDependencies: bundleRelative,
      externalDependencies: external
    )
  }

  /// Extracts `LC_RPATH` path entries strictly from `cmd LC_RPATH` load commands in `otool -l`.
  public static func parseOtoolRpaths(_ output: String) -> [String] {
    var rpaths: [String] = []
    var inRpathCommand = false

    for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
      let trimmed = Self.trimASCIIWhitespace(Self.stripTrailingCR(String(rawLine)))
      if trimmed.hasPrefix("Load command ") {
        inRpathCommand = false
      } else if trimmed == "cmd LC_RPATH" {
        inRpathCommand = true
      } else if trimmed.hasPrefix("cmd ") {
        inRpathCommand = false
      } else if inRpathCommand && trimmed.hasPrefix("path ") {
        let rest = String(trimmed.dropFirst("path ".count))
        let path = Self.stripOtoolOffsetSuffix(rest)
        if !path.isEmpty {
          rpaths.append(path)
        }
      }
    }
    return rpaths
  }

  /// Parses Linux `ldd` output into OS/Swift runtime libraries vs. forbidden/unexpected libraries.
  ///
  /// When `bundleLibraryPrefix` is provided, resolved libraries located inside that directory
  /// (and not on the forbidden desktop-library list) classify as bundle-relative even when the
  /// staging directory resides under `/home/` or `/Users/`.
  public static func parseLddOutput(
    _ output: String,
    bundleLibraryPrefix: String? = nil
  ) -> DynamicDependencyAuditReport {
    var system: [String] = []
    var bundleRelative: [String] = []
    var external: [String] = []
    var seen: Set<String> = []

    let normalizedPrefix = bundleLibraryPrefix.map(Self.normalizeDirectoryPrefix)

    for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
      let trimmed = Self.trimASCIIWhitespace(Self.stripTrailingCR(String(rawLine)))
      if Self.isIgnorableLddLine(trimmed) {
        continue
      }

      let entry = Self.parseLddLine(trimmed, bundlePrefix: normalizedPrefix)
      guard !entry.key.isEmpty, seen.insert(entry.key).inserted else {
        continue
      }

      switch entry.category {
      case .system:
        system.append(entry.key)
      case .bundleRelative:
        bundleRelative.append(entry.key)
      case .external:
        external.append(entry.key)
      }
    }

    return DynamicDependencyAuditReport(
      systemDependencies: system,
      bundleRelativeDependencies: bundleRelative,
      externalDependencies: external
    )
  }

  /// Extracts `(soname, resolvedPath)` entries for Swift runtime `.so` libraries from `ldd`.
  internal static func extractLinuxSwiftRuntimeLibraries(
    fromLddOutput output: String
  ) -> [(soname: String, resolvedPath: String)] {
    var result: [(soname: String, resolvedPath: String)] = []
    var seen: Set<String> = []
    for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
      let trimmed = Self.trimASCIIWhitespace(Self.stripTrailingCR(String(rawLine)))
      if Self.isIgnorableLddLine(trimmed) { continue }
      let (soname, resolvedPath) = Self.splitLddEntry(trimmed)
      guard let resolvedPath, !resolvedPath.isEmpty, resolvedPath != "not found" else { continue }
      let libName = Self.basename(of: soname)
      guard Self.hasAnyPrefix(libName, Self.linuxSwiftRuntimePrefixes) else { continue }
      if seen.insert(libName).inserted {
        result.append((soname: libName, resolvedPath: resolvedPath))
      }
    }
    return result
  }
}

extension DynamicDependencyAudit {
  private enum DependencyCategory {
    case system
    case bundleRelative
    case external
  }

  private static func isIgnorableLddLine(_ trimmed: String) -> Bool {
    trimmed.isEmpty
      || trimmed.hasSuffix(":")
      || trimmed == "not a dynamic executable"
      || trimmed == "statically linked"
      || trimmed == "static-pie linked"
  }

  private static func splitLddEntry(_ line: String) -> (soname: String, resolvedPath: String?) {
    let withoutAddress = Self.stripLddAddressSuffix(line)
    if let arrowRange = Self.firstRange(of: " =>", in: withoutAddress) {
      let soname = Self.trimASCIIWhitespace(String(withoutAddress[..<arrowRange.lowerBound]))
      let rhs = Self.trimASCIIWhitespace(String(withoutAddress[arrowRange.upperBound...]))
      return (soname, rhs.isEmpty ? nil : rhs)
    }
    return (Self.trimASCIIWhitespace(withoutAddress), nil)
  }

  private static func parseLddLine(
    _ line: String,
    bundlePrefix: String?
  ) -> (key: String, category: DependencyCategory) {
    let (soname, resolvedPath) = Self.splitLddEntry(line)
    guard !soname.isEmpty else {
      return ("", .system)
    }

    if let resolvedPath, resolvedPath == "not found" {
      return ("\(soname) => not found", .external)
    }

    let reportValue = resolvedPath ?? soname
    let libName = Self.basename(of: soname)

    if Self.hasAnyPrefix(libName, Self.linuxForbiddenLibraryPrefixes) {
      return (reportValue, .external)
    }

    if let resolvedPath, let bundlePrefix, resolvedPath.hasPrefix(bundlePrefix) {
      return (reportValue, .bundleRelative)
    }

    if let resolvedPath, Self.firstRange(of: "$ORIGIN", in: resolvedPath) != nil {
      return (reportValue, .bundleRelative)
    }

    if Self.containsAnyMarker(soname, Self.linuxForbiddenPathMarkers)
      || (resolvedPath != nil
        && Self.containsAnyMarker(resolvedPath ?? "", Self.linuxForbiddenPathMarkers))
    {
      return (reportValue, .external)
    }

    if Self.hasAnyPrefix(libName, Self.linuxAllowedLibraryPrefixes) {
      return (reportValue, .system)
    }

    return (reportValue, .external)
  }

  private static func normalizeDirectoryPrefix(_ path: String) -> String {
    path.hasSuffix("/") ? path : "\(path)/"
  }

  private static func stripOtoolMetadataSuffix(_ text: String) -> String {
    if let range = Self.lastRange(of: " (compatibility version ", in: text) {
      return Self.trimASCIIWhitespace(String(text[..<range.lowerBound]))
    }
    if text.hasSuffix(")"), let range = Self.lastRange(of: " (", in: text) {
      return Self.trimASCIIWhitespace(String(text[..<range.lowerBound]))
    }
    return Self.trimASCIIWhitespace(text)
  }

  private static func stripOtoolOffsetSuffix(_ text: String) -> String {
    if let range = Self.lastRange(of: " (offset ", in: text) {
      return Self.trimASCIIWhitespace(String(text[..<range.lowerBound]))
    }
    return Self.trimASCIIWhitespace(text)
  }

  private static func stripLddAddressSuffix(_ text: String) -> String {
    if let range = Self.lastRange(of: " (0x", in: text) {
      return Self.trimASCIIWhitespace(String(text[..<range.lowerBound]))
    }
    return text
  }

  private static func firstRange(
    of needle: String,
    in haystack: String
  ) -> Range<String.Index>? {
    guard !needle.isEmpty else { return nil }
    var cursor = haystack.startIndex
    while cursor < haystack.endIndex {
      if haystack[cursor...].hasPrefix(needle) {
        return cursor..<haystack.index(cursor, offsetBy: needle.count)
      }
      cursor = haystack.index(after: cursor)
    }
    return nil
  }

  private static func lastRange(
    of needle: String,
    in haystack: String
  ) -> Range<String.Index>? {
    guard !needle.isEmpty else { return nil }
    var found: Range<String.Index>?
    var cursor = haystack.startIndex
    while cursor < haystack.endIndex {
      if haystack[cursor...].hasPrefix(needle) {
        found = cursor..<haystack.index(cursor, offsetBy: needle.count)
      }
      cursor = haystack.index(after: cursor)
    }
    return found
  }

  private static func basename(of path: String) -> String {
    guard let slash = path.lastIndex(of: "/") else {
      return path
    }
    return String(path[path.index(after: slash)...])
  }

  private static func hasAnyPrefix(_ value: String, _ prefixes: [String]) -> Bool {
    for prefix in prefixes where value.hasPrefix(prefix) {
      return true
    }
    return false
  }

  private static func containsAnyMarker(_ value: String, _ markers: [String]) -> Bool {
    for marker in markers where Self.firstRange(of: marker, in: value) != nil {
      return true
    }
    return false
  }

  private static func stripTrailingCR(_ text: String) -> String {
    text.hasSuffix("\r") ? String(text.dropLast()) : text
  }

  private static func trimASCIIWhitespace(_ text: String) -> String {
    let bytes = Array(text.utf8)
    var start = 0
    var end = bytes.count
    while start < end && Self.isASCIIWhitespace(bytes[start]) {
      start += 1
    }
    while end > start && Self.isASCIIWhitespace(bytes[end - 1]) {
      end -= 1
    }
    return String(decoding: bytes[start..<end], as: UTF8.self)
  }

  private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
    byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
  }
}
