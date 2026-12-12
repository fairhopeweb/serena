/// Unicode Arabic Joining Type (`ArabicShaping.txt`) governing cursive script shaping.
@frozen
package enum ArabicJoiningType: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  /// Does not join on either side (`U`, including ZWNJ `U+200C`).
  case nonJoining = 0
  /// Joins only to the preceding character (`R`, e.g., Alef, Dal, Reh, Waw).
  case right = 1
  /// Joins to both preceding and following characters (`D`, e.g., Beh, Seen, Lam, Meem).
  case dual = 2
  /// Joins only to the following character (`L`, e.g., Manichaean/Syriac left-joining letters).
  case left = 3
  /// Causes adjacent characters to join without taking a positional form itself (`C`, ZWJ/Tatweel).
  case joinCausing = 4
  /// Combining marks and format characters ignored when determining neighbor joining (`T`).
  case transparent = 5

  /// `true` when this type can connect to a preceding left-joining/dual/join-causing glyph.
  @inlinable
  package var joinsRight: Bool {
    self == .right || self == .dual || self == .joinCausing
  }

  /// `true` when this type can connect to a following right-joining/dual/join-causing glyph.
  @inlinable
  package var joinsLeft: Bool {
    self == .left || self == .dual || self == .joinCausing
  }
}

/// Resolved positional joining form selecting OpenType `GSUB` Arabic feature lookups.
@frozen
package enum ArabicJoiningForm: UInt8, BitwiseCopyable, Sendable, Equatable, Hashable {
  case none = 0
  case isolated = 1
  case initial = 2
  case medial = 3
  case final = 4

  /// OpenType `GSUB` feature tag (`isol`, `init`, `medi`, `fina`) for this positional form.
  @inlinable
  package var featureTag: UInt32? {
    switch self {
    case .none: return nil
    case .isolated: return 0x6973_6F6C  // 'isol'
    case .initial: return 0x696E_6974  // 'init'
    case .medial: return 0x6D65_6469  // 'medi'
    case .final: return 0x6669_6E61  // 'fina'
    }
  }
}

/// Pure-Swift Unicode Chapter 9 Arabic/Syriac/N'Ko/Mandaic cursive joining engine.
package enum ArabicShaping {
  /// Mandatory OpenType `GSUB` feature tags applied before positional forms (`ccmp`, `locl`).
  package static let preJoiningFeatureTags: [UInt32] = [
    0x6363_6D70,  // 'ccmp'
    0x6C6F_636C,  // 'locl'
  ]

  /// Positional OpenType `GSUB` feature tags gated per glyph by `ArabicJoiningForm`.
  package static let positionalFeatureTags: [UInt32] = [
    0x6973_6F6C,  // 'isol'
    0x696E_6974,  // 'init'
    0x6D65_6469,  // 'medi'
    0x6669_6E61,  // 'fina'
  ]

  /// Mandatory OpenType `GSUB` feature tags applied after positional forms (including Lam-Alef).
  package static let postJoiningFeatureTags: [UInt32] = [
    0x726C_6967,  // 'rlig'
    0x6361_6C74,  // 'calt'
    0x6C69_6761,  // 'liga'
    0x636C_6967,  // 'clig'
  ]

  /// Returns `true` when `scalars` contains any cursive-joining Arabic, Syriac, N'Ko, or Mandaic
  /// character requiring positional `isol`/`init`/`medi`/`fina` shaping.
  package static func containsArabicJoiningScript(_ scalars: [Unicode.Scalar]) -> Bool {
    for scalar in scalars {
      let v = scalar.value
      switch v {
      case 0x0600...0x06FF, 0x0700...0x074F, 0x0750...0x077F,
        0x07C0...0x07FF, 0x0840...0x085F, 0x0870...0x08FF:
        return true
      default:
        continue
      }
    }
    return false
  }

  /// Classifies a single Unicode scalar's cursive joining behavior per Unicode `ArabicShaping.txt`.
  package static func joiningType(of scalar: Unicode.Scalar) -> ArabicJoiningType {
    let v = scalar.value
    if v == 0x200C { return .nonJoining }  // ZWNJ explicitly breaks joining
    if v == 0x200D { return .joinCausing }  // ZWJ explicitly forces joining
    switch v {
    case 0x0600...0x06FF:
      return arabicBlockJoiningType(v)
    case 0x0700...0x074F:
      return syriacBlockJoiningType(v)
    case 0x0750...0x077F:
      return arabicSupplementJoiningType(v)
    case 0x07C0...0x07FF:
      return nkoBlockJoiningType(v)
    case 0x0840...0x085F:
      return mandaicBlockJoiningType(v)
    case 0x0870...0x08FF:
      return arabicExtendedJoiningType(v)
    default:
      return isGeneralTransparent(v) ? .transparent : .nonJoining
    }
  }

  /// Computes per-scalar positional joining forms (`isol`, `init`, `medi`, `fina`, or `.none`)
  /// across `scalars`, transparently skipping combining marks and honoring ZWJ/ZWNJ controls.
  package static func computeJoiningForms(for scalars: [Unicode.Scalar]) -> [ArabicJoiningForm] {
    let count = scalars.count
    guard count > 0 else { return [] }
    var types: [ArabicJoiningType] = []
    types.reserveCapacity(count)
    for sc in scalars {
      types.append(joiningType(of: sc))
    }

    var forms = [ArabicJoiningForm](repeating: .none, count: count)
    var prevNonTransparent: ArabicJoiningType = .nonJoining

    for idx in 0..<count {
      let current = types[idx]
      if current == .transparent {
        continue
      }
      var nextNonTransparent: ArabicJoiningType = .nonJoining
      var scan = idx + 1
      while scan < count {
        if types[scan] != .transparent {
          nextNonTransparent = types[scan]
          break
        }
        scan += 1
      }

      let joinsPrev = prevNonTransparent.joinsLeft
      let joinsNext = nextNonTransparent.joinsRight
      switch current {
      case .dual:
        if joinsPrev && joinsNext {
          forms[idx] = .medial
        } else if joinsPrev {
          forms[idx] = .final
        } else if joinsNext {
          forms[idx] = .initial
        } else {
          forms[idx] = .isolated
        }
      case .right:
        forms[idx] = joinsPrev ? .final : .isolated
      case .left:
        forms[idx] = joinsNext ? .initial : .isolated
      case .joinCausing, .nonJoining, .transparent:
        forms[idx] = .none
      }
      prevNonTransparent = current
    }
    return forms
  }
}

extension ArabicShaping {
  private static func arabicBlockJoiningType(_ v: UInt32) -> ArabicJoiningType {
    switch v {
    case 0x0640:
      return .joinCausing
    case 0x0610...0x061A, 0x061C, 0x064B...0x065F, 0x0670,
      0x06D6...0x06DC, 0x06DF...0x06E4, 0x06E7...0x06E8, 0x06EA...0x06ED:
      return .transparent
    case 0x0600...0x060F, 0x061B, 0x061D...0x061F, 0x0621, 0x0660...0x066D,
      0x0674, 0x06D4, 0x06DD, 0x06DE, 0x06E5...0x06E6, 0x06E9,
      0x06F0...0x06F9, 0x06FD...0x06FE:
      return .nonJoining
    case 0x0622...0x0625, 0x0627, 0x0629, 0x062F...0x0632, 0x0648,
      0x0671...0x0673, 0x0675...0x0677, 0x0688...0x0699,
      0x06C0, 0x06C3...0x06CB, 0x06CD, 0x06CF, 0x06D2...0x06D3,
      0x06D5, 0x06EE...0x06EF:
      return .right
    default:
      return .dual
    }
  }

  private static func arabicSupplementJoiningType(_ v: UInt32) -> ArabicJoiningType {
    switch v {
    case 0x0759...0x075B, 0x076B...0x076C, 0x0771, 0x0773...0x0774, 0x0778...0x0779:
      return .right
    default:
      return .dual
    }
  }

  private static func arabicExtendedJoiningType(_ v: UInt32) -> ArabicJoiningType {
    switch v {
    case 0x0897...0x089F, 0x08CA...0x08E1, 0x08E3...0x08FF:
      return .transparent
    case 0x0888, 0x0890...0x0891, 0x08E2:
      return .nonJoining
    case 0x0870...0x0882, 0x08AA...0x08AC, 0x08AE, 0x08B1...0x08B2, 0x08B9:
      return .right
    case 0x0883...0x0887, 0x0889...0x088E, 0x08A0...0x08A9, 0x08AD,
      0x08AF...0x08B0, 0x08B3...0x08B8, 0x08BA...0x08C9:
      return .dual
    default:
      return .nonJoining
    }
  }

  private static func syriacBlockJoiningType(_ v: UInt32) -> ArabicJoiningType {
    switch v {
    case 0x0711, 0x0730...0x074A:
      return .transparent
    case 0x0700...0x070E, 0x074B...0x074C:
      return .nonJoining
    case 0x070F:
      return .transparent
    case 0x0710, 0x0715...0x0719, 0x071E, 0x0728, 0x072A, 0x072C, 0x072F, 0x074D:
      return .right
    default:
      return .dual
    }
  }

  private static func nkoBlockJoiningType(_ v: UInt32) -> ArabicJoiningType {
    switch v {
    case 0x07FA:
      return .joinCausing
    case 0x07EB...0x07F3, 0x07FD:
      return .transparent
    case 0x07CA...0x07EA:
      return .dual
    default:
      return .nonJoining
    }
  }

  private static func mandaicBlockJoiningType(_ v: UInt32) -> ArabicJoiningType {
    switch v {
    case 0x0859...0x085B:
      return .transparent
    case 0x0840, 0x0846...0x0847, 0x0849, 0x0854:
      return .right
    case 0x0841...0x0845, 0x0848, 0x084A...0x0853, 0x0855:
      return .dual
    default:
      return .nonJoining
    }
  }

  private static func isGeneralTransparent(_ v: UInt32) -> Bool {
    switch v {
    case 0x0300...0x036F, 0x0483...0x0489, 0x0591...0x05BD, 0x05BF,
      0x05C1...0x05C2, 0x05C4...0x05C5, 0x05C7, 0x061C, 0x200B,
      0x200E...0x200F, 0x202A...0x202E, 0x2060...0x206F,
      0xFE00...0xFE0F, 0xFE20...0xFE2F, 0xE0100...0xE01EF:
      return true
    default:
      return false
    }
  }
}
