import Serena
import Testing

@Suite("Public text and font contracts")
struct RichTextContractTests {
  @Test("A diagram can measure a capped tag away from the application actor")
  func detachedMeasurement() async {
    let measurer = TextMeasurer()
    let tag = "a-very-long-project-identifier-1234"
    let features: FontFeatureSet = ["liga": 0, "tnum": 1]
    let span = TextSpan(
      range: 0..<tag.utf8.count, fontSize: 14, style: .normal, fontFeatures: features,
      layoutInsets: HorizontalInsets(leading: 4, trailing: 4), keepTogether: true,
      maxInlineWidth: 94, truncationMode: .middle)
    let measured: TextMeasurement = await Task.detached {
      measurer.measure(tag, spans: [span])
    }.value
    #expect(measured.wasTruncated)
    #expect(measured.width > 0 && measured.width <= 94)
    #expect(measured.firstBaseline == measured.lastBaseline)
    #expect(measured == measurer.measure(tag, spans: [span]))
  }

  @Test("A view can combine a custom font, inline icon and context action")
  @AppActor
  func runBuilder() async throws {
    let chip = StyledTextRun(
      "\u{FFFC}Workspace", link: "hub://workspace", keepTogether: true,
      attachment: InlineAttachmentMetrics(id: 4, width: 16, ascent: 14),
      background: TextSpanDecoration(fill: .white, hoverFill: .black, cornerRadius: 5),
      selectionGranularity: .atomic, copyReplacement: "Workspace",
      attachmentImage: Image(systemName: "link"), linkID: "workspace",
      onOpen: { _ in }, onHover: { _, _, _ in }
    ).contextMenu { Button("Share") {} }
    let font = Font.custom("Inter", size: 14)
      .features(["liga": 0]).monospacedDigit().variation(FontVariationAxisTag.weight, 450)
    let root = Text(styledRuns: [chip], allowedSchemes: ["hub"]).font(font).id("chip")
    let host = await SerenaAppHost.start(root: root, width: 220, height: 60)
    _ = try await host.commitAndRender(at: 0)
    #expect(host.semanticTreeJSON().contains("Workspace"))
  }
}
