private import SerenaCore

extension DynamicDependencyAudit {
  private static let windowsForbiddenLibraryPrefixes: [String] = [
    "sdl3", "libsdl3", "wgpu_native", "libwgpu_native", "accesskit", "libaccesskit",
    "_foundationicu", "lib_foundationicu", "foundationicu", "foundationinternationalization",
    "dispatch", "libdispatch",
  ]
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

  internal static func isWindowsForbiddenDLL(_ name: String) -> Bool {
    let normalized = Self.windowsBasename(of: name).lowercasedASCII()
    if normalized != "foundationessentials.dll",
      normalized.hasPrefix("foundation") || normalized.hasPrefix("libfoundation")
    {
      return true
    }
    return Self.hasAnyPrefix(normalized, Self.windowsForbiddenLibraryPrefixes)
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
