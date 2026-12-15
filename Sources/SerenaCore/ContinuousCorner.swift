/// Polar boundary shared by vector paths and the continuous-corner signed distance field.
/// The two uber shaders evaluate the same polynomial.
package enum ContinuousCorner {
  package static let extent: Float = 1.52866483

  /// Radial distance from the inset corner center, in units of the tangent extent.
  package static func radius(at angle: Float) -> Float {
    let u = angle * (4.0 / 3.14159265) - 1.0
    let u2 = u * u
    return 1.14602295 + u2 * (-0.37573161 + u2 * (0.30796609 - 0.07724354 * u2))
  }
}
