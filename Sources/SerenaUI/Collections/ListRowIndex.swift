public import SerenaRuntime

/// One change to list order. All positions refer to the collection immediately before this edit.
/// Optional heights are relative to the start of the insertion.
public struct ListSplice: Sendable, Equatable {
  public let removing: Range<Int>
  public let inserting: Int
  public let measuredHeights: [Double?]

  public init(removing: Range<Int>, inserting: Int, measuredHeights: [Double?] = []) {
    self.removing = removing
    self.inserting = inserting
    self.measuredHeights = measuredHeights
  }

  internal func resultingCount(_ count: Int) -> Int? {
    guard removing.lowerBound >= 0, removing.upperBound <= count, inserting >= 0 else {
      return nil
    }
    let remaining = count - removing.count
    guard inserting < Int.max - remaining else { return nil }
    return remaining + inserting
  }

  internal func translated(_ index: Int) -> Int {
    if index < removing.lowerBound { return index }
    if index < removing.upperBound { return removing.lowerBound }
    return index - removing.count + inserting
  }
}

/// A versioned, uniquely keyed collection for large, frequently edited feeds.
///
/// Return the edits in application order, an empty array for an unchanged version, or nil when
/// the journal has expired. Change the identity when switching to an unrelated dataset. Maintain
/// an O(1) inverse lookup for the same keys passed to List or LazyVStack. All positions are
/// zero-based offsets from startIndex. The list applies k edits in O(k log N), plus the cost
/// of seeding any supplied heights. Plain random-access collections use O(N) prefix and suffix
/// comparison and an O(N) key map, a convenience for smaller datasets.
public protocol SpliceableCollection: RandomAccessCollection {
  @AppActor var listIdentity: AnyHashable { get }
  @AppActor var listVersion: UInt64 { get }
  @AppActor func listSplices(since version: UInt64) -> [ListSplice]?
  @AppActor func listIndex(for key: AnyHashable) -> Int?
}

@AppActor
internal final class ListRowSource {
  let journal: (any SpliceableCollection)?
  let range: Range<Int>?
  let key: @AppActor (Int) -> AnyHashable

  init<Data: RandomAccessCollection, ID: Hashable>(_ data: Data, id: KeyPath<Data.Element, ID>) {
    journal = data as? any SpliceableCollection
    range = id == \Int.self ? data as? Range<Int> : nil
    key = { AnyHashable(data[data.index(data.startIndex, offsetBy: $0)][keyPath: id]) }
  }
}

@AppActor
internal struct ListRowIndex {
  private enum Binding {
    case unbound
    case positional
    case integerRange(Range<Int>)
    case keyed([AnyHashable: Int])
    case journal(AnyHashable, UInt64)
  }

  private var binding = Binding.unbound
  // The mounted scroll registration keeps the data alive. A collection can own its controller.
  private weak var source: ListRowSource?

  var isBound: Bool {
    if case .unbound = binding { return false }
    return true
  }

  func rowIndex(for key: AnyHashable) -> Int? {
    switch binding {
    case .unbound: return nil
    case .positional: return key.base as? Int
    case .integerRange(let range):
      guard let i = key.base as? Int, range.contains(i) else { return nil }
      return i - range.lowerBound
    case .keyed(let map): return map[key]
    case .journal: return source?.journal?.listIndex(for: key)
    }
  }

  mutating func synchronize(_ data: ListRowSource?, from count: Int, to total: Int)
    -> [ListSplice]?
  {
    let end = min(count, total)
    let tail =
      count == total ? [] : [ListSplice(removing: end..<count, inserting: total - end)]
    source = data
    guard let data else {
      defer { binding = .positional }
      if case .positional = binding { return tail }
      return isBound ? nil : tail
    }
    if let journal = data.journal {
      let identity = journal.listIdentity
      let version = journal.listVersion
      defer { binding = .journal(identity, version) }
      guard case .journal(let prior, let serial) = binding, identity == prior else {
        return isBound ? nil : tail
      }
      return serial == version ? [] : journal.listSplices(since: serial)
    }
    if let range = data.range {
      defer { binding = .integerRange(range) }
      guard case .integerRange(let prior) = binding else { return isBound ? nil : tail }
      return Self.rangeEdits(from: prior, to: range)
    }
    guard case .keyed(let map) = binding else {
      let edits = isBound ? nil : tail
      binding = .keyed(Self.map(data, count: total))
      return edits
    }
    var prefix = 0
    while prefix < end && map[data.key(prefix)] == prefix { prefix += 1 }
    if prefix == end && count == total { return [] }
    var suffix = 0
    while suffix < end - prefix && map[data.key(total - 1 - suffix)] == count - 1 - suffix {
      suffix += 1
    }
    binding = .keyed(Self.map(data, count: total))
    return [ListSplice(removing: prefix..<(count - suffix), inserting: total - prefix - suffix)]
  }

  private static func map(_ data: ListRowSource, count: Int) -> [AnyHashable: Int] {
    var map = [AnyHashable: Int](minimumCapacity: count)
    for i in 0..<count { map[data.key(i)] = i }
    return map
  }

  private static func rangeEdits(from prior: Range<Int>, to next: Range<Int>) -> [ListSplice] {
    if prior == next { return [] }
    let common = prior.clamped(to: next)
    if common.isEmpty { return [ListSplice(removing: 0..<prior.count, inserting: next.count)] }
    let removed = common.lowerBound - prior.lowerBound
    let inserted = common.lowerBound - next.lowerBound
    let end = inserted + common.count
    return [
      ListSplice(removing: (removed + common.count)..<prior.count, inserting: next.count - end),
      ListSplice(removing: 0..<removed, inserting: inserted),
    ]
  }
}
