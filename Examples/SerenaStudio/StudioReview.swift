import Observation
import Serena

/// Preserve Git's patch markers and file headers so a copied row is the actual diff text.
struct StudioPatch: Sendable {
  let rows: [String]
  let hunks: [Int]

  init?(_ text: String) {
    // Bound both the row index and the cost of shaping any one visible line.
    var rows: [String] = []
    var hunks: [Int] = []
    var inHeader = true
    for line in text.split(maxSplits: 100_000, whereSeparator: { $0 == "\n" || $0 == "\r\n" }) {
      guard rows.count < 100_000, line.utf8.count <= 16_384 else { return nil }
      if line.hasPrefix("diff --") { inHeader = true }
      if line.hasPrefix("@@") {
        hunks.append(rows.count)
        inHeader = false
      }
      // Git terminates paths containing spaces with a tab. Keep tabs in source lines intact.
      let pathHeader = inHeader && (line.hasPrefix("--- ") || line.hasPrefix("+++ "))
      rows.append(String(pathHeader && line.last == "\t" ? line.dropLast() : line))
    }
    self.rows = rows
    self.hunks = hunks
  }
}

/// The editor and the detached inspector share the same immutable patch and navigation cursor.
@AppActor
@Observable
final class StudioReview {
  enum Load {
    case loading
    case failed
    case ready(StudioPatch)
  }

  static let rowHeight: Float = 26
  let list = ListController(count: 0, estimatedRowHeight: Double(rowHeight))
  private var attempts = AttemptSequence()
  private(set) var load = Load.loading
  private(set) var path: String
  var draft: String
  var search = "" {
    didSet {
      if search != oldValue { searchResult = nil }
    }
  }
  private(set) var cursor: Int?
  private(set) var searchResult: String?
  var attempt: Attempt { attempts.current }
  var isLoading: Bool {
    if case .loading = load { return true }
    return false
  }

  typealias Reader = @Sendable (String) async -> StudioPatch?
  private let read: Reader
  @ObservationIgnored private var waiters: [Attempt: [AsyncStream<Void>.Continuation]] = [:]

  init(path: String, read: @escaping Reader = StudioGitService.reviewPatch) {
    self.path = path
    draft = path
    self.read = read
  }

  var selection: Binding<Int?> {
    Binding(
      get: { self.cursor },
      set: { index in
        guard case .ready(let patch) = self.load, let index, patch.rows.indices.contains(index),
          index != self.cursor
        else { return }
        self.cursor = index
        self.searchResult = nil
      }
    )
  }

  var summary: String {
    switch load {
    case .loading: "Reading unstaged changes…"
    case .failed: "Cannot read the patch. Check the repository path and patch size, then retry."
    case .ready(let patch) where patch.rows.isEmpty: "No unstaged changes to tracked files."
    case .ready(let patch): "\(patch.rows.count) patch lines · \(patch.hunks.count) hunks"
    }
  }

  func open() {
    path = draft
    reload()
  }

  func reload() {
    let previous = attempts.current
    _ = attempts.next()
    for signal in waiters.removeValue(forKey: previous) ?? [] { signal.finish() }
    load = .loading
    cursor = nil
    searchResult = nil
    list.reset(count: 0)
  }

  func loadIfNeeded(for token: Attempt) async {
    // Each mounted window waits independently. If the owner closes, a surviving window
    // takes over without publishing the cancelled result or delaying a newer attempt.
    while token == attempt, waiters[token] != nil, !Task.isCancelled {
      let (completion, signal) = AsyncStream<Void>.makeStream()
      waiters[token]?.append(signal)
      for await _ in completion {}
    }
    guard token == attempt, case .loading = load, !Task.isCancelled else { return }
    waiters[token] = []
    defer {
      for signal in waiters.removeValue(forKey: token) ?? [] { signal.finish() }
    }
    let targetPath = path
    let patch = await read(targetPath)
    guard token == attempt, case .loading = load, !Task.isCancelled else { return }
    guard let patch else {
      load = .failed
      return
    }
    list.reset(count: patch.rows.count)
    load = .ready(patch)
  }

  func nextHunk() {
    guard case .ready(let patch) = load,
      let target = patch.hunks.first(where: { $0 > (cursor ?? -1) }) ?? patch.hunks.first
    else { return }
    searchResult = nil
    reveal(target)
  }

  func findNext() {
    guard case .ready(let patch) = load, !search.isEmpty else { return }
    let start = searchResult == nil ? 0 : (cursor ?? -1) + 1
    let query = search
    let matches: (Int) -> Bool = { patch.rows[$0].contains(query) }
    guard
      let target = (start..<patch.rows.count).first(where: matches)
        ?? (0..<start).first(where: matches)
    else {
      searchResult = "No matches"
      return
    }
    searchResult = "Match at line \(target + 1)"
    reveal(target)
  }

  private func reveal(_ index: Int) {
    cursor = index
    list.scrollTo(rowIndex: index, anchor: .center)
  }
}
