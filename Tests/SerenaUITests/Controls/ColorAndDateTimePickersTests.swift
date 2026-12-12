import Observation
import SerenaA11y
import SerenaCore
import SerenaRender
import SerenaRuntime
import SerenaUI
import Testing

@AppActor
@Observable
private final class PickersHarnessModel {
  var date = CalendarDate(clampingYear: 2024, month: 2, day: 28)
  var time = ClockTime(hour: 14, minute: 30, second: 0)
  var color = OKLCHColor(lightness: 0.62, chroma: 0.18, hue: 250).toColor()
}

private struct PickersHarnessView: View {
  let model: PickersHarnessModel

  var body: some View {
    let minDate = CalendarDate(clampingYear: 2024, month: 2, day: 10)
    let maxDate = CalendarDate(clampingYear: 2024, month: 3, day: 15)
    HStack(alignment: .top, spacing: 12) {
      DatePicker(
        "Release",
        selection: Binding(get: { model.date }, set: { model.date = $0 }),
        in: minDate...maxDate,
        keyPrefix: "dp"
      )
      VStack(alignment: .leading, spacing: 8) {
        TimeField(
          "Alarm",
          time: Binding(get: { model.time }, set: { model.time = $0 }),
          use24Hour: false,
          showSeconds: true,
          keyPrefix: "tf"
        )
        ColorPicker(
          "Accent",
          selection: Binding(get: { model.color }, set: { model.color = $0 }),
          keyPrefix: "cp"
        )
      }
    }
    .padding(12)
  }
}

@Suite("SerenaUI — ColorPicker, DatePicker, TimeField, OKLCHColor & CalendarDate")
struct ColorAndDateTimePickersTests {
  init() { ensureTestGPUBackendRegistered() }

  @Test("CalendarDate leap-year, weekday, month arithmetic, and Int overflow guards")
  func calendarDateMathAndOverflowGuards() throws {
    #expect(CalendarDate.isLeapYear(2000) == true)
    #expect(CalendarDate.isLeapYear(1900) == false)
    #expect(CalendarDate.isLeapYear(2024) == true)
    #expect(CalendarDate.isLeapYear(2100) == false)
    #expect(CalendarDate.daysInMonth(year: 2024, month: 2) == 29)
    #expect(CalendarDate.daysInMonth(year: 2023, month: 2) == 28)
    #expect(CalendarDate(year: 2023, month: 2, day: 29) == nil)

    let epoch = try #require(CalendarDate(year: 1970, month: 1, day: 1))
    #expect(epoch.daysSinceEpoch == 0 && epoch.weekday == .thursday)
    #expect(CalendarDate(daysSinceEpoch: 0) == epoch)

    let jan31 = try #require(CalendarDate(year: 2024, month: 1, day: 31))
    #expect(jan31.addingMonths(1).isoString == "2024-02-29")
    #expect(jan31.addingMonths(13).isoString == "2025-02-28")
    #expect(jan31.addingDays(29).isoString == "2024-02-29")

    let minD = CalendarDate(daysSinceEpoch: Int.min)
    let maxD = CalendarDate(daysSinceEpoch: Int.max)
    #expect(minD < maxD)
    let clamped = CalendarDate(clampingYear: Int.max, month: 99, day: 99)
    #expect(clamped.month == 12 && clamped.day == 31)
    let base = CalendarDate(clampingYear: 2024, month: 6, day: 15)
    #expect(base.addingDays(Int.max) > base)
    #expect(base.addingDays(Int.min) < base)
    #expect(base.addingMonths(Int.max) > base)
    #expect(base.addingMonths(Int.min) < base)
    #expect(CalendarDate(year: Int.max, month: 1, day: 1) == nil)
  }

  @Test("OKLCHColor round-trips perceptual values, clamps out-of-gamut chromas, sanitizes NaN")
  func oklchColorHexAndMutationSafety() throws {
    let parsed = try #require(OKLCHColor.parseHex("#3B82F6"))
    let lch = OKLCHColor(parsed)
    #expect(OKLCHColor.formatHex(lch.toColor()) == "#3B82F6")

    let withAlpha = try #require(OKLCHColor.parseHex("#10203080"))
    #expect(OKLCHColor.formatHex(withAlpha, includeAlpha: true) == "#10203080")
    #expect(OKLCHColor.parseHex("not-a-color") == nil)

    var negChroma = OKLCHColor(lightness: 0.55, chroma: 0.2, hue: 120, alpha: 1.0)
    negChroma.chroma = -0.3
    let gray = negChroma.toColor()
    #expect(abs(gray.red - gray.green) < 1e-4 && abs(gray.green - gray.blue) < 1e-4)

    var corrupted = OKLCHColor(lightness: 0.5, chroma: 0.1, hue: 30, alpha: 0.8)
    corrupted.lightness = .nan
    corrupted.chroma = .infinity
    corrupted.hue = .infinity
    corrupted.alpha = .nan
    let safe = corrupted.toColor()
    #expect(safe.red.isFinite && safe.green.isFinite && safe.blue.isFinite && safe.alpha.isFinite)

    corrupted.alpha = -0.3
    #expect(corrupted.toColor() == .clear)
  }

  @Test("DatePicker, TimeField, and ColorPicker mount, render, and respond to semantic actions")
  @AppActor
  func pickersInteractiveEndToEnd() async throws {
    let model = PickersHarnessModel()
    let host = await SerenaAppHost.start(
      root: PickersHarnessView(model: model),
      width: 680,
      height: 460
    )
    _ = try await host.commitAndRender(at: 0.0)

    #expect(await host.invokeSemanticAction(.press, on: "dp.day.2024-02-29") == true)
    #expect(model.date.isoString == "2024-02-29")

    #expect(await host.invokeSemanticAction(.press, on: "tf.ampm") == true)
    #expect(model.time.hour == 2)
    #expect(await host.invokeSemanticAction(.press, on: "tf.hour.inc") == true)
    #expect(model.time.hour == 3)

    let previousColor = model.color
    #expect(await host.invokeSemanticAction(.press, on: "cp.swatch.0") == true)
    #expect(model.color != previousColor)

    let png = try await host.capturePNG()
    let meta = try PNGCodec.validate(png)
    #expect(meta.width == 680 && meta.height == 460)
  }
}
