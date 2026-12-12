import SerenaRender
import Testing

@Suite("Byte-exact vertex buffer updates")
struct GPUInstanceUploadTests {
  private func writes(
    _ upload: GPUInstanceUpload, _ source: [GPUInstance], _ composites: [GPUInstance] = []
  ) -> [Range<Int>] {
    let stride = MemoryLayout<GPUInstance>.stride
    var ranges: [Range<Int>] = []
    let input: Span<GPUInstance> = source.isEmpty ? .init() : source.span
    let total = upload.upload(input, composites: composites) { offset, bytes in
      #expect(offset % stride == 0)
      #expect(bytes.byteCount % stride == 0)
      ranges.append((offset / stride)..<((offset + bytes.byteCount) / stride))
    }
    #expect(total == ranges.reduce(0) { $0 + $1.count * stride })
    return ranges
  }

  @Test("Adjacent edits span block boundaries and synthetic layer records")
  func ranges() {
    let upload = GPUInstanceUpload()
    var source = [GPUInstance](repeating: .init(rect: .zero), count: 100)
    var composites = [GPUInstance.layerBegin()]
    #expect(writes(upload, source, composites) == [0..<101])
    for i in [1, 31, 32, 33, 80, 99] { source[i].fade.w = 123 }
    composites[0].fill.x = 1
    #expect(writes(upload, source, composites) == [1..<2, 31..<34, 80..<81, 99..<101])
    #expect(upload.instances == source + composites)
    #expect(writes(upload, source, composites).isEmpty)
    #expect(writes(upload, source + composites) == [0..<101])
    #expect(writes(upload, []).isEmpty)
    #expect(writes(upload, []).isEmpty)
    #expect(upload.instances.isEmpty)
    #expect(writes(upload, source) == [0..<100])
  }

  @Test("Unchanged NaN payloads keep the same allocation; signed zero is not equal by bytes")
  func exactRepresentation() {
    let upload = GPUInstanceUpload()
    var source = [GPUInstance](repeating: .init(rect: .zero), count: 1024)
    source[500].uv.w = Float(bitPattern: 0x7FC0_0001)
    #expect(writes(upload, source) == [0..<1024])
    let retained = upload.instances
    for _ in 0..<100 {
      let total = upload.upload(source.span, composites: .init()) { _, _ in
        Issue.record("Unexpected write")
      }
      #expect(total == 0)
    }
    let shared = retained.withUnsafeBufferPointer { a in
      upload.instances.withUnsafeBufferPointer { b in unsafe a.baseAddress == b.baseAddress }
    }
    #expect(shared)
    source[500].uv.w = Float(bitPattern: 0x7FC0_0002)
    source[1].fill.y = -0.0
    #expect(writes(upload, source) == [1..<2, 500..<501])
    #expect(upload.instances[1].fill.y.bitPattern == 0x8000_0000)
    #expect(upload.instances[500].uv.w.bitPattern == 0x7FC0_0002)
  }

  @Test("Sparse edits update the existing allocation in place")
  func sparseAllocation() {
    let upload = GPUInstanceUpload()
    var source = [GPUInstance](repeating: .init(rect: .zero), count: 1024)
    #expect(writes(upload, source) == [0..<1024])
    let address = upload.instances.withUnsafeBufferPointer {
      Int(bitPattern: $0.baseAddress)
    }
    for index in 0..<100 {
      source[index].fade.w = 1
      #expect(writes(upload, source) == [index..<(index + 1)])
      let current = upload.instances.withUnsafeBufferPointer {
        Int(bitPattern: $0.baseAddress)
      }
      #expect(address == current)
    }
    upload.invalidate(releasingStorage: true)
    #expect(upload.instances.capacity == 0)
    #expect(writes(upload, source) == [0..<1024])
  }

  @Test("Uncertain order, kind changes, fragmented edits and lost baselines re-prime the buffer")
  func fullFallback() {
    let upload = GPUInstanceUpload()
    var source = (0..<64).map { GPUInstance(rect: SIMD4(Float($0), 0, 1, 1)) }
    #expect(writes(upload, source) == [0..<64])
    source.swapAt(4, 50)
    #expect(writes(upload, source) == [0..<64])
    source[5] = .layerEnd()
    #expect(writes(upload, source) == [0..<64])
    for i in 0..<20 { source[i].fill.y = 1 }
    #expect(writes(upload, source) == [0..<64])
    source += source
    #expect(writes(upload, source) == [0..<128])
    for i in stride(from: 0, to: 40, by: 2) { source[i].fill.x = 1 }
    #expect(writes(upload, source) == [0..<128])
    #expect(upload.instances == source)
    upload.invalidate()
    #expect(writes(upload, source) == [0..<128])
  }
}
