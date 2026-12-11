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
#endif

/// Centralized portable elementary scalar math wrappers isolating C math library imports in
/// `SerenaCore`.
package enum SerenaMath {
  // MARK: - Float

  package static func sin(_ x: Float) -> Float {
    #if canImport(Darwin)
      return Darwin.sinf(x)
    #elseif canImport(Glibc)
      return Glibc.sinf(x)
    #elseif canImport(Musl)
      return Musl.sinf(x)
    #elseif canImport(Android)
      return Android.sinf(x)
    #elseif canImport(ucrt)
      return ucrt.sinf(x)
    #elseif canImport(WASILibc)
      return WASILibc.sinf(x)
    #else
      return Float(sin(Double(x)))
    #endif
  }

  package static func cos(_ x: Float) -> Float {
    #if canImport(Darwin)
      return Darwin.cosf(x)
    #elseif canImport(Glibc)
      return Glibc.cosf(x)
    #elseif canImport(Musl)
      return Musl.cosf(x)
    #elseif canImport(Android)
      return Android.cosf(x)
    #elseif canImport(ucrt)
      return ucrt.cosf(x)
    #elseif canImport(WASILibc)
      return WASILibc.cosf(x)
    #else
      return Float(cos(Double(x)))
    #endif
  }

  package static func tan(_ x: Float) -> Float {
    #if canImport(Darwin)
      return Darwin.tanf(x)
    #elseif canImport(Glibc)
      return Glibc.tanf(x)
    #elseif canImport(Musl)
      return Musl.tanf(x)
    #elseif canImport(Android)
      return Android.tanf(x)
    #elseif canImport(ucrt)
      return ucrt.tanf(x)
    #elseif canImport(WASILibc)
      return WASILibc.tanf(x)
    #else
      return Float(tan(Double(x)))
    #endif
  }

  package static func atan2(_ y: Float, _ x: Float) -> Float {
    #if canImport(Darwin)
      return Darwin.atan2f(y, x)
    #elseif canImport(Glibc)
      return Glibc.atan2f(y, x)
    #elseif canImport(Musl)
      return Musl.atan2f(y, x)
    #elseif canImport(Android)
      return Android.atan2f(y, x)
    #elseif canImport(ucrt)
      return ucrt.atan2f(y, x)
    #elseif canImport(WASILibc)
      return WASILibc.atan2f(y, x)
    #else
      return Float(atan2(Double(y), Double(x)))
    #endif
  }

  package static func exp(_ x: Float) -> Float {
    #if canImport(Darwin)
      return Darwin.expf(x)
    #elseif canImport(Glibc)
      return Glibc.expf(x)
    #elseif canImport(Musl)
      return Musl.expf(x)
    #elseif canImport(Android)
      return Android.expf(x)
    #elseif canImport(ucrt)
      return ucrt.expf(x)
    #elseif canImport(WASILibc)
      return WASILibc.expf(x)
    #else
      return Float(exp(Double(x)))
    #endif
  }

  package static func log(_ x: Float) -> Float {
    #if canImport(Darwin)
      return Darwin.logf(x)
    #elseif canImport(Glibc)
      return Glibc.logf(x)
    #elseif canImport(Musl)
      return Musl.logf(x)
    #elseif canImport(Android)
      return Android.logf(x)
    #elseif canImport(ucrt)
      return ucrt.logf(x)
    #elseif canImport(WASILibc)
      return WASILibc.logf(x)
    #else
      return Float(log(Double(x)))
    #endif
  }

  package static func log10(_ x: Float) -> Float {
    #if canImport(Darwin)
      return Darwin.log10f(x)
    #elseif canImport(Glibc)
      return Glibc.log10f(x)
    #elseif canImport(Musl)
      return Musl.log10f(x)
    #elseif canImport(Android)
      return Android.log10f(x)
    #elseif canImport(ucrt)
      return ucrt.log10f(x)
    #elseif canImport(WASILibc)
      return WASILibc.log10f(x)
    #else
      return Float(log10(Double(x)))
    #endif
  }

  package static func pow(_ base: Float, _ exponent: Float) -> Float {
    #if canImport(Darwin)
      return Darwin.powf(base, exponent)
    #elseif canImport(Glibc)
      return Glibc.powf(base, exponent)
    #elseif canImport(Musl)
      return Musl.powf(base, exponent)
    #elseif canImport(Android)
      return Android.powf(base, exponent)
    #elseif canImport(ucrt)
      return ucrt.powf(base, exponent)
    #elseif canImport(WASILibc)
      return WASILibc.powf(base, exponent)
    #else
      return Float(pow(Double(base), Double(exponent)))
    #endif
  }

  package static func erf(_ x: Float) -> Float {
    #if canImport(Darwin)
      return Darwin.erff(x)
    #elseif canImport(Glibc)
      return Glibc.erff(x)
    #elseif canImport(Musl)
      return Musl.erff(x)
    #elseif canImport(Android)
      return Android.erff(x)
    #elseif canImport(ucrt)
      return ucrt.erff(x)
    #elseif canImport(WASILibc)
      return WASILibc.erff(x)
    #else
      return Float(erf(Double(x)))
    #endif
  }

  // MARK: - Double

  package static func sin(_ x: Double) -> Double {
    #if canImport(Darwin)
      return Darwin.sin(x)
    #elseif canImport(Glibc)
      return Glibc.sin(x)
    #elseif canImport(Musl)
      return Musl.sin(x)
    #elseif canImport(Android)
      return Android.sin(x)
    #elseif canImport(ucrt)
      return ucrt.sin(x)
    #elseif canImport(WASILibc)
      return WASILibc.sin(x)
    #else
      return x
    #endif
  }

  package static func cos(_ x: Double) -> Double {
    #if canImport(Darwin)
      return Darwin.cos(x)
    #elseif canImport(Glibc)
      return Glibc.cos(x)
    #elseif canImport(Musl)
      return Musl.cos(x)
    #elseif canImport(Android)
      return Android.cos(x)
    #elseif canImport(ucrt)
      return ucrt.cos(x)
    #elseif canImport(WASILibc)
      return WASILibc.cos(x)
    #else
      return 1.0
    #endif
  }

  package static func tan(_ x: Double) -> Double {
    #if canImport(Darwin)
      return Darwin.tan(x)
    #elseif canImport(Glibc)
      return Glibc.tan(x)
    #elseif canImport(Musl)
      return Musl.tan(x)
    #elseif canImport(Android)
      return Android.tan(x)
    #elseif canImport(ucrt)
      return ucrt.tan(x)
    #elseif canImport(WASILibc)
      return WASILibc.tan(x)
    #else
      return x
    #endif
  }

  package static func atan2(_ y: Double, _ x: Double) -> Double {
    #if canImport(Darwin)
      return Darwin.atan2(y, x)
    #elseif canImport(Glibc)
      return Glibc.atan2(y, x)
    #elseif canImport(Musl)
      return Musl.atan2(y, x)
    #elseif canImport(Android)
      return Android.atan2(y, x)
    #elseif canImport(ucrt)
      return ucrt.atan2(y, x)
    #elseif canImport(WASILibc)
      return WASILibc.atan2(y, x)
    #else
      return 0.0
    #endif
  }

  package static func exp(_ x: Double) -> Double {
    #if canImport(Darwin)
      return Darwin.exp(x)
    #elseif canImport(Glibc)
      return Glibc.exp(x)
    #elseif canImport(Musl)
      return Musl.exp(x)
    #elseif canImport(Android)
      return Android.exp(x)
    #elseif canImport(ucrt)
      return ucrt.exp(x)
    #elseif canImport(WASILibc)
      return WASILibc.exp(x)
    #else
      return 1.0
    #endif
  }

  package static func log(_ x: Double) -> Double {
    #if canImport(Darwin)
      return Darwin.log(x)
    #elseif canImport(Glibc)
      return Glibc.log(x)
    #elseif canImport(Musl)
      return Musl.log(x)
    #elseif canImport(Android)
      return Android.log(x)
    #elseif canImport(ucrt)
      return ucrt.log(x)
    #elseif canImport(WASILibc)
      return WASILibc.log(x)
    #else
      return 0.0
    #endif
  }

  package static func log10(_ x: Double) -> Double {
    #if canImport(Darwin)
      return Darwin.log10(x)
    #elseif canImport(Glibc)
      return Glibc.log10(x)
    #elseif canImport(Musl)
      return Musl.log10(x)
    #elseif canImport(Android)
      return Android.log10(x)
    #elseif canImport(ucrt)
      return ucrt.log10(x)
    #elseif canImport(WASILibc)
      return WASILibc.log10(x)
    #else
      return 0.0
    #endif
  }

  package static func pow(_ base: Double, _ exponent: Double) -> Double {
    #if canImport(Darwin)
      return Darwin.pow(base, exponent)
    #elseif canImport(Glibc)
      return Glibc.pow(base, exponent)
    #elseif canImport(Musl)
      return Musl.pow(base, exponent)
    #elseif canImport(Android)
      return Android.pow(base, exponent)
    #elseif canImport(ucrt)
      return ucrt.pow(base, exponent)
    #elseif canImport(WASILibc)
      return WASILibc.pow(base, exponent)
    #else
      return 1.0
    #endif
  }

  package static func erf(_ x: Double) -> Double {
    #if canImport(Darwin)
      return Darwin.erf(x)
    #elseif canImport(Glibc)
      return Glibc.erf(x)
    #elseif canImport(Musl)
      return Musl.erf(x)
    #elseif canImport(Android)
      return Android.erf(x)
    #elseif canImport(ucrt)
      return ucrt.erf(x)
    #elseif canImport(WASILibc)
      return WASILibc.erf(x)
    #else
      return 0.0
    #endif
  }
}
