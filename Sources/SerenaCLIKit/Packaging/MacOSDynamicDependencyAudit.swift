private import SerenaCore

#if canImport(FoundationEssentials)
  private import FoundationEssentials
#else
  private import Foundation
#endif

/// Enforces that macOS Mach-O dependencies resolve per-slice to verified OS/Swift runtimes or
/// regular Mach-O `DYLIB` files packaged inside the target `.app` bundle.
internal enum MacOSDynamicDependencyAudit {
  internal struct Slice: Sendable, Equatable {
    internal let cputype: String
    internal let filetype: String
    internal let required: [String]
    internal let weak: [String]
    internal let rpaths: [String]
    internal let macOSSDK: String?
    internal let macOSMinimum: String?
  }

  private typealias RpathOrigin = (raw: String, dir: [String]?, abs: String)
  private typealias QueueEntry = (path: String, dir: [String]?, cpu: String, rpaths: [RpathOrigin])
  private enum BundleLookup {
    case inside(String, [String])
    case notFound
    case rejected(String)
  }

  private static let requiredCmds: Set<String> = [
    "cmd LC_LOAD_DYLIB", "cmd LC_REEXPORT_DYLIB",
    "cmd LC_LOAD_UPWARD_DYLIB", "cmd LC_LAZY_LOAD_DYLIB",
  ]
  private static let swiftOSRuntimes: Set<String> = [
    "libswiftCore.dylib", "libswiftCoreFoundation.dylib", "libswiftDarwin.dylib",
    "libswiftDispatch.dylib", "libswiftFoundation.dylib", "libswiftIOKit.dylib",
    "libswiftObjectiveC.dylib", "libswiftObservation.dylib", "libswiftSwiftOnoneSupport.dylib",
    "libswiftSynchronization.dylib", "libswiftSystem.dylib", "libswiftXPC.dylib",
    "libswift_Builtin_float.dylib", "libswift_Concurrency.dylib",
    "libswift_DarwinFoundation1.dylib", "libswift_DarwinFoundation2.dylib",
    "libswift_DarwinFoundation3.dylib", "libswift_RegexParser.dylib",
    "libswift_StringProcessing.dylib", "libswiftos.dylib", "libswiftCompatibilitySpan.dylib",
  ]

  /// Parses `otool -arch all -hv -l` output into per-slice headers, dylib loads, and `LC_RPATH`s.
  internal static func parseOtoolLoadOutput(_ output: String) -> [Slice] {
    var slices: [Slice] = []
    var cur: (cpu: String, file: String, req: [String], weak: [String], rpaths: [String])?
    var mode = 0
    var macOSSDK: String?
    var minimum: String?
    func flush() {
      guard let c = cur else { return }
      let weakOnly = c.weak.filter { !c.req.contains($0) }
      slices.append(
        Slice(
          cputype: c.cpu, filetype: c.file, required: c.req, weak: weakOnly, rpaths: c.rpaths,
          macOSSDK: macOSSDK, macOSMinimum: minimum)
      )
      cur = nil
      macOSSDK = nil
      minimum = nil
    }
    for raw in output.split(separator: "\n", omittingEmptySubsequences: false) {
      let line = String(raw).trimmingASCIIWhitespace()
      if line.hasPrefix("MH_MAGIC") {
        let cols = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        if cols.count >= 5 {
          flush()
          (cur, mode) = ((String(cols[1]), String(cols[4]), [], [], []), 0)
        }
      } else if line.hasPrefix("Load command ") {
        mode = 0
      } else if line == "cmd LC_BUILD_VERSION" {
        mode = 4
      } else if mode == 4, line == "platform MACOS" || line == "platform 1" {
        mode = 5
      } else if mode == 5, line.hasPrefix("minos ") {
        minimum = String(line.dropFirst(6)).trimmingASCIIWhitespace()
      } else if mode == 5, line.hasPrefix("sdk ") {
        macOSSDK = String(line.dropFirst(4)).trimmingASCIIWhitespace()
        mode = 0
      } else if line.hasPrefix("cmd ") {
        mode =
          Self.requiredCmds.contains(line)
          ? 1 : (line == "cmd LC_LOAD_WEAK_DYLIB" ? 2 : (line == "cmd LC_RPATH" ? 3 : 0))
      } else if mode == 1 || mode == 2, line.hasPrefix("name "), cur != nil {
        let p = Self.stripOffset(line.dropFirst(5))
        if !p.isEmpty {
          if mode == 1, cur?.req.contains(p) == false { cur?.req.append(p) }
          if mode == 2, cur?.weak.contains(p) == false { cur?.weak.append(p) }
        }
        mode = 0
      } else if mode == 3, line.hasPrefix("path "), cur != nil {
        let p = Self.stripOffset(line.dropFirst(5))
        if !p.isEmpty, cur?.rpaths.contains(p) == false { cur?.rpaths.append(p) }
        mode = 0
      }
    }
    flush()
    return slices
  }

  /// Each executable launches in its own dyld context. Even a shared library visited by
  /// the main app must be checked afresh with each helper's executable path and run paths.
  internal static func verify(
    binaryPath: String, appBundlePath: String?, extraLibraries: [String] = [],
    extraExecutables: [String] = [], expectedSDK: String? = nil
  ) async throws(PackageError) -> DynamicDependencyAuditReport {
    var system: [String] = []
    var bundled: [String] = []
    var external: [String] = []
    var covered: Set<String> = []
    var cache: [String: [Slice]] = [:]
    for path in extraExecutables + [binaryPath] {
      let main = path == binaryPath
      let report = try await verifyGraph(
        binaryPath: path, appBundlePath: appBundlePath,
        extraLibraries: main ? extraLibraries : [], expectedSDK: main ? expectedSDK : nil,
        covered: &covered, cache: &cache)
      for dep in report.systemDependencies where !system.contains(dep) { system.append(dep) }
      for dep in report.bundleRelativeDependencies where !bundled.contains(dep) {
        bundled.append(dep)
      }
      external += report.externalDependencies.map { main ? $0 : "\(path): \($0)" }
    }
    return DynamicDependencyAuditReport(
      systemDependencies: system, bundleRelativeDependencies: bundled,
      externalDependencies: external)
  }

  private static func verifyGraph(
    binaryPath: String, appBundlePath: String?, extraLibraries: [String], expectedSDK: String?,
    covered: inout Set<String>, cache: inout [String: [Slice]]
  ) async throws(PackageError) -> DynamicDependencyAuditReport {
    let root = appBundlePath.map(Self.canonical)
    let (binPath, execDir): (String, [String]?)
    if let root {
      guard let rel = Self.relativeInRawBundle(binaryPath, rawBundle: appBundlePath, root: root),
        case .inside(let p, let d) = Self.resolveInBundle(
          root: root, base: [], absBase: root, rel: rel)
      else { throw .verificationFailed(reason: "Staged binary '\(binaryPath)' escapes bundle") }
      (binPath, execDir) = (p, d)
    } else {
      (binPath, execDir) = (Self.canonical(binaryPath), nil)
    }
    let execAbs = PackageFileSystem.parentDirectory(of: binPath)
    let rootSlices = try await Self.loadSlices(at: binPath, cache: &cache)
    guard !rootSlices.isEmpty, rootSlices.allSatisfy({ $0.filetype == "EXECUTE" }) else {
      throw .verificationFailed(reason: "Staged binary '\(binaryPath)' is not a Mach-O executable")
    }
    guard Set(rootSlices.map(\.cputype)).count == rootSlices.count else {
      throw .verificationFailed(reason: "Ambiguous duplicate CPU slices in '\(binaryPath)'")
    }

    if let expectedSDK {
      for slice in rootSlices where slice.macOSSDK != expectedSDK {
        throw .verificationFailed(
          reason: "\(binaryPath) (\(slice.cputype)) LC_BUILD_VERSION sdk "
            + "\(slice.macOSSDK ?? "missing") differs from active macOS SDK \(expectedSDK). "
            + "Relink the executable with the active SDK and -platform_version macos.")
      }
    }

    var queue: [QueueEntry] = rootSlices.map { (binPath, execDir, $0.cputype, []) }
    var visited = Set(rootSlices.map { "\(binPath)|\($0.cputype)" })
    var (sys, bun, vio) = ([String](), [String](), [String]())
    try await Self.drain(
      &queue, visited: &visited, root: root, execDir: execDir, execAbs: execAbs,
      cache: &cache, sys: &sys, bun: &bun, vio: &vio
    )
    // Check unreferenced libraries in the main context only after all executable graphs.
    // Helper-private libraries may depend on the helper's own @executable_path.
    covered.formUnion(visited)
    if let root, !extraLibraries.isEmpty {
      try await Self.enqueueExtras(
        extraLibraries, rawBundle: appBundlePath, root: root, rootSlices: rootSlices,
        execDir: execDir, execAbs: execAbs, cache: &cache, queue: &queue, visited: &covered,
        vio: &vio
      )
      try await Self.drain(
        &queue, visited: &visited, root: root, execDir: execDir, execAbs: execAbs,
        cache: &cache, sys: &sys, bun: &bun, vio: &vio
      )
    }
    return DynamicDependencyAuditReport(
      systemDependencies: sys, bundleRelativeDependencies: bun, externalDependencies: vio
    )
  }
}

extension MacOSDynamicDependencyAudit {
  private static func loadSlices(
    at path: String, cache: inout [String: [Slice]]
  ) async throws(PackageError) -> [Slice] {
    if let hit = cache[path] { return hit }
    let out = try await PackageCommandRunner.run(
      "otool", arguments: ["-arch", "all", "-hv", "-l", path])
    let parsed = Self.parseOtoolLoadOutput(out.stdout)
    cache[path] = parsed
    return parsed
  }

  private static func drain(
    _ queue: inout [QueueEntry], visited: inout Set<String>, root: String?, execDir: [String]?,
    execAbs: String, cache: inout [String: [Slice]], sys: inout [String], bun: inout [String],
    vio: inout [String]
  ) async throws(PackageError) {
    while !queue.isEmpty {
      let item = queue.removeFirst()
      let matching = try await Self.loadSlices(at: item.path, cache: &cache).filter {
        $0.cputype == item.cpu
      }
      guard matching.count == 1, let slice = matching.first else {
        let msg = "\(item.path) (ambiguous or missing \(item.cpu) slice)"
        if !vio.contains(msg) { vio.append(msg) }
        continue
      }
      let absDir = PackageFileSystem.parentDirectory(of: item.path)
      let active: [RpathOrigin] = slice.rpaths.map { ($0, item.dir, absDir) } + item.rpaths
      for (dep, req) in slice.required.map({ ($0, true) }) + slice.weak.map({ ($0, false) }) {
        let hit = Self.resolveDep(
          dep, required: req, root: root, execDir: execDir, execAbs: execAbs,
          loaderDir: item.dir, loaderAbs: absDir, rpaths: active
        )
        if let target = hit.bundled {
          let targets = try await Self.loadSlices(at: target.0, cache: &cache).filter {
            $0.cputype == item.cpu && $0.filetype == "DYLIB"
          }
          guard targets.count == 1 else {
            let reason = targets.isEmpty ? "missing" : "ambiguous duplicate"
            let msg = "\(dep) (\(reason) \(item.cpu) DYLIB slice)"
            if !vio.contains(msg) { vio.append(msg) }
            continue
          }
          if !bun.contains(dep) { bun.append(dep) }
          if visited.insert("\(target.0)|\(item.cpu)").inserted {
            queue.append((target.0, target.1, item.cpu, active))
          }
        } else if hit.isSystem {
          if !sys.contains(dep) { sys.append(dep) }
        } else if let err = hit.error, !vio.contains(err) {
          vio.append(err)
        }
      }
    }
  }

  private static func enqueueExtras(
    _ extras: [String], rawBundle: String?, root: String, rootSlices: [Slice], execDir: [String]?,
    execAbs: String, cache: inout [String: [Slice]], queue: inout [QueueEntry],
    visited: inout Set<String>, vio: inout [String]
  ) async throws(PackageError) {
    for extra in extras {
      guard let rel = Self.relativeInRawBundle(extra, rawBundle: rawBundle, root: root),
        case .inside(let path, let dir) = Self.resolveInBundle(
          root: root, base: [], absBase: root, rel: rel)
      else {
        let msg = "\(extra) (missing or outside bundle)"
        if !vio.contains(msg) { vio.append(msg) }
        continue
      }
      let slices = try await Self.loadSlices(at: path, cache: &cache).filter {
        $0.filetype == "DYLIB"
      }
      guard !slices.isEmpty, Set(slices.map(\.cputype)).count == slices.count else {
        let msg = "\(extra) (invalid or ambiguous Mach-O DYLIB)"
        if !vio.contains(msg) { vio.append(msg) }
        continue
      }
      for s in slices where visited.insert("\(path)|\(s.cputype)").inserted {
        let rootRpaths =
          rootSlices.first(where: { $0.cputype == s.cputype })?.rpaths.map {
            ($0, execDir, execAbs)
          } ?? []
        queue.append((path, dir, s.cputype, rootRpaths))
      }
    }
  }

  private static func resolveDep(
    _ dep: String, required: Bool, root: String?, execDir: [String]?, execAbs: String,
    loaderDir: [String]?, loaderAbs: String, rpaths: [RpathOrigin]
  ) -> (isSystem: Bool, bundled: (String, [String])?, error: String?) {
    if dep.hasPrefix("/"), !dep.contains("\0"), !dep.split(separator: "/").contains(".."),
      dep.hasPrefix("/System/Library/") || dep.hasPrefix("/usr/lib/")
    {
      return (true, nil, nil)
    }
    if dep.hasPrefix("@executable_path/") || dep.hasPrefix("@loader_path/") {
      let isExec = dep.hasPrefix("@executable_path/")
      let res = Self.resolveInBundle(
        root: root, base: isExec ? execDir : loaderDir,
        absBase: isExec ? execAbs : loaderAbs, rel: String(dep.dropFirst(isExec ? 17 : 13))
      )
      return Self.mapLookup(res, dep: dep, required: required)
    }
    guard dep.hasPrefix("@rpath/") else { return (false, nil, dep) }
    let suffix = String(dep.dropFirst(7))
    guard !suffix.isEmpty, !suffix.contains("\0") else { return (false, nil, dep) }
    for (raw, rpathDir, rpathAbs) in rpaths {
      if raw == "/usr/lib/swift" || raw == "/usr/lib/swift/" {
        if !suffix.contains("/"), Self.swiftOSRuntimes.contains(suffix) { return (true, nil, nil) }
        continue
      }
      if raw == "@executable_path" || raw.hasPrefix("@executable_path/")
        || raw == "@loader_path" || raw.hasPrefix("@loader_path/")
      {
        let isExec = raw.hasPrefix("@executable_path")
        let rest = raw.dropFirst(isExec ? 16 : 12)
        let rel = rest.isEmpty ? suffix : "\(rest.dropFirst())/\(suffix)"
        let res = Self.resolveInBundle(
          root: root, base: isExec ? execDir : rpathDir,
          absBase: isExec ? execAbs : rpathAbs, rel: rel
        )
        if case .notFound = res { continue }
        return Self.mapLookup(res, dep: dep, required: required)
      } else if PackageFileSystem.fileExists(at: "\(raw)/\(suffix)") {
        return (false, nil, "\(dep) (resolves outside bundle: \(raw)/\(suffix))")
      }
    }
    return (false, nil, required ? "\(dep) (missing from bundle)" : nil)
  }

  private static func mapLookup(
    _ res: BundleLookup, dep: String, required: Bool
  ) -> (isSystem: Bool, bundled: (String, [String])?, error: String?) {
    switch res {
    case .inside(let p, let d): return (false, (p, d), nil)
    case .rejected(let why): return (false, nil, "\(dep) (\(why))")
    case .notFound: return (false, nil, required ? "\(dep) (missing from bundle)" : nil)
    }
  }

  /// Walks each component from `root` without pre-collapsing `..`, rejecting missing intermediates,
  /// non-directory traversals, absolute symlinks at any hop, and bundle escapes.
  private static func resolveInBundle(
    root: String?, base: [String]?, absBase: String, rel: String
  ) -> BundleLookup {
    guard !rel.isEmpty, !rel.contains("\0"), !rel.hasSuffix("/") else {
      return .rejected("invalid path")
    }
    guard let root, let base else {
      return PackageFileSystem.fileExists(at: "\(absBase)/\(rel)")
        ? .rejected("outside bundle") : .notFound
    }
    var resolved = base
    var pending = Array(rel.split(separator: "/").map(String.init).reversed())
    var symlinks = 0
    while let part = pending.popLast() {
      if part == "." { continue }
      if part == ".." {
        guard !resolved.isEmpty else { return .rejected("escapes bundle") }
        resolved.removeLast()
        continue
      }
      let cand = "\(root)/\((resolved + [part]).joined(separator: "/"))"
      guard let attrs = try? FileManager.default.attributesOfItem(atPath: cand) else {
        return .notFound
      }
      let type = attrs[.type] as? FileAttributeType
      if type == .typeSymbolicLink {
        symlinks += 1
        guard symlinks <= 40,
          let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: cand),
          !dest.hasPrefix("/")
        else { return .rejected("unsafe or absolute symlink") }
        pending.append(contentsOf: dest.split(separator: "/").map(String.init).reversed())
      } else if !pending.isEmpty && type != .typeDirectory {
        return .notFound
      } else {
        resolved.append(part)
      }
    }
    guard !resolved.isEmpty else { return .rejected("not a regular file") }
    let finalPath = "\(root)/\(resolved.joined(separator: "/"))"
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: finalPath),
      (attrs[.type] as? FileAttributeType) == .typeRegular
    else { return .rejected("not a regular file") }
    return .inside(finalPath, Array(resolved.dropLast()))
  }

  private static func relativeInRawBundle(
    _ path: String, rawBundle: String?, root: String
  ) -> String? {
    let absPath = path.hasPrefix("/") ? path : URL(fileURLWithPath: path).path
    if let rawBundle {
      var absRoot = rawBundle.hasPrefix("/") ? rawBundle : URL(fileURLWithPath: rawBundle).path
      while absRoot.count > 1 && absRoot.hasSuffix("/") { absRoot.removeLast() }
      if absPath.hasPrefix("\(absRoot)/") { return String(absPath.dropFirst(absRoot.count + 1)) }
    }
    return absPath.hasPrefix("\(root)/") ? String(absPath.dropFirst(root.count + 1)) : nil
  }

  private static func canonical(_ path: String) -> String {
    var out = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    while out.count > 1 && out.hasSuffix("/") { out.removeLast() }
    return out
  }

  private static func stripOffset(_ raw: Substring) -> String {
    let text = String(raw).trimmingASCIIWhitespace()
    guard text.hasSuffix(")"), let i = text.lastIndex(of: "("), text[i...].hasPrefix("(offset ")
    else { return text }
    return String(text[..<i]).trimmingASCIIWhitespace()
  }
}
