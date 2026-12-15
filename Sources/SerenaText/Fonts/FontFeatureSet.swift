/// Up to eight OpenType feature overrides. Each tag contains four printable ASCII characters.
/// A zero value disables the feature. Remove a tag with `nil` to restore the font default.
/// Invalid tags and new tags beyond the eight-entry limit are ignored.
@frozen
public struct FontFeatureSet: BitwiseCopyable, Sendable, Hashable, ExpressibleByDictionaryLiteral {
  private var entries = InlineArray<8, UInt64>(repeating: 0)
  public private(set) var count: Int = 0

  public init() {}

  public init(dictionaryLiteral elements: (String, UInt32)...) {
    for (tag, value) in elements { self[tag] = value }
  }

  public subscript(tag: String) -> UInt32? {
    get {
      guard let rawTag = Self.parseTag(tag) else { return nil }
      return value(for: rawTag)
    }
    set {
      guard let rawTag = Self.parseTag(tag) else { return }
      set(rawTag, to: newValue)
    }
  }

  /// Explicit span features take precedence over inherited paragraph settings.
  func overriding(_ overrides: Self?) -> Self {
    guard var result = overrides else { return self }
    for i in 0..<count {
      let item = entry(i)
      if result.value(for: item.tag) == nil { result.set(item.tag, to: item.value) }
    }
    return result
  }

  private mutating func set(_ rawTag: UInt32, to newValue: UInt32?) {
    var index = 0
    while index < count && entry(index).tag < rawTag { index += 1 }
    let exists = index < count && entry(index).tag == rawTag
    if let newValue {
      if !exists {
        guard count < entries.count else { return }
        for i in stride(from: count, to: index, by: -1) { entries[i] = entries[i - 1] }
        count += 1
      }
      entries[index] = UInt64(rawTag) << 32 | UInt64(newValue)
    } else if exists {
      count -= 1
      for i in index..<count { entries[i] = entries[i + 1] }
      entries[count] = 0
    }
  }

  public static func == (lhs: Self, rhs: Self) -> Bool {
    guard lhs.count == rhs.count else { return false }
    for i in 0..<lhs.count where lhs.entries[i] != rhs.entries[i] { return false }
    return true
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(count)
    for i in 0..<count { hasher.combine(entries[i]) }
  }

  func entry(_ index: Int) -> (tag: UInt32, value: UInt32) {
    let item = entries[index]
    return (UInt32(item >> 32), UInt32(truncatingIfNeeded: item))
  }

  func value(for tag: UInt32) -> UInt32? {
    for i in 0..<count where entry(i).tag == tag { return entry(i).value }
    return nil
  }

  func enabledTags(defaults: Set<UInt32>) -> Set<UInt32> {
    var tags = defaults
    for i in 0..<count {
      let pair = entry(i)
      if pair.value == 0 {
        tags.remove(pair.tag)
      } else {
        tags.insert(pair.tag)
      }
    }
    return tags
  }

  private static func parseTag(_ tag: String) -> UInt32? {
    guard tag.utf8.count == 4 else { return nil }
    var raw: UInt32 = 0
    for byte in tag.utf8 {
      guard (32...126).contains(byte) else { return nil }
      raw = raw << 8 | UInt32(byte)
    }
    return raw
  }
}
