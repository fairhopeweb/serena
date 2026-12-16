#if canImport(FoundationEssentials)
  import FoundationEssentials
  import class Foundation.FileHandle
  import class Foundation.Pipe
  import class Foundation.Process
  import class Foundation.ProcessInfo
#else
  import Foundation
#endif
#if canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

struct Failure: Error, CustomStringConvertible {
  let description: String
  init(_ message: String) { description = message }
}

@main
struct Docs {
  static let usage = """
    Usage: scripts/build-docs.sh [options]

    Build the Serena homepage, the combined DocC site, llms.txt and llms-full.txt.

      --out-dir <dir>             Output site directory (default: .serena-docs-site)
      --scratch-path <dir>        SwiftPM scratch path (default: .build/docc-scratch)
      --hosting-base-path <path>  Static hosting base path (default: docs)
      --strict                    Treat DocC warnings as errors for every module
      --vercel-prebuilt           Also emit Build Output API v3 into .vercel/output
      --symbol-graph-dir <dir>    Use or write symbol graphs in <dir>
      --skip-build                Reuse existing symbol graphs in --symbol-graph-dir
      -h, --help                  Show this help message
    """

  static func main() {
    do {
      var args = CommandLine.arguments.dropFirst()
      guard let repo = args.popFirst(), let cwd = args.popFirst(),
        FileManager.default.changeCurrentDirectoryPath(cwd)
      else { throw Failure(usage) }
      if args.contains("--help") || args.contains("-h") { return print(usage) }
      try Docs(root: URL(filePath: repo), arguments: Array(args)).build()
    } catch {
      FileHandle.standardError.write(Data("ERROR: \(error)\n".utf8))
      exit(1)
    }
  }

  let root: URL
  var output: URL
  var scratch: URL
  var base = "docs"
  var graphs: URL?
  var strict = false
  var prebuilt = false
  var skipBuild = false

  init(root: URL, arguments: [String]) throws {
    self.root = root
    output = root.appending(path: ".serena-docs-site")
    scratch = root.appending(path: ".build/docc-scratch")
    var args = arguments[...]
    while let option = args.popFirst() {
      func value() throws -> String {
        guard let arg = args.popFirst(), !arg.isEmpty, !arg.hasPrefix("--") else {
          throw Failure("Missing value for \(option)")
        }
        return arg
      }
      switch option {
      case "--out-dir": output = try URL(filePath: value())
      case "--scratch-path": scratch = try URL(filePath: value())
      case "--symbol-graph-dir": graphs = try URL(filePath: value())
      case "--hosting-base-path":
        base = try value()
        if base.hasPrefix("/") { base.removeFirst() }
        if base.hasSuffix("/") { base.removeLast() }
      case "--strict": strict = true
      case "--vercel-prebuilt": prebuilt = true
      case "--skip-build": skipBuild = true
      default: throw Failure("Unknown option: \(option)\n\(Self.usage)")
      }
    }
    let segment = /[A-Za-z0-9_-][A-Za-z0-9._-]*/
    let parts = base.split(separator: "/", omittingEmptySubsequences: false)
    guard let first = parts.first, !Site.reserved.contains(first.lowercased()),
      parts.allSatisfy({ $0.wholeMatch(of: segment) != nil })
    else {
      throw Failure("Invalid hosting base path: \(base)")
    }
  }

  func checkPaths() throws {
    // Resolve each prefix: a leaf that doesn't exist yet may still have a symlink ancestor.
    let bundle = prebuilt ? root.appending(path: ".vercel/output") : nil
    let active = [output, graphs, bundle, skipBuild ? nil : scratch]
    let paths = active.compactMap { $0 }.map { url in
      var path = URL(filePath: "/")
      for part in url.standardizedFileURL.pathComponents.dropFirst() {
        path.append(component: part)
        if kind(path) == .typeSymbolicLink { path = path.resolvingSymlinksInPath() }
      }
      return path.path.lowercased() + "/"
    }.sorted()
    for (a, b) in zip(paths, paths.dropFirst()) where b.hasPrefix(a) {
      throw Failure("Overlapping output directories: \(a), \(b)")
    }
  }
}

func resolveDocC() throws -> String {
  var tools = ["docc"]
  #if os(macOS)
    for app in ["Xcode_27.3", "Xcode", "Xcode_27.2"] {
      let developer = "/Applications/\(app).app/Contents/Developer"
      tools.append("\(developer)/Toolchains/XcodeDefault.xctoolchain/usr/bin/docc")
    }
    if let path = try? run(["xcrun", "--find", "docc"], quiet: true) {
      tools.append(String(decoding: path.dropLast(), as: UTF8.self))
    }
  #endif
  var error = "Could not locate a runnable 'docc' binary (set DOCC_BIN to override)."
  if let override = ProcessInfo.processInfo.environment["DOCC_BIN"], !override.isEmpty {
    tools = [override]
    error = "DOCC_BIN='\(override)' is not executable"
  }
  for tool in tools where (try? run([tool, "convert", "--help"], quiet: true)) != nil {
    return tool
  }
  throw Failure(error)
}

@discardableResult
func run(_ command: [String], in directory: URL? = nil, quiet: Bool = false) throws -> Data {
  let process = Process()
  process.executableURL = URL(filePath: "/usr/bin/env")
  process.arguments = command
  if let directory { process.currentDirectoryURL = directory }
  let pipe = quiet ? Pipe() : nil
  if let pipe {
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
  }
  try process.run()
  let output = pipe?.fileHandleForReading.readDataToEndOfFile() ?? Data()
  process.waitUntilExit()
  guard process.terminationStatus == 0 else {
    throw Failure("Failed: \(command.joined(separator: " "))")
  }
  return output
}
