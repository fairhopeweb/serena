package import SerenaHostSPI
internal import SerenaRuntime

extension SerenaAppHost {
  /// Measures the clamped desired logical window size when `sizing != .none`.
  package func measureDesiredContentSize(
    for sizing: ContentSizing,
    minSize: SIMD2<Float>?,
    maxSize: SIMD2<Float>?
  ) -> SIMD2<Float>? {
    guard sizing != .none else { return nil }
    let fitW = sizing == .fit || sizing == .fitWidth
    let fitH = sizing == .fit || sizing == .fitHeight
    guard
      let measured = session.measureNaturalContentSize(
        fitWidth: fitW,
        fitHeight: fitH,
        constrainedTo: environment.viewportSize
      )
    else {
      return nil
    }
    var desiredW = fitW ? max(measured.x, 1.0) : environment.viewportSize.x
    var desiredH = fitH ? max(measured.y, 1.0) : environment.viewportSize.y
    if let minSize {
      if minSize.x.isFinite && minSize.x > 0.0 { desiredW = max(desiredW, minSize.x) }
      if minSize.y.isFinite && minSize.y > 0.0 { desiredH = max(desiredH, minSize.y) }
    }
    if let maxSize {
      if maxSize.x.isFinite && maxSize.x > 0.0 { desiredW = min(desiredW, maxSize.x) }
      if maxSize.y.isFinite && maxSize.y > 0.0 { desiredH = min(desiredH, maxSize.y) }
    }
    desiredW = min(max(desiredW.rounded(), 1.0), 16_384.0)
    desiredH = min(max(desiredH.rounded(), 1.0), 16_384.0)
    return SIMD2(desiredW, desiredH)
  }
}
