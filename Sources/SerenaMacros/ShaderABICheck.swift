public import SerenaCore

/// Result of a `#shaderABI` memory-layout verification for a Swift GPU ABI struct.
///
/// Captures `MemoryLayout<T>.size`, `.stride`, and `.alignment` alongside expected WGSL byte size
/// and alignment plus exact call-site `SourceProvenance`.
@frozen
public struct ShaderABICheck: Sendable, Equatable, Hashable, CustomStringConvertible {
  public let typeName: String
  public let actualSize: Int
  public let actualStride: Int
  public let actualAlignment: Int
  public let expectedBytes: Int
  public let expectedAlignment: Int
  public let provenance: SourceProvenance

  public init(
    typeName: String,
    actualSize: Int,
    actualStride: Int,
    actualAlignment: Int,
    expectedBytes: Int,
    expectedAlignment: Int,
    provenance: SourceProvenance = SourceProvenance()
  ) {
    self.typeName = typeName
    self.actualSize = actualSize
    self.actualStride = actualStride
    self.actualAlignment = actualAlignment
    self.expectedBytes = expectedBytes
    self.expectedAlignment = expectedAlignment
    self.provenance = provenance
  }

  private var isExpectedAlignmentPowerOfTwo: Bool {
    expectedAlignment > 0 && (expectedAlignment & (expectedAlignment - 1)) == 0
  }

  /// `true` iff both `actualSize` and `actualStride` equal `expectedBytes`, `actualAlignment`
  /// equals `expectedAlignment`, `expectedBytes > 0`, and `expectedAlignment` is a positive
  /// power of two.
  public var isValid: Bool {
    expectedBytes > 0
      && isExpectedAlignmentPowerOfTwo
      && actualSize == expectedBytes
      && actualStride == expectedBytes
      && actualAlignment == expectedAlignment
  }

  /// Human- and agent-readable diagnostic describing ABI parity or listing all layout mismatches.
  public var diagnosticMessage: String {
    if isValid {
      return
        "OK [\(provenance)]: \(typeName) matches WGSL ABI "
        + "(size=\(actualSize), stride=\(actualStride), alignment=\(actualAlignment))"
    }
    var mismatches: [String] = []
    if expectedBytes <= 0 {
      mismatches.append("expectedBytes=\(expectedBytes) must be > 0")
    }
    if !isExpectedAlignmentPowerOfTwo {
      mismatches.append(
        "expectedAlignment=\(expectedAlignment) must be a positive power of two"
      )
    }
    if actualSize != expectedBytes {
      mismatches.append("size=\(actualSize) != expected \(expectedBytes)")
    }
    if actualStride != expectedBytes {
      mismatches.append("stride=\(actualStride) != expected \(expectedBytes)")
    }
    if actualAlignment != expectedAlignment {
      mismatches.append("alignment=\(actualAlignment) != expected \(expectedAlignment)")
    }
    return
      "ABI MISMATCH [\(provenance)]: \(typeName) failed WGSL ABI check ("
      + mismatches.joined(separator: ", ") + ")"
  }

  public var description: String {
    diagnosticMessage
  }
}
