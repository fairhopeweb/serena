import SerenaCore
import SerenaLayout
import SerenaMotion
import Testing

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

@Suite("MotionTrace JSONL Foundation Decoding")
struct MotionTraceJSONLTests {
  private struct DecodedHeader: Decodable {
    let type: String
    let launch: String
    let width: Double
    let height: Double
    let hz: Double
    let scale: Double
    let platform: String
    let units: String
    let clock: String
  }

  private struct DecodedNode: Decodable {
    let id: UInt64
    let x: Double
    let y: Double
    let w: Double
    let h: Double
    let o: Double
    let s: Double
    let r: Double
    let b: Double
    let p: String
  }

  private struct DecodedFrame: Decodable {
    let t: Double
    let n: Int
    let e: [DecodedNode]
    let g: [UInt64]?
  }

  @Test("MotionTrace.toJSONL emits valid sorted-key JSONL with NaN/-0.0 sanitization and escapes")
  func motionTraceJSONLRoundTrip() throws {
    let launchName = "apps/demo \"quoted\"\\slash\n\t\u{0000}\u{0008}\u{000C}\u{001F}"
    var trace = MotionTrace(
      launch: launchName,
      width: -0.0,
      height: .nan,
      hz: 120.0,
      scale: 2.0
    )
    let node = PresentedNode(
      id: 42,
      rect: LayoutRect(x: -0.0, y: 12.3456, width: .infinity, height: 48.0),
      opacity: 0.75,
      scale: SIMD2(1.0, 1.0),
      rotation: .nan,
      blur: -0.0,
      phase: .entering
    )
    trace.recordFrame(at: 0.0, nodes: [node])
    trace.recordFrame(at: 1.0 / 120.0, nodes: [], exited: [42, 99])

    let raw = trace.toJSONL()
    let lines = raw.split(separator: "\n").map(String.init)
    #expect(lines.count == 3)
    #expect(!lines[0].contains("\\/"))
    #expect(!lines[0].contains("-0"))
    #expect(!lines[1].contains("-0"))

    let decoder = JSONDecoder()
    let header = try decoder.decode(DecodedHeader.self, from: Data(lines[0].utf8))
    #expect(header.type == "header")
    #expect(header.launch == launchName)
    #expect(header.width == 0.0)
    #expect(header.height == 0.0)
    #expect(header.hz == 120.0)
    #expect(header.scale == 2.0)
    #expect(header.platform == "serena")
    #expect(header.units == "pt")
    #expect(header.clock == "virtual")

    let frame1 = try decoder.decode(DecodedFrame.self, from: Data(lines[1].utf8))
    #expect(frame1.t == 0.0)
    #expect(frame1.n == 1)
    #expect(frame1.g == nil)
    #expect(!lines[1].contains("\"g\""))
    let n1 = try #require(frame1.e.first)
    #expect(n1.id == 42)
    #expect(n1.x == 0.0)
    #expect(n1.y == 12.346)
    #expect(n1.w == 0.0)
    #expect(n1.h == 48.0)
    #expect(n1.o == 0.75)
    #expect(n1.r == 0.0)
    #expect(n1.b == 0.0)
    #expect(n1.p == "entering")

    let frame2 = try decoder.decode(DecodedFrame.self, from: Data(lines[2].utf8))
    #expect(frame2.n == 2)
    #expect(frame2.e.isEmpty)
    #expect(frame2.g == [42, 99])
  }
}
