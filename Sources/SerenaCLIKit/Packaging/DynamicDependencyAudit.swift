private import SerenaCore

/// Classification result produced by auditing Mach-O (`otool -L`) or ELF (`ldd`) dependencies.
package struct DynamicDependencyAuditReport: Sendable, Equatable {
  /// Standard operating system or language runtime shared libraries.
  package let systemDependencies: [String]
  /// Bundle-relative shared library references (`@rpath/`, `@executable_path/`, `@loader_path/`,
  /// or `$ORIGIN` / staged bundle `usr/lib`).
  package let bundleRelativeDependencies: [String]
  /// Unexpected third-party, build-machine, missing, or forbidden hard-linked shared libraries.
  package let externalDependencies: [String]

  /// Returns `true` when zero unexpected or forbidden external dependencies are linked.
  package var isPure: Bool { externalDependencies.isEmpty }

  package init(
    systemDependencies: [String] = [],
    bundleRelativeDependencies: [String] = [],
    externalDependencies: [String] = []
  ) {
    self.systemDependencies = systemDependencies
    self.bundleRelativeDependencies = bundleRelativeDependencies
    self.externalDependencies = externalDependencies
  }
}

/// Pure-Swift dynamic linkage purity auditor for macOS `otool -L` / `otool -l`, Linux `ldd`,
/// and Windows `llvm-readobj --coff-imports` / `dumpbin /dependents`.
package enum DynamicDependencyAudit {
  private static let macOSSystemPrefixes: [String] = ["/System/Library/", "/usr/lib/"]
  private static let macOSBundleRelativePrefixes: [String] = [
    "@executable_path/", "@loader_path/", "@rpath/",
  ]

  private static let linuxAllowedLibraryPrefixes: [String] = [
    "linux-vdso", "ld-linux", "ld-musl", "libc.so", "libm.so", "libdl.so", "libpthread.so",
    "librt.so", "libgcc_s.so", "libstdc++.so", "libatomic.so", "libutil.so",
  ]

  private static func isRuntimeFamily(_ name: String) -> Bool {
    name.hasPrefix("libswift") || name.hasPrefix("libBlocksRuntime")
      || name.hasPrefix("libFoundationEssentials") || name.hasPrefix("libdispatch")
  }

  private static let linuxForbiddenLibraryPrefixes: [String] = [
    "libSDL3", "libwgpu_native", "libaccesskit", "libwayland-client", "libX11", "libvulkan",
    "lib_FoundationICU", "libFoundationInternationalization", "libFoundation.so", "libdispatch",
  ]

  private static let linuxForbiddenPathMarkers: [String] = [
    ".build/", "/home/", "/home/runner/", "/Users/", "/usr/local/", "/tmp/", "/var/tmp/",
  ]

  private static let swiftlyPathMarkers: [String] = [
    "/.local/share/swiftly/", "/.swiftly/",
  ]

  /// Parses `otool -L` output for `binaryPath` into OS-safe, bundle-relative, and external libs.
  package static func parseOtoolOutput(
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
      let trimmed = line.trimmingASCIIWhitespace()
      guard !trimmed.isEmpty else { continue }
      if trimmed.hasSuffix(":") {
        isFirstEntryInSection = true
        continue
      }

      let dependencyPath = Self.stripOtoolMetadataSuffix(trimmed)
      guard !dependencyPath.isEmpty else { continue }

      let isSelfEntry =
        dependencyPath == binaryPath
        || (isFirstEntryInSection && isDylibBinary
          && Self.basename(of: dependencyPath) == binaryBasename)
      isFirstEntryInSection = false
      guard !isSelfEntry, seen.insert(dependencyPath).inserted else { continue }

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
  package static func parseOtoolRpaths(_ output: String) -> [String] {
    var rpaths: [String] = []
    var inRpathCommand = false

    for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
      let trimmed = Self.stripTrailingCR(String(rawLine)).trimmingASCIIWhitespace()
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
  /// (and not on the forbidden library list) classify as bundle-relative even when the staging
  /// directory resides under `/home/` or `/Users/`. Swift runtime libraries installed under
  /// `swiftly` (`/.local/share/swiftly/`, `/.swiftly/`, or `$SWIFTLY_HOME_DIR`) are accepted as
  /// runtime dependencies without permitting arbitrary `/home/` libraries.
  package static func parseLddOutput(
    _ output: String,
    bundleLibraryPrefix: String? = nil,
    swiftlyHomeDir: String? = nil,
    bundledSwiftRuntime: [String] = []
  ) -> DynamicDependencyAuditReport {
    var system: [String] = []
    var bundleRelative: [String] = []
    var external: [String] = []
    var seen: Set<String> = []
    var violations: Set<String> = []

    let normalizedPrefix = bundleLibraryPrefix.map(Self.normalizeDirectoryPrefix)
    var expected = Set(bundledSwiftRuntime)
    let rawSwiftlyHome =
      swiftlyHomeDir ?? SerenaConfiguration.environmentVariable("SWIFTLY_HOME_DIR")
    let normalizedSwiftlyHome = rawSwiftlyHome.flatMap(Self.sanitizeSwiftlyHomePrefix)

    for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
      let trimmed = Self.stripTrailingCR(String(rawLine)).trimmingASCIIWhitespace()
      if Self.isIgnorableLddLine(trimmed) {
        continue
      }

      let (soname, path) = Self.splitLddEntry(trimmed)
      // Only the checked ELF closure may use the Dispatch exception. A host copy (including
      // one found through an absolute RPATH) cannot stand in for any staged runtime image.
      if !bundledSwiftRuntime.isEmpty, Self.isLinuxSwiftRuntime(soname) {
        if expected.remove(soname) != nil, let normalizedPrefix, let path,
          path == normalizedPrefix + soname, !Self.containsParentTraversal(path)
        {
          bundleRelative.append(path)
        } else {
          external.append("\(soname) => \(path ?? "not found")")
        }
        continue
      }
      let entry = Self.parseLddLine(
        soname: soname,
        resolvedPath: path,
        bundlePrefix: normalizedPrefix,
        swiftlyHomePrefix: normalizedSwiftlyHome
      )
      guard !entry.key.isEmpty else { continue }
      switch entry.category {
      case .system:
        if seen.insert(entry.key).inserted { system.append(entry.key) }
      case .bundleRelative:
        if seen.insert(entry.key).inserted { bundleRelative.append(entry.key) }
      case .external:
        if violations.insert(entry.key).inserted { external.append(entry.key) }
      }
    }
    external += expected.sorted().map { "\($0) => missing from staged runtime" }

    return DynamicDependencyAuditReport(
      systemDependencies: system,
      bundleRelativeDependencies: bundleRelative,
      externalDependencies: external
    )
  }

  /// Parses Windows `llvm-readobj --coff-imports` or `dumpbin /dependents` output into Windows
  /// system DLLs, bundle-relative staged DLLs, and unexpected/forbidden external DLLs.
  /// Throws when no imports are recognized; empty or localized output cannot prove purity.
  package static func parseWindowsCOFFImportsOutput(
    _ output: String,
    bundledLibraries: [String] = []
  ) throws(PackageError) -> DynamicDependencyAuditReport {
    let bundledSet = Set(bundledLibraries.map { Self.windowsBasename(of: $0).lowercasedASCII() })
    let importedDLLs = Self.extractWindowsImportedDLLs(from: output)

    var system: [String] = []
    var bundleRelative: [String] = []
    var external: [String] = []
    var seen: Set<String> = []

    for dll in importedDLLs {
      // A path-qualified import does not resolve to the app-local DLL of the same name.
      // Keep it distinct even when a bare import appears first.
      let normalized = dll.lowercasedASCII()
      guard !normalized.isEmpty, seen.insert(normalized).inserted else {
        continue
      }
      if Self.windowsBasename(of: dll) != dll || dll.contains(":")
        || Self.isWindowsForbiddenDLL(normalized)
      {
        external.append(dll)
      } else if bundledSet.contains(normalized) {
        bundleRelative.append(dll)
      } else if Self.isWindowsSystemDLL(normalized) {
        system.append(dll)
      } else {
        external.append(dll)
      }
    }

    guard !seen.isEmpty else {
      throw .verificationFailed(reason: "No Windows COFF imports recognized")
    }
    return DynamicDependencyAuditReport(
      systemDependencies: system,
      bundleRelativeDependencies: bundleRelative,
      externalDependencies: external
    )
  }

  internal static func isLinuxSwiftRuntime(_ name: String) -> Bool {
    name == "libdispatch.so" || name == "libBlocksRuntime.so"
      || name == "libFoundationEssentials.so"
      || (name.hasPrefix("libswift") && name.hasSuffix(".so"))
  }

  /// Candidates only: `ldd` cannot identify which image requested each dependency.
  internal static func linuxRuntimeCandidates(
    fromLddOutput output: String
  ) throws(PackageError) -> [String: String] {
    var result: [String: String] = [:]
    for rawLine in output.split(separator: "\n") {
      let line = String(rawLine).trimmingASCIIWhitespace()
      let (name, path) = Self.splitLddEntry(line)
      let base = Self.basename(of: name)
      guard Self.isRuntimeFamily(base) || Self.isRuntimeFamily(Self.basename(of: path ?? ""))
      else { continue }
      guard name == base, Self.isLinuxSwiftRuntime(name), let path, path.hasPrefix("/"),
        !Self.containsParentTraversal(path), Self.basename(of: path) == name, result[name] == nil
      else { throw .auditFailed(violations: [line]) }
      result[name] = path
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
      let soname = String(withoutAddress[..<arrowRange.lowerBound]).trimmingASCIIWhitespace()
      let rhs = String(withoutAddress[arrowRange.upperBound...]).trimmingASCIIWhitespace()
      return (soname, rhs.isEmpty ? nil : rhs)
    }
    return (withoutAddress.trimmingASCIIWhitespace(), nil)
  }

  private static func parseLddLine(
    soname: String,
    resolvedPath: String?,
    bundlePrefix: String?,
    swiftlyHomePrefix: String?
  ) -> (key: String, category: DependencyCategory) {
    guard !soname.isEmpty else { return ("", .system) }

    if let resolvedPath, resolvedPath == "not found" {
      return ("\(soname) => not found", .external)
    }

    let reportValue = resolvedPath ?? soname
    let libName = Self.basename(of: soname)
    let resolvedName = resolvedPath.map(Self.basename(of:))

    let runtime = Self.isLinuxSwiftRuntime(libName)
    if Self.hasAnyPrefix(libName, Self.linuxForbiddenLibraryPrefixes)
      || Self.hasAnyPrefix(resolvedName ?? "", Self.linuxForbiddenLibraryPrefixes)
      || ((Self.isRuntimeFamily(libName) || Self.isRuntimeFamily(resolvedName ?? ""))
        && (!runtime || resolvedName != libName))
    {
      return (reportValue, .external)
    }

    if Self.containsParentTraversal(soname)
      || (resolvedPath != nil && Self.containsParentTraversal(resolvedPath ?? ""))
    {
      return (reportValue, .external)
    }

    if let resolvedPath, let bundlePrefix, resolvedPath.hasPrefix(bundlePrefix) {
      return (reportValue, .bundleRelative)
    }

    if let resolvedPath, Self.firstRange(of: "$ORIGIN", in: resolvedPath) != nil {
      return (reportValue, .bundleRelative)
    }

    if let resolvedPath, runtime,
      !Self.containsAnyMarker(soname, Self.linuxForbiddenPathMarkers),
      Self.isSwiftlyToolchainRuntimePath(resolvedPath, swiftlyHomePrefix: swiftlyHomePrefix)
    {
      return (reportValue, .system)
    }

    if Self.containsAnyMarker(soname, Self.linuxForbiddenPathMarkers)
      || (resolvedPath != nil
        && Self.containsAnyMarker(resolvedPath ?? "", Self.linuxForbiddenPathMarkers))
    {
      return (reportValue, .external)
    }

    if runtime || Self.hasAnyPrefix(libName, Self.linuxAllowedLibraryPrefixes) {
      return (reportValue, .system)
    }

    return (reportValue, .external)
  }

  private static func isSwiftlyToolchainRuntimePath(
    _ path: String,
    swiftlyHomePrefix: String?
  ) -> Bool {
    guard Self.firstRange(of: ".build/", in: path) == nil, !Self.containsParentTraversal(path)
    else {
      return false
    }
    if Self.containsAnyMarker(path, Self.swiftlyPathMarkers) {
      return true
    }
    if let swiftlyHomePrefix, path.hasPrefix(swiftlyHomePrefix) {
      return true
    }
    return false
  }

  private static func sanitizeSwiftlyHomePrefix(_ raw: String) -> String? {
    let trimmed = raw.trimmingASCIIWhitespace()
    guard trimmed.hasPrefix("/"), !Self.containsParentTraversal(trimmed) else { return nil }
    var stripped = trimmed
    while stripped.count > 1 && stripped.hasSuffix("/") { stripped.removeLast() }
    return stripped == "/" ? nil : stripped + "/"
  }

  private static func containsParentTraversal(_ path: String) -> Bool {
    path.split(separator: "/").contains("..")
  }

  private static func normalizeDirectoryPrefix(_ path: String) -> String {
    path.hasSuffix("/") ? path : "\(path)/"
  }

  private static func stripOtoolMetadataSuffix(_ text: String) -> String {
    if let range = Self.lastRange(of: " (compatibility version ", in: text) {
      return String(text[..<range.lowerBound]).trimmingASCIIWhitespace()
    }
    if text.hasSuffix(")"), let range = Self.lastRange(of: " (", in: text) {
      return String(text[..<range.lowerBound]).trimmingASCIIWhitespace()
    }
    return text.trimmingASCIIWhitespace()
  }

  private static func stripOtoolOffsetSuffix(_ text: String) -> String {
    if let range = Self.lastRange(of: " (offset ", in: text) {
      return String(text[..<range.lowerBound]).trimmingASCIIWhitespace()
    }
    return text.trimmingASCIIWhitespace()
  }

  private static func stripLddAddressSuffix(_ text: String) -> String {
    if let range = Self.lastRange(of: " (0x", in: text) {
      return String(text[..<range.lowerBound]).trimmingASCIIWhitespace()
    }
    return text
  }

  private static func firstRange(of needle: String, in haystack: String) -> Range<String.Index>? {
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

  private static func lastRange(of needle: String, in haystack: String) -> Range<String.Index>? {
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
    guard let slash = path.lastIndex(of: "/") else { return path }
    return String(path[path.index(after: slash)...])
  }

  private static func hasAnyPrefix(_ value: String, _ prefixes: [String]) -> Bool {
    prefixes.contains { value.hasPrefix($0) }
  }

  private static func containsAnyMarker(_ value: String, _ markers: [String]) -> Bool {
    markers.contains { Self.firstRange(of: $0, in: value) != nil }
  }

  private static func stripTrailingCR(_ text: String) -> String {
    text.hasSuffix("\r") ? String(text.dropLast()) : text
  }
}

extension DynamicDependencyAudit {
  private static let windowsForbiddenLibraryPrefixes: [String] = [
    "sdl3", "libsdl3", "wgpu_native", "libwgpu_native", "accesskit", "libaccesskit",
    "_foundationicu", "lib_foundationicu", "foundationicu", "foundationinternationalization",
    "dispatch", "libdispatch",
  ]
  private static let windowsForbiddenExactNames: Set<String> = ["foundation.dll"]
  private static let windowsSystemAPISetPrefixes: [String] = ["api-ms-win-", "ext-ms-win-"]

  private static let windowsSystemDLLs: Set<String> = [
    "advapi32.dll", "avrt.dll", "bcrypt.dll", "bcryptprimitives.dll", "cfgmgr32.dll",
    "combase.dll", "comctl32.dll", "comdlg32.dll", "concrt140.dll", "crypt32.dll", "d2d1.dll",
    "d3d11.dll", "d3d12.dll", "dbghelp.dll", "dinput8.dll", "dwmapi.dll", "dwrite.dll", "dxgi.dll",
    "gdi32.dll", "hid.dll", "imm32.dll", "iphlpapi.dll", "kernel32.dll", "kernelbase.dll",
    "mfplat.dll", "msvcp140.dll", "msvcp140_1.dll", "msvcp140_2.dll", "msvcrt.dll",
    "mswsock.dll", "netapi32.dll", "normaliz.dll", "ntdll.dll", "ole32.dll", "oleacc.dll",
    "oleaut32.dll", "opengl32.dll", "powrprof.dll", "propsys.dll", "psapi.dll", "rpcrt4.dll",
    "secur32.dll", "setupapi.dll", "shcore.dll", "shell32.dll", "shlwapi.dll", "ucrtbase.dll",
    "uiautomationcore.dll", "user32.dll", "userenv.dll", "uxtheme.dll", "vcruntime140.dll",
    "vcruntime140_1.dll", "version.dll", "windowscodecs.dll", "winhttp.dll", "winmm.dll",
    "wintrust.dll", "ws2_32.dll", "xinput1_4.dll",
  ]

  internal static func isWindowsForbiddenDLL(_ name: String) -> Bool {
    let normalized = Self.windowsBasename(of: name).lowercasedASCII()
    return Self.windowsForbiddenExactNames.contains(normalized)
      || Self.hasAnyPrefix(normalized, Self.windowsForbiddenLibraryPrefixes)
  }

  private static func extractWindowsImportedDLLs(from output: String) -> [String] {
    var dlls: [String] = []
    var readobjBlockDepth = 0
    var inDumpbinSection = false

    for rawLine in output.split(whereSeparator: \.isNewline) {
      let trimmed = String(rawLine).trimmingASCIIWhitespace()
      if trimmed.isEmpty {
        continue
      }

      if readobjBlockDepth == 0 && (trimmed == "Import {" || trimmed == "DelayImport {") {
        readobjBlockDepth = 1
        inDumpbinSection = false
        continue
      }
      if readobjBlockDepth > 0 {
        if trimmed == "}" {
          readobjBlockDepth -= 1
        } else if trimmed.hasSuffix("{") {
          readobjBlockDepth += 1
        } else if readobjBlockDepth == 1 && trimmed.hasPrefix("Name:") {
          let name = String(trimmed.dropFirst("Name:".count)).trimmingASCIIWhitespace()
          if !name.isEmpty {
            dlls.append(name)
          }
        }
        continue
      }

      let lower = trimmed.lowercasedASCII()
      if lower == "image has the following dependencies:"
        || lower == "image has the following delay load dependencies:"
      {
        inDumpbinSection = true
        continue
      }
      if inDumpbinSection {
        if lower == "summary" || lower.hasPrefix("dump of file") || trimmed.hasSuffix(":") {
          inDumpbinSection = false
        } else if lower.hasSuffix(".dll") {
          dlls.append(trimmed)
        }
      }
    }
    return dlls
  }

  private static func isWindowsSystemDLL(_ loweredName: String) -> Bool {
    Self.windowsSystemDLLs.contains(loweredName)
      || Self.hasAnyPrefix(loweredName, Self.windowsSystemAPISetPrefixes)
  }

  private static func windowsBasename(of path: String) -> String {
    var lastSep = path.startIndex
    var found = false
    for idx in path.indices where path[idx] == "/" || path[idx] == "\\" {
      lastSep = path.index(after: idx)
      found = true
    }
    return found ? String(path[lastSep...]) : path
  }
}
