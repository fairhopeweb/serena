import SerenaCore
import Testing

@Suite("Perceptual color and WCAG contrast")
struct ColorContrastTests {
  @Test
  func transferAndLuminance() {
    let mid = Color.srgb(red: 0.5, green: 0.5, blue: 0.5)
    #expect(abs(mid.relativeLuminance - 0.21404114) < 1e-6)
    #expect(abs(mid.contrastRatio(against: .white) - 3.97665) < 0.0001)
    #expect(Color.black.contrastRatio(against: .white) == 21)
    #expect(Color.white.contrastRatio(against: .black) == 21)
    #expect(Color.clear.contrastRatio(against: .white) == 1)
    #expect(abs(Color.black.opacity(0.5).contrastRatio(against: .white) - 1.05 / 0.55) < 1e-6)
    #expect(Color(red: 1, green: 0, blue: 0).relativeLuminance == 0.2126)
    #expect(abs(Color.srgbToLinear(0.04045) - 0.0031308) < 1e-6)
    #expect(Color.srgbToLinear(.nan) == 0)
  }

  @Test
  func mixAndRoundTrip() {
    let red = Color(red: 1, green: 0, blue: 0)
    let lab = OKLabColor(red)
    #expect(abs(lab.l - 0.627955) < 1e-6)
    #expect(abs(lab.a - 0.224863) < 1e-6)
    #expect(abs(lab.b - 0.125846) < 1e-6)
    let linear = Color.black.mix(with: .white, by: 0.5, in: .linearSRGB)
    #expect(linear.red == 0.5 && linear.alpha == 1)
    let perceptual = Color.black.mix(with: .white, by: 0.5, in: .oklab)
    #expect(abs(perceptual.red - 0.125) < 1e-6)
    let translucent = red.mix(with: .clear, by: 0.75)
    #expect(abs(translucent.red - 0.25) < 1e-6 && translucent.alpha == 0.25)
    #expect(red.mix(with: .blue, by: .nan) == red)
    #expect(red.mix(with: .blue, by: 3) == .blue)
    let huge = Double.greatestFiniteMagnitude
    #expect(OKLabColor(l: huge, a: -huge, b: huge).toColor() == .clear)
  }
}
