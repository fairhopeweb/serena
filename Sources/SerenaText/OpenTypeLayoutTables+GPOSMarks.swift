/// Cursive (Type 3), Mark-to-Base (Type 4), and Mark-to-Mark (Type 6) `GPOS` subtable parsers.
extension OpenTypeGPOS {
  internal static func parseCursive(_ r: SFNTReader, offset: Int, end: Int) -> GPOSSubtable? {
    guard let fmt = OpenTypeBinary.u16(r, at: offset, end: end), fmt == 1,
      let covRel = OpenTypeBinary.u16(r, at: offset + 2, end: end),
      let countRaw = OpenTypeBinary.u16(r, at: offset + 4, end: end),
      let covOff = OpenTypeBinary.add(offset, Int(covRel), end: end),
      let cov = OpenTypeCoverage.parse(r, offset: covOff, end: end)
    else {
      return nil
    }
    guard
      let count = OpenTypeBinary.validatedCount(
        countRaw, max: OpenTypeLimits.maxCoverageEntries, at: offset + 6, stride: 4, end: end
      )
    else {
      return nil
    }
    var recs: [GPOSCursiveRecord] = []
    recs.reserveCapacity(count)
    for i in 0..<count {
      let pos = offset + 6 + i * 4
      guard let entryRel = OpenTypeBinary.u16(r, at: pos, end: end),
        let exitRel = OpenTypeBinary.u16(r, at: pos + 2, end: end)
      else {
        return nil
      }
      let entry: GPOSAnchor? =
        entryRel == 0
        ? nil
        : OpenTypeBinary.add(offset, Int(entryRel), end: end).flatMap {
          GPOSAnchor.parse(r, offset: $0, end: end)
        }
      let exit: GPOSAnchor? =
        exitRel == 0
        ? nil
        : OpenTypeBinary.add(offset, Int(exitRel), end: end).flatMap {
          GPOSAnchor.parse(r, offset: $0, end: end)
        }
      recs.append(GPOSCursiveRecord(entry: entry, exit: exit))
    }
    return .cursive(coverage: cov, records: recs)
  }

  internal static func parseMarkAttachment(
    _ r: SFNTReader,
    offset: Int,
    end: Int,
    isMarkToMark: Bool
  ) -> GPOSSubtable? {
    guard let fmt = OpenTypeBinary.u16(r, at: offset, end: end), fmt == 1,
      let mCovRel = OpenTypeBinary.u16(r, at: offset + 2, end: end),
      let bCovRel = OpenTypeBinary.u16(r, at: offset + 4, end: end),
      let classCountRaw = OpenTypeBinary.u16(r, at: offset + 6, end: end),
      let mArrRel = OpenTypeBinary.u16(r, at: offset + 8, end: end),
      let bArrRel = OpenTypeBinary.u16(r, at: offset + 10, end: end),
      let mCovOff = OpenTypeBinary.add(offset, Int(mCovRel), end: end),
      let bCovOff = OpenTypeBinary.add(offset, Int(bCovRel), end: end),
      let mArrOff = OpenTypeBinary.add(offset, Int(mArrRel), end: end),
      let bArrOff = OpenTypeBinary.add(offset, Int(bArrRel), end: end),
      let mCov = OpenTypeCoverage.parse(r, offset: mCovOff, end: end),
      let bCov = OpenTypeCoverage.parse(r, offset: bCovOff, end: end)
    else {
      return nil
    }
    let classCount = Int(classCountRaw)
    guard classCount > 0 && classCount <= OpenTypeLimits.maxMarkClasses,
      let marks = parseMarkArray(r, offset: mArrOff, end: end),
      let bases = parseAnchorMatrix(r, offset: bArrOff, classCount: classCount, end: end)
    else {
      return nil
    }
    if isMarkToMark {
      return .markToMark(
        mark1Coverage: mCov,
        mark2Coverage: bCov,
        markClassCount: classCount,
        mark1s: marks,
        mark2s: bases
      )
    }
    return .markToBase(
      markCoverage: mCov,
      baseCoverage: bCov,
      markClassCount: classCount,
      marks: marks,
      bases: bases
    )
  }

  private static func parseMarkArray(
    _ r: SFNTReader,
    offset: Int,
    end: Int
  ) -> [GPOSMarkRecord]? {
    guard let countRaw = OpenTypeBinary.u16(r, at: offset, end: end),
      let count = OpenTypeBinary.validatedCount(
        countRaw, max: OpenTypeLimits.maxCoverageEntries, at: offset + 2, stride: 4, end: end
      )
    else {
      return nil
    }
    var out: [GPOSMarkRecord] = []
    out.reserveCapacity(count)
    for i in 0..<count {
      let pos = offset + 2 + i * 4
      guard let cls = OpenTypeBinary.u16(r, at: pos, end: end),
        let anchorRel = OpenTypeBinary.u16(r, at: pos + 2, end: end),
        let anchorOff = OpenTypeBinary.add(offset, Int(anchorRel), end: end),
        let anchor = GPOSAnchor.parse(r, offset: anchorOff, end: end)
      else {
        return nil
      }
      out.append(GPOSMarkRecord(markClass: cls, anchor: anchor))
    }
    return out
  }

  private static func parseAnchorMatrix(
    _ r: SFNTReader,
    offset: Int,
    classCount: Int,
    end: Int
  ) -> [[GPOSAnchor?]]? {
    guard let baseCountRaw = OpenTypeBinary.u16(r, at: offset, end: end) else { return nil }
    let baseCount = min(Int(baseCountRaw), OpenTypeLimits.maxCoverageEntries)
    let (totalAnchors, ov) = baseCount.multipliedReportingOverflow(by: classCount)
    guard !ov && totalAnchors <= OpenTypeLimits.maxClassPairEntries else { return nil }
    let (totalBytes, byteOv) = totalAnchors.multipliedReportingOverflow(by: 2)
    guard !byteOv, OpenTypeBinary.add(offset + 2, totalBytes, end: end) != nil else { return nil }
    var rows: [[GPOSAnchor?]] = []
    rows.reserveCapacity(baseCount)
    var pos = offset + 2
    for _ in 0..<baseCount {
      var row: [GPOSAnchor?] = []
      row.reserveCapacity(classCount)
      for _ in 0..<classCount {
        guard let rel = OpenTypeBinary.u16(r, at: pos, end: end) else { return nil }
        pos += 2
        if rel == 0 {
          row.append(nil)
        } else {
          let anchor = OpenTypeBinary.add(offset, Int(rel), end: end).flatMap {
            GPOSAnchor.parse(r, offset: $0, end: end)
          }
          row.append(anchor)
        }
      }
      rows.append(row)
    }
    return rows
  }
}
