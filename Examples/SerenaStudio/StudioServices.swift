import Logging
import Observation
import Serena
import Subprocess

#if canImport(System)
  private import System
#else
  private import SystemPackage
#endif

/// One Git and loopback sample shared by the mounted scene, scene switches, and CLI summary.
@AppActor
@Observable
final class StudioTelemetry {
  typealias Probe = @Sendable (String) async -> (StudioGitSnapshot, StudioLoopbackStatus)

  private(set) var gitSnapshot = StudioGitSnapshot.deterministicFixture()
  private(set) var loopbackStatus = StudioLoopbackStatus.deterministicFixture()
  @ObservationIgnored private var pendingRepoPath: String?
  @ObservationIgnored private var waiters: [AsyncStream<Void>.Continuation]?
  private let probe: Probe

  init(repoPath: String?, probe: @escaping Probe = StudioTelemetry.probeServices) {
    self.pendingRepoPath = repoPath
    self.probe = probe
  }

  func loadIfNeeded() async {
    // The first mount owns the probe. Other mounts wait independently and can take over if
    // that mount disappears before publishing a sample.
    while waiters != nil, !Task.isCancelled {
      let (completion, signal) = AsyncStream<Void>.makeStream()
      waiters?.append(signal)
      for await _ in completion {}
    }
    guard let repoPath = pendingRepoPath, !Task.isCancelled else { return }
    waiters = []
    defer {
      for signal in waiters ?? [] { signal.finish() }
      waiters = nil
    }
    let (git, loopback) = await probe(repoPath)
    guard !Task.isCancelled else { return }
    pendingRepoPath = nil
    gitSnapshot = git
    loopbackStatus = loopback
  }

  @concurrent
  private static func probeServices(repoPath: String) async -> (
    StudioGitSnapshot, StudioLoopbackStatus
  ) {
    await SerenaLogging.withComponent("studio") { _ in
      let git = await StudioGitService.loadSnapshot(repoPath: repoPath)
      guard !Task.isCancelled else { return (git, .deterministicFixture()) }
      let loopback = await StudioLoopbackService.runSelfProbe(snapshot: git)
      return (git, loopback)
    }
  }
}

/// Single modified or untracked repository file reported by `git status --porcelain`.
struct StudioGitChange: Identifiable, Sendable, Equatable, Hashable {
  let id: String
  let path: String
  let displayName: String
  let statusCode: String
  let addedLines: Int
  let removedLines: Int
}

/// Recent repository commit parsed from `git log -n 10 --oneline`.
struct StudioGitCommit: Identifiable, Sendable, Equatable, Hashable {
  let id: String
  let hash: String
  let summary: String
}

/// Snapshot of local Git repository state loaded via `Subprocess` 1.0 or a deterministic fixture.
struct StudioGitSnapshot: Sendable, Equatable {
  let repoName: String
  let branch: String
  let isLive: Bool
  let changes: [StudioGitChange]
  let recentCommits: [StudioGitCommit]

  var totalAddedLines: Int {
    var total = 0
    for change in changes {
      total += change.addedLines
    }
    return total
  }

  var totalRemovedLines: Int {
    var total = 0
    for change in changes {
      total += change.removedLines
    }
    return total
  }

  /// Repeatable fixture used for deterministic `--scene` snapshots and headless tests.
  static func deterministicFixture() -> Self {
    Self(
      repoName: "serena",
      branch: "main",
      isLive: false,
      changes: [
        StudioGitChange(
          id: "split-diff",
          path: "Sources/SerenaCode/CodeAndDiffViews+Diff.swift",
          displayName: "DiffViews.swift",
          statusCode: "M",
          addedLines: 42,
          removedLines: 9
        ),
        StudioGitChange(
          id: "markdown-view",
          path: "Sources/SerenaMarkdown/MarkdownView.swift",
          displayName: "MarkdownView.swift",
          statusCode: "M",
          addedLines: 28,
          removedLines: 4
        ),
        StudioGitChange(
          id: "gpu-renderer",
          path: "Sources/SerenaGPU/WebGPURenderer.swift",
          displayName: "GPURenderer.swift",
          statusCode: "M",
          addedLines: 19,
          removedLines: 6
        ),
        StudioGitChange(
          id: "inspector-server",
          path: "Sources/SerenaInspector/InspectorServer.swift",
          displayName: "Inspector.swift",
          statusCode: "M",
          addedLines: 15,
          removedLines: 3
        ),
        StudioGitChange(
          id: "studio-services",
          path: "Examples/SerenaStudio/StudioServices.swift",
          displayName: "StudioServices.swift",
          statusCode: "A",
          addedLines: 184,
          removedLines: 0
        ),
      ],
      recentCommits: [
        StudioGitCommit(id: "c1", hash: "8a4f21c", summary: "Phase 8: SerenaStudio workbench"),
        StudioGitCommit(
          id: "c2", hash: "7c19e04", summary: "SerenaCode: SplitDiffView & Tokenizer"
        ),
        StudioGitCommit(id: "c3", hash: "6b03d8a", summary: "SerenaGPU: SDF uber-shader batching"),
        StudioGitCommit(id: "c4", hash: "5e92a11", summary: "SerenaText: Inter & JetBrains Mono"),
        StudioGitCommit(id: "c5", hash: "4d78c30", summary: "SerenaInspector: JSON-RPC 2.0 UDS"),
        StudioGitCommit(id: "c6", hash: "3a61b55", summary: "SerenaUI: SE-0506 ObservedSubtree"),
      ]
    )
  }
}

/// Real local Git reader built strictly on `Subprocess` 1.0 with deterministic fallback.
enum StudioGitService {
  private static let maxOutputBytes = 131_072
  private static let maxErrorBytes = 16_384

  /// Loads live Git state (`branch`, `status --porcelain`, `log -n 10 --oneline`) from `repoPath`.
  static func loadSnapshot(repoPath: String = ".") async -> StudioGitSnapshot {
    guard !repoPath.isEmpty && !repoPath.utf8.contains(0) else {
      return .deterministicFixture()
    }
    let workingDirectory = FilePath(repoPath)
    guard
      let branchRaw = await Self.runGit(
        arguments: ["--no-optional-locks", "rev-parse", "--abbrev-ref", "HEAD"],
        workingDirectory: workingDirectory
      )
    else {
      return .deterministicFixture()
    }
    let branch = branchRaw.trimmingASCIIWhitespace()
    guard !branch.isEmpty else {
      return .deterministicFixture()
    }

    let statusRaw =
      await Self.runGit(
        arguments: ["--no-optional-locks", "status", "--porcelain", "--"],
        workingDirectory: workingDirectory
      ) ?? ""
    let logRaw =
      await Self.runGit(
        arguments: ["--no-optional-locks", "log", "-n", "10", "--oneline", "--"],
        workingDirectory: workingDirectory
      ) ?? ""
    let topLevelRaw = await Self.runGit(
      arguments: ["--no-optional-locks", "rev-parse", "--show-toplevel"],
      workingDirectory: workingDirectory
    )

    let repoName = Self.resolveRepoName(topLevel: topLevelRaw, fallbackPath: repoPath)
    let parsedChanges = Self.parsePorcelainStatus(statusRaw)
    let parsedCommits = Self.parseOnelineLog(logRaw)

    return StudioGitSnapshot(
      repoName: repoName,
      branch: branch,
      isLive: true,
      changes: parsedChanges,
      recentCommits: parsedCommits
    )
  }

  /// Parses `git status --porcelain` lines into structured `StudioGitChange` entries.
  static func parsePorcelainStatus(_ raw: String) -> [StudioGitChange] {
    var result: [StudioGitChange] = []
    let lines = raw.split(separator: "\n", omittingEmptySubsequences: true)
    for (index, rawLine) in lines.enumerated() {
      let line = Self.stripTrailingCR(String(rawLine))
      guard line.count >= 4 else { continue }
      let bytes = Array(line.utf8)
      let xByte = bytes[0]
      let yByte = bytes[1]
      let rawPath = String(decoding: bytes[3...], as: UTF8.self).trimmingASCIIWhitespace()
      let path = Self.extractDestinationPath(rawPath)
      guard !path.isEmpty else { continue }
      let status = Self.normalizeStatusCode(indexByte: xByte, worktreeByte: yByte)
      let name = Self.lastPathComponent(path)
      let syntheticAdded = 6 + ((index * 7 + name.count) % 34)
      let syntheticRemoved = status == "A" || status == "?" ? 0 : ((index * 3 + 2) % 11)
      result.append(
        StudioGitChange(
          id: "git-\(index)-\(name)",
          path: path,
          displayName: name,
          statusCode: status,
          addedLines: syntheticAdded,
          removedLines: syntheticRemoved
        )
      )
      if result.count >= 12 {
        break
      }
    }
    return result
  }

  /// Parses `git log -n 10 --oneline` output into `StudioGitCommit` items.
  static func parseOnelineLog(_ raw: String) -> [StudioGitCommit] {
    var commits: [StudioGitCommit] = []
    let lines = raw.split(separator: "\n", omittingEmptySubsequences: true)
    for (index, rawLine) in lines.enumerated() {
      let line = String(rawLine).trimmingASCIIWhitespace()
      guard let splitIndex = line.firstIndex(of: " ") else { continue }
      let hash = String(line[..<splitIndex])
      let summary = String(line[line.index(after: splitIndex)...]).trimmingASCIIWhitespace()
      guard !hash.isEmpty else { continue }
      commits.append(
        StudioGitCommit(
          id: "commit-\(index)-\(hash)",
          hash: hash,
          summary: summary.isEmpty ? "(no message)" : summary
        )
      )
    }
    return commits
  }

  /// Read only tracked, unstaged changes. No HEAD is needed for a newly initialized worktree.
  @concurrent
  static func reviewPatch(at path: String) async -> StudioPatch? {
    guard !path.isEmpty, !path.utf8.contains(0),
      let output = await runGit(
        arguments: [
          "--no-optional-locks", "-c", "core.fsmonitor=false", "diff", "--patch", "--no-color",
          "--no-ext-diff", "--no-textconv", "--no-renames", "--no-relative", "--unified=3",
          "--inter-hunk-context=0", "--ignore-submodules=dirty", "--submodule=short", "--",
        ],
        workingDirectory: FilePath(path), limit: 4 * 1_024 * 1_024
      ), !Task.isCancelled
    else { return nil }
    return StudioPatch(output)
  }

  private static func runGit(
    arguments: [String],
    workingDirectory: FilePath,
    limit: Int = maxOutputBytes
  ) async -> String? {
    guard !Task.isCancelled else { return nil }
    let commandSummary = arguments.joined(separator: " ")
    do {
      let result = try await Subprocess.run(
        .name("git"),
        arguments: Arguments(arguments),
        environment: .inherit.updating([
          "GIT_DIR": nil, "GIT_WORK_TREE": nil, "GIT_INDEX_FILE": nil, "GIT_COMMON_DIR": nil,
        ]),
        workingDirectory: workingDirectory,
        output: .string(limit: limit),
        error: .string(limit: Self.maxErrorBytes)
      )
      guard result.terminationStatus.isSuccess else {
        Logger.current.debug(
          "Studio git command exited non-zero",
          metadata: [
            "serena.component": "studio.git",
            "command": "\(commandSummary)",
            "workingDirectory": "\(workingDirectory)",
            "status": "\(result.terminationStatus)",
          ]
        )
        return nil
      }
      return result.standardOutput
    } catch {
      Logger.current.warning(
        "Studio git command failed",
        error: error,
        metadata: [
          "serena.component": "studio.git",
          "command": "\(commandSummary)",
          "workingDirectory": "\(workingDirectory)",
        ]
      )
      return nil
    }
  }

  private static func resolveRepoName(topLevel: String?, fallbackPath: String) -> String {
    if let topLevel {
      let trimmed = topLevel.trimmingASCIIWhitespace()
      let candidate = Self.lastPathComponent(trimmed)
      if !candidate.isEmpty {
        return candidate
      }
    }
    let fallback = Self.lastPathComponent(fallbackPath)
    return fallback.isEmpty || fallback == "." ? "serena" : fallback
  }

  private static func extractDestinationPath(_ rawPath: String) -> String {
    let bytes = Array(rawPath.utf8)
    let arrow: [UInt8] = [0x20, 0x2D, 0x3E, 0x20]
    guard let matchStart = Self.firstByteSequenceIndex(of: arrow, in: bytes) else {
      return rawPath
    }
    let afterArrow = matchStart + arrow.count
    return String(decoding: bytes[afterArrow...], as: UTF8.self)
  }

  private static func firstByteSequenceIndex(of needle: [UInt8], in haystack: [UInt8]) -> Int? {
    guard !needle.isEmpty && haystack.count >= needle.count else { return nil }
    let lastStart = haystack.count - needle.count
    for start in 0...lastStart {
      var matched = true
      for offset in 0..<needle.count where haystack[start + offset] != needle[offset] {
        matched = false
        break
      }
      if matched {
        return start
      }
    }
    return nil
  }

  private static func normalizeStatusCode(indexByte: UInt8, worktreeByte: UInt8) -> String {
    if indexByte == 0x3F && worktreeByte == 0x3F {
      return "?"
    }
    if indexByte != 0x20 {
      return String(UnicodeScalar(indexByte))
    }
    if worktreeByte != 0x20 {
      return String(UnicodeScalar(worktreeByte))
    }
    return "M"
  }

  private static func lastPathComponent(_ path: String) -> String {
    let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
    guard let slash = trimmed.lastIndex(of: "/") else {
      return trimmed
    }
    return String(trimmed[trimmed.index(after: slash)...])
  }

  private static func stripTrailingCR(_ text: String) -> String {
    text.hasSuffix("\r") ? String(text.dropLast()) : text
  }
}
