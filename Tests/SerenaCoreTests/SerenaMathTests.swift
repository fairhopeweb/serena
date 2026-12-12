import SerenaCore
import Testing

@Suite("Native scalar math")
struct SerenaMathTests {
  @Test("Float overloads evaluate nontrivial inputs at single precision")
  func singlePrecision() {
    let x: Float = 0.5
    let tolerance = 4 * Float.ulpOfOne
    #expect(abs(SerenaMath.sin(x) - 0.47942554) < tolerance)
    #expect(abs(SerenaMath.cos(x) - 0.87758256) < tolerance)
    #expect(abs(SerenaMath.tan(x) - 0.54630249) < tolerance)
    #expect(abs(SerenaMath.atan2(x, -x) - 2.35619449) < tolerance)
    #expect(abs(SerenaMath.exp(x) - 1.64872127) < tolerance)
    #expect(abs(SerenaMath.log(x) + 0.69314718) < tolerance)
    #expect(abs(SerenaMath.log10(x) + 0.30102999) < tolerance)
    #expect(abs(SerenaMath.pow(x, 3) - 0.125) < tolerance)
    #expect(abs(SerenaMath.erf(x) - 0.52049988) < tolerance)
  }

  @Test("Double overloads retain precision beyond Float")
  func doublePrecision() {
    let x: Double = 0.5
    let tolerance = 4 * Double.ulpOfOne
    #expect(abs(SerenaMath.sin(x) - 0.479425538604203) < tolerance)
    #expect(abs(SerenaMath.cos(x) - 0.8775825618903728) < tolerance)
    #expect(abs(SerenaMath.tan(x) - 0.5463024898437905) < tolerance)
    #expect(abs(SerenaMath.atan2(x, -x) - 2.356194490192345) < tolerance)
    #expect(abs(SerenaMath.exp(x) - 1.6487212707001282) < tolerance)
    #expect(abs(SerenaMath.log(x) + 0.6931471805599453) < tolerance)
    #expect(abs(SerenaMath.log10(x) + 0.3010299956639812) < tolerance)
    #expect(abs(SerenaMath.pow(x, 3) - 0.125) < tolerance)
    #expect(abs(SerenaMath.erf(x) - 0.5204998778130465) < tolerance)
  }

  @Test("Signed zero, infinities and domain errors follow libm")
  func exceptionalInputs() {
    #expect(SerenaMath.sin(-Float.zero).sign == .minus)
    #expect(SerenaMath.atan2(-Double.zero, 1).sign == .minus)
    #expect(SerenaMath.log(Float.zero) == -.infinity)
    #expect(SerenaMath.exp(-Double.infinity) == 0)
    #expect(SerenaMath.erf(Float.infinity) == 1)
    #expect(SerenaMath.log(-Double(1)).isNaN)
    #expect(SerenaMath.pow(-Float(1), 0.5).isNaN)
    #expect(SerenaMath.cos(Double.nan).isNaN)
  }
}
