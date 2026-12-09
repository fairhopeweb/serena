/// Path, curve, flex, and arithmetic operators for `SFNTCFFCharString`.
extension SFNTCFFCharString {
  static func executePathOperator(_ op: UInt8, vm: inout VMState) {
    switch op {
    case 21:
      consumeOptionalWidth(expectedParity: nil, minCount: 2, vm: &vm)
      guard vm.stack.count >= 2 else {
        vm.failed = true
        return
      }
      moveBy(dx: vm.stack[0], dy: vm.stack[1], vm: &vm)
      vm.stack.removeAll(keepingCapacity: true)
    case 22:
      consumeOptionalWidth(expectedParity: nil, minCount: 1, vm: &vm)
      guard vm.stack.count >= 1 else {
        vm.failed = true
        return
      }
      moveBy(dx: vm.stack[0], dy: 0.0, vm: &vm)
      vm.stack.removeAll(keepingCapacity: true)
    case 4:
      consumeOptionalWidth(expectedParity: nil, minCount: 1, vm: &vm)
      guard vm.stack.count >= 1 else {
        vm.failed = true
        return
      }
      moveBy(dx: 0.0, dy: vm.stack[0], vm: &vm)
      vm.stack.removeAll(keepingCapacity: true)
    case 5:
      var i = 0
      while i + 1 < vm.stack.count {
        lineBy(dx: vm.stack[i], dy: vm.stack[i + 1], vm: &vm)
        i += 2
      }
      vm.stack.removeAll(keepingCapacity: true)
    case 6, 7:
      var horizontal = (op == 6)
      for v in vm.stack {
        if horizontal { lineBy(dx: v, dy: 0.0, vm: &vm) } else { lineBy(dx: 0.0, dy: v, vm: &vm) }
        horizontal.toggle()
      }
      vm.stack.removeAll(keepingCapacity: true)
    case 8:
      emitRRCurves(upTo: vm.stack.count, vm: &vm)
      vm.stack.removeAll(keepingCapacity: true)
    case 24:
      guard vm.stack.count >= 8 else {
        vm.failed = true
        return
      }
      let lineStart = vm.stack.count - 2
      emitRRCurves(upTo: lineStart, vm: &vm)
      lineBy(dx: vm.stack[lineStart], dy: vm.stack[lineStart + 1], vm: &vm)
      vm.stack.removeAll(keepingCapacity: true)
    case 25:
      guard vm.stack.count >= 8 else {
        vm.failed = true
        return
      }
      let curveStart = vm.stack.count - 6
      var i = 0
      while i + 1 < curveStart {
        lineBy(dx: vm.stack[i], dy: vm.stack[i + 1], vm: &vm)
        i += 2
      }
      cubicBy(
        dx1: vm.stack[curveStart], dy1: vm.stack[curveStart + 1],
        dx2: vm.stack[curveStart + 2], dy2: vm.stack[curveStart + 3],
        dx3: vm.stack[curveStart + 4], dy3: vm.stack[curveStart + 5],
        vm: &vm
      )
      vm.stack.removeAll(keepingCapacity: true)
    case 26: executeVVCurve(vm: &vm)
    case 27: executeHHCurve(vm: &vm)
    case 30, 31: executeAlternatingCurves(startHorizontal: op == 31, vm: &vm)
    default: vm.failed = true
    }
  }

  private static func executeVVCurve(vm: inout VMState) {
    var i = 0
    var dx1 = 0.0
    if vm.stack.count % 4 == 1 {
      dx1 = vm.stack[0]
      i = 1
    }
    while i + 3 < vm.stack.count {
      cubicBy(
        dx1: dx1, dy1: vm.stack[i],
        dx2: vm.stack[i + 1], dy2: vm.stack[i + 2],
        dx3: 0.0, dy3: vm.stack[i + 3],
        vm: &vm
      )
      dx1 = 0.0
      i += 4
    }
    vm.stack.removeAll(keepingCapacity: true)
  }

  private static func executeHHCurve(vm: inout VMState) {
    var i = 0
    var dy1 = 0.0
    if vm.stack.count % 4 == 1 {
      dy1 = vm.stack[0]
      i = 1
    }
    while i + 3 < vm.stack.count {
      cubicBy(
        dx1: vm.stack[i], dy1: dy1,
        dx2: vm.stack[i + 1], dy2: vm.stack[i + 2],
        dx3: vm.stack[i + 3], dy3: 0.0,
        vm: &vm
      )
      dy1 = 0.0
      i += 4
    }
    vm.stack.removeAll(keepingCapacity: true)
  }

  private static func executeAlternatingCurves(startHorizontal: Bool, vm: inout VMState) {
    var i = 0
    var horizontal = startHorizontal
    let count = vm.stack.count
    while i + 3 < count {
      let remainingAfterFour = count - (i + 4)
      let extra = (remainingAfterFour == 1) ? vm.stack[i + 4] : 0.0
      if horizontal {
        cubicBy(
          dx1: vm.stack[i], dy1: 0.0,
          dx2: vm.stack[i + 1], dy2: vm.stack[i + 2],
          dx3: extra, dy3: vm.stack[i + 3],
          vm: &vm
        )
      } else {
        cubicBy(
          dx1: 0.0, dy1: vm.stack[i],
          dx2: vm.stack[i + 1], dy2: vm.stack[i + 2],
          dx3: vm.stack[i + 3], dy3: extra,
          vm: &vm
        )
      }
      i += (remainingAfterFour == 1) ? 5 : 4
      horizontal.toggle()
    }
    vm.stack.removeAll(keepingCapacity: true)
  }

  static func executeEscaped(_ op2: UInt8, vm: inout VMState) {
    switch op2 {
    case 34:
      guard vm.stack.count >= 7 else {
        vm.failed = true
        return
      }
      let s = vm.stack
      cubicBy(dx1: s[0], dy1: 0, dx2: s[1], dy2: s[2], dx3: s[3], dy3: 0, vm: &vm)
      cubicBy(dx1: s[4], dy1: 0, dx2: s[5], dy2: -s[2], dx3: s[6], dy3: 0, vm: &vm)
      vm.stack.removeAll(keepingCapacity: true)
    case 35:
      guard vm.stack.count >= 13 else {
        vm.failed = true
        return
      }
      let s = vm.stack
      cubicBy(dx1: s[0], dy1: s[1], dx2: s[2], dy2: s[3], dx3: s[4], dy3: s[5], vm: &vm)
      cubicBy(dx1: s[6], dy1: s[7], dx2: s[8], dy2: s[9], dx3: s[10], dy3: s[11], vm: &vm)
      vm.stack.removeAll(keepingCapacity: true)
    case 36:
      guard vm.stack.count >= 9 else {
        vm.failed = true
        return
      }
      let s = vm.stack
      cubicBy(dx1: s[0], dy1: s[1], dx2: s[2], dy2: s[3], dx3: s[4], dy3: 0, vm: &vm)
      cubicBy(
        dx1: s[5], dy1: 0, dx2: s[6], dy2: s[7], dx3: s[8], dy3: -(s[1] + s[3] + s[7]), vm: &vm
      )
      vm.stack.removeAll(keepingCapacity: true)
    case 37:
      guard vm.stack.count >= 11 else {
        vm.failed = true
        return
      }
      let s = vm.stack
      let dxSum = s[0] + s[2] + s[4] + s[6] + s[8]
      let dySum = s[1] + s[3] + s[5] + s[7] + s[9]
      let dx6 = abs(dxSum) > abs(dySum) ? s[10] : -dxSum
      let dy6 = abs(dxSum) > abs(dySum) ? -dySum : s[10]
      cubicBy(dx1: s[0], dy1: s[1], dx2: s[2], dy2: s[3], dx3: s[4], dy3: s[5], vm: &vm)
      cubicBy(dx1: s[6], dy1: s[7], dx2: s[8], dy2: s[9], dx3: dx6, dy3: dy6, vm: &vm)
      vm.stack.removeAll(keepingCapacity: true)
    default:
      executeEscapedMath(op2, vm: &vm)
    }
  }

  private static func executeEscapedMath(_ op2: UInt8, vm: inout VMState) {
    switch op2 {
    case 9:
      guard let a = vm.stack.popLast() else {
        vm.failed = true
        return
      }
      pushOperand(abs(a), vm: &vm)
    case 10:
      guard let b = vm.stack.popLast(), let a = vm.stack.popLast() else {
        vm.failed = true
        return
      }
      pushOperand(a + b, vm: &vm)
    case 11:
      guard let b = vm.stack.popLast(), let a = vm.stack.popLast() else {
        vm.failed = true
        return
      }
      pushOperand(a - b, vm: &vm)
    case 12:
      guard let b = vm.stack.popLast(), let a = vm.stack.popLast(), b != 0.0 else {
        vm.failed = true
        return
      }
      pushOperand(a / b, vm: &vm)
    case 14:
      guard let a = vm.stack.popLast() else {
        vm.failed = true
        return
      }
      pushOperand(-a, vm: &vm)
    case 18:
      _ = vm.stack.popLast()
    case 24:
      guard let b = vm.stack.popLast(), let a = vm.stack.popLast() else {
        vm.failed = true
        return
      }
      pushOperand(a * b, vm: &vm)
    case 26:
      guard let a = vm.stack.popLast(), a >= 0.0 else {
        vm.failed = true
        return
      }
      pushOperand(a.squareRoot(), vm: &vm)
    case 27:
      guard let a = vm.stack.last else {
        vm.failed = true
        return
      }
      pushOperand(a, vm: &vm)
    case 28:
      guard vm.stack.count >= 2 else {
        vm.failed = true
        return
      }
      vm.stack.swapAt(vm.stack.count - 1, vm.stack.count - 2)
    default:
      vm.failed = true
    }
  }

  private static func emitRRCurves(upTo limit: Int, vm: inout VMState) {
    var i = 0
    while i + 5 < limit {
      cubicBy(
        dx1: vm.stack[i], dy1: vm.stack[i + 1],
        dx2: vm.stack[i + 2], dy2: vm.stack[i + 3],
        dx3: vm.stack[i + 4], dy3: vm.stack[i + 5],
        vm: &vm
      )
      i += 6
    }
  }

  static func closeSubpath(_ vm: inout VMState) {
    guard vm.hasOpenSubpath else { return }
    if !vm.currentContour.isEmpty {
      if vm.currentPoint != vm.subpathStart {
        vm.currentContour.append(.line(from: vm.currentPoint, to: vm.subpathStart))
      }
      vm.contours.append(vm.currentContour)
      vm.currentContour = []
    }
    vm.hasOpenSubpath = false
  }

  private static func moveBy(dx: Double, dy: Double, vm: inout VMState) {
    closeSubpath(&vm)
    let nx = vm.currentPoint.x + Float(dx)
    let ny = vm.currentPoint.y + Float(dy)
    guard nx.isFinite && ny.isFinite else {
      vm.failed = true
      return
    }
    vm.currentPoint = SIMD2(nx, ny)
    vm.subpathStart = vm.currentPoint
    vm.hasOpenSubpath = true
  }

  private static func lineBy(dx: Double, dy: Double, vm: inout VMState) {
    let nx = vm.currentPoint.x + Float(dx)
    let ny = vm.currentPoint.y + Float(dy)
    guard nx.isFinite && ny.isFinite else {
      vm.failed = true
      return
    }
    let next = SIMD2(nx, ny)
    if !vm.hasOpenSubpath {
      vm.subpathStart = vm.currentPoint
      vm.hasOpenSubpath = true
    }
    if next != vm.currentPoint {
      vm.currentContour.append(.line(from: vm.currentPoint, to: next))
      vm.currentPoint = next
    }
  }

  private static func cubicBy(
    dx1: Double, dy1: Double,
    dx2: Double, dy2: Double,
    dx3: Double, dy3: Double,
    vm: inout VMState
  ) {
    let p0 = vm.currentPoint
    let p1 = SIMD2(p0.x + Float(dx1), p0.y + Float(dy1))
    let p2 = SIMD2(p1.x + Float(dx2), p1.y + Float(dy2))
    let p3 = SIMD2(p2.x + Float(dx3), p2.y + Float(dy3))
    guard p1.x.isFinite && p1.y.isFinite && p2.x.isFinite && p2.y.isFinite,
      p3.x.isFinite && p3.y.isFinite
    else {
      vm.failed = true
      return
    }
    if !vm.hasOpenSubpath {
      vm.subpathStart = p0
      vm.hasOpenSubpath = true
    }
    appendCubicAsQuadratics(p0: p0, p1: p1, p2: p2, p3: p3, depth: 0, into: &vm.currentContour)
    vm.currentPoint = p3
  }
}
