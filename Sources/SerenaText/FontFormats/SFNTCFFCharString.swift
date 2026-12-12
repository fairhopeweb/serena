/// Bounded Type 2 / CFF2 CharString interpreter emitting closed quadratic Bezier contours.
enum SFNTCFFCharString {
  static let maxSubrDepth = 16
  static let maxStackDepth = 513
  static let maxSteps = 8_192
  static let cubicFlatnessTolerance: Float = 0.25
  static let maxCubicSubdivisionDepth = 6
  /// Exact Chebyshev error factor `sqrt(3) / 36` for degree-elevation cubic->quadratic midpoint.
  static let cubicErrorFactor: Float = 0.048_112_522

  struct VMState {
    let isCFF2: Bool
    let globalSubrs: SFNTCFFIndex
    let localSubrs: SFNTCFFIndex
    let varStore: SFNTItemVariationStore?
    let normalizedCoords: [Float]

    var stack: [Double] = []
    var contours: [[QuadraticSegment]] = []
    var currentContour: [QuadraticSegment] = []
    var hasOpenSubpath = false
    var subpathStart = SIMD2<Float>.zero
    var currentPoint = SIMD2<Float>.zero
    var haveWidth = false
    var stemCount = 0
    var currentVsIndex: Int
    var steps = 0
    var finished = false
    var failed = false
  }

  static func decode(
    tableBytes: Span<UInt8>,
    charStringRange: Range<Int>,
    isCFF2: Bool,
    globalSubrs: SFNTCFFIndex,
    localSubrs: SFNTCFFIndex,
    defaultVsIndex: Int,
    varStore: SFNTItemVariationStore?,
    normalizedCoords: [Float]
  ) -> [[QuadraticSegment]]? {
    var vm = VMState(
      isCFF2: isCFF2,
      globalSubrs: globalSubrs,
      localSubrs: localSubrs,
      varStore: varStore,
      normalizedCoords: normalizedCoords,
      currentVsIndex: defaultVsIndex
    )
    vm.stack.reserveCapacity(64)
    execute(tableBytes: tableBytes, range: charStringRange, depth: 0, vm: &vm)
    guard !vm.failed else { return nil }
    closeSubpath(&vm)
    return vm.contours
  }

  private static func execute(
    tableBytes: Span<UInt8>,
    range: Range<Int>,
    depth: Int,
    vm: inout VMState
  ) {
    guard depth <= maxSubrDepth else {
      vm.failed = true
      return
    }
    var pos = range.lowerBound
    let end = range.upperBound

    while pos < end && !vm.finished && !vm.failed {
      vm.steps += 1
      guard vm.steps <= maxSteps else {
        vm.failed = true
        return
      }
      let b0 = tableBytes[pos]
      pos += 1

      if b0 >= 32 {
        decodeNumber(b0: b0, bytes: tableBytes, pos: &pos, end: end, vm: &vm)
        continue
      }
      if b0 == 28 {
        guard pos + 2 <= end else {
          vm.failed = true
          return
        }
        let v = Int16(bitPattern: (UInt16(tableBytes[pos]) << 8) | UInt16(tableBytes[pos + 1]))
        pos += 2
        pushOperand(Double(v), vm: &vm)
        continue
      }
      if b0 == 10 || b0 == 29 {
        let index = b0 == 10 ? vm.localSubrs : vm.globalSubrs
        callSubr(tableBytes: tableBytes, subrIndex: index, depth: depth, vm: &vm)
        continue
      }
      if b0 == 11 {
        return
      }
      if b0 == 12 {
        guard pos < end else {
          vm.failed = true
          return
        }
        let op2 = tableBytes[pos]
        pos += 1
        executeEscaped(op2, vm: &vm)
        continue
      }
      executeOperator(b0, bytes: tableBytes, pos: &pos, end: end, vm: &vm)
    }
  }

  private static func decodeNumber(
    b0: UInt8,
    bytes: Span<UInt8>,
    pos: inout Int,
    end: Int,
    vm: inout VMState
  ) {
    if b0 <= 246 {
      pushOperand(Double(Int(b0) - 139), vm: &vm)
    } else if b0 <= 250 {
      guard pos < end else {
        vm.failed = true
        return
      }
      let b1 = bytes[pos]
      pos += 1
      pushOperand(Double((Int(b0) - 247) * 256 + Int(b1) + 108), vm: &vm)
    } else if b0 <= 254 {
      guard pos < end else {
        vm.failed = true
        return
      }
      let b1 = bytes[pos]
      pos += 1
      pushOperand(Double(-(Int(b0) - 251) * 256 - Int(b1) - 108), vm: &vm)
    } else {
      guard pos + 4 <= end else {
        vm.failed = true
        return
      }
      let raw =
        (UInt32(bytes[pos]) << 24) | (UInt32(bytes[pos + 1]) << 16)
        | (UInt32(bytes[pos + 2]) << 8) | UInt32(bytes[pos + 3])
      pos += 4
      pushOperand(Double(Int32(bitPattern: raw)) / 65_536.0, vm: &vm)
    }
  }

  static func pushOperand(_ value: Double, vm: inout VMState) {
    guard value.isFinite && vm.stack.count < maxStackDepth else {
      vm.failed = true
      return
    }
    vm.stack.append(value)
  }

  private static func subrBias(count: Int) -> Int {
    if count < 1_240 { return 107 }
    if count < 33_900 { return 1_131 }
    return 32_768
  }

  private static func safeInt32(_ raw: Double) -> Int? {
    guard raw.isFinite && raw >= Double(Int32.min) && raw <= Double(Int32.max) else {
      return nil
    }
    return Int(raw.rounded(.towardZero))
  }

  private static func callSubr(
    tableBytes: Span<UInt8>,
    subrIndex: SFNTCFFIndex,
    depth: Int,
    vm: inout VMState
  ) {
    guard let raw = vm.stack.popLast(), let base = safeInt32(raw) else {
      vm.failed = true
      return
    }
    let (idx, ov) = base.addingReportingOverflow(subrBias(count: subrIndex.count))
    guard !ov, let subRange = subrIndex.range(at: idx) else {
      vm.failed = true
      return
    }
    execute(tableBytes: tableBytes, range: subRange, depth: depth + 1, vm: &vm)
  }

  static func consumeOptionalWidth(expectedParity: Int?, minCount: Int, vm: inout VMState) {
    guard !vm.isCFF2 && !vm.haveWidth else { return }
    vm.haveWidth = true
    if let parity = expectedParity {
      if vm.stack.count % 2 != parity && !vm.stack.isEmpty {
        vm.stack.removeFirst()
      }
    } else if vm.stack.count > minCount {
      vm.stack.removeFirst()
    }
  }

  private static func executeOperator(
    _ op: UInt8,
    bytes: Span<UInt8>,
    pos: inout Int,
    end: Int,
    vm: inout VMState
  ) {
    switch op {
    case 1, 3, 18, 23:
      consumeOptionalWidth(expectedParity: 0, minCount: 0, vm: &vm)
      vm.stemCount += vm.stack.count / 2
      vm.stack.removeAll(keepingCapacity: true)
    case 19, 20:
      if !vm.stack.isEmpty {
        consumeOptionalWidth(expectedParity: 0, minCount: 0, vm: &vm)
        vm.stemCount += vm.stack.count / 2
        vm.stack.removeAll(keepingCapacity: true)
      } else if !vm.isCFF2 {
        vm.haveWidth = true
      }
      let maskBytes = (vm.stemCount + 7) / 8
      let (nextPos, ov) = pos.addingReportingOverflow(maskBytes)
      guard !ov && nextPos <= end else {
        vm.failed = true
        return
      }
      pos = nextPos
    case 14:
      if !vm.isCFF2 {
        vm.finished = true
      }
      vm.stack.removeAll(keepingCapacity: true)
    case 15:
      guard vm.isCFF2, let raw = vm.stack.popLast(), let idx = safeInt32(raw), idx >= 0 else {
        vm.failed = true
        return
      }
      vm.currentVsIndex = idx
    case 16:
      executeBlend(vm: &vm)
    default:
      executePathOperator(op, vm: &vm)
    }
  }

  private static func executeBlend(vm: inout VMState) {
    guard vm.isCFF2, let rawN = vm.stack.popLast(), let n = safeInt32(rawN), n >= 0 else {
      vm.failed = true
      return
    }
    let scalars =
      vm.varStore?.regionScalars(
        forOuterIndex: vm.currentVsIndex, normalizedCoords: vm.normalizedCoords
      ) ?? []
    let k = scalars.count
    let (deltaTotal, ov1) = n.multipliedReportingOverflow(by: k)
    let (needed, ov2) = n.addingReportingOverflow(deltaTotal)
    guard n >= 0 && !ov1 && !ov2 && vm.stack.count >= needed else {
      vm.failed = true
      return
    }
    let deltaStart = vm.stack.count - deltaTotal
    let valueStart = deltaStart - n
    for i in 0..<n {
      var sum = vm.stack[valueStart + i]
      for j in 0..<k {
        sum += vm.stack[deltaStart + i * k + j] * Double(scalars[j])
      }
      guard sum.isFinite else {
        vm.failed = true
        return
      }
      vm.stack[valueStart + i] = sum
    }
    vm.stack.removeLast(deltaTotal)
  }

  /// Adaptive cubic-to-quadratic Bezier conversion within `<= 0.25` font-unit chord error.
  static func appendCubicAsQuadratics(
    p0: SIMD2<Float>,
    p1: SIMD2<Float>,
    p2: SIMD2<Float>,
    p3: SIMD2<Float>,
    depth: Int,
    into out: inout [QuadraticSegment]
  ) {
    let diff = p3 - p2 * 3.0 + p1 * 3.0 - p0
    let dist = (diff.x * diff.x + diff.y * diff.y).squareRoot()
    let err = dist * cubicErrorFactor
    if err <= cubicFlatnessTolerance || depth >= maxCubicSubdivisionDepth {
      let q1 = (p1 * 3.0 + p2 * 3.0 - p0 - p3) * 0.25
      if q1.x.isFinite && q1.y.isFinite {
        out.append(QuadraticSegment(p0: p0, p1: q1, p2: p3))
      }
      return
    }
    let m01 = (p0 + p1) * 0.5
    let m12 = (p1 + p2) * 0.5
    let m23 = (p2 + p3) * 0.5
    let m012 = (m01 + m12) * 0.5
    let m123 = (m12 + m23) * 0.5
    let mid = (m012 + m123) * 0.5
    appendCubicAsQuadratics(p0: p0, p1: m01, p2: m012, p3: mid, depth: depth + 1, into: &out)
    appendCubicAsQuadratics(p0: mid, p1: m123, p2: m23, p3: p3, depth: depth + 1, into: &out)
  }
}
