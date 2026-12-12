#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#elseif canImport(ucrt)
  private import ucrt
#elseif canImport(WASILibc)
  private import WASILibc
#else
  #error("SerenaMath requires a supported C math library")
#endif

/// Elementary scalar math at the caller's native precision.
package enum SerenaMath {
  package static func sin(_ x: Float) -> Float { sinf(x) }
  package static func cos(_ x: Float) -> Float { cosf(x) }
  package static func tan(_ x: Float) -> Float { tanf(x) }
  package static func atan2(_ y: Float, _ x: Float) -> Float { atan2f(y, x) }
  package static func exp(_ x: Float) -> Float { expf(x) }
  package static func log(_ x: Float) -> Float { logf(x) }
  package static func log10(_ x: Float) -> Float { log10f(x) }
  package static func pow(_ base: Float, _ exponent: Float) -> Float { powf(base, exponent) }
  package static func erf(_ x: Float) -> Float { erff(x) }

  package static func sin(_ x: Double) -> Double { libmSin(x) }
  package static func cos(_ x: Double) -> Double { libmCos(x) }
  package static func tan(_ x: Double) -> Double { libmTan(x) }
  package static func atan2(_ y: Double, _ x: Double) -> Double { libmAtan2(y, x) }
  package static func exp(_ x: Double) -> Double { libmExp(x) }
  package static func log(_ x: Double) -> Double { libmLog(x) }
  package static func log10(_ x: Double) -> Double { libmLog10(x) }
  package static func pow(_ base: Double, _ exponent: Double) -> Double { libmPow(base, exponent) }
  package static func erf(_ x: Double) -> Double { libmErf(x) }
}

// Resolve Double functions at file scope, outside the shadowing SerenaMath members.
private func libmSin(_ x: Double) -> Double { sin(x) }
private func libmCos(_ x: Double) -> Double { cos(x) }
private func libmTan(_ x: Double) -> Double { tan(x) }
private func libmAtan2(_ y: Double, _ x: Double) -> Double { atan2(y, x) }
private func libmExp(_ x: Double) -> Double { exp(x) }
private func libmLog(_ x: Double) -> Double { log(x) }
private func libmLog10(_ x: Double) -> Double { log10(x) }
private func libmPow(_ base: Double, _ exponent: Double) -> Double { pow(base, exponent) }
private func libmErf(_ x: Double) -> Double { erf(x) }
