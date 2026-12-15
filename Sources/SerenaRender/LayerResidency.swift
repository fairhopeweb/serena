package import SerenaCore

/// A logical allocation, not an alias such as a bind group or texture view.
package protocol GPUAllocation: AnyObject, Sendable {
  var gpuBytes: GPUMemoryBytes { get }
}

package protocol GPUTextureAllocation: GPUAllocation {
  var width: Int { get }
  var height: Int { get }
}

/// Most windows show only a handful of external streams. Hold those references inline.
package struct GPUExternalImages<Texture: GPUTextureAllocation>: Sendable {
  private var inline: InlineArray<4, Texture?> = .init(repeating: nil)
  private var count = 0
  private var overflow: [Texture] = []

  package init() {}

  package mutating func append(_ texture: Texture) {
    if count < inline.count {
      inline[count] = texture
      count += 1
    } else {
      overflow.append(texture)
    }
  }

  fileprivate func record(in inventory: inout GPUResourceInventory) {
    for index in 0..<count { inventory.record(inline[index]) }
    for texture in overflow { inventory.record(texture) }
  }
}

/// References borrowed by one command submission. Keep them until the completion fence,
/// independent of the pool's reuse policy. Atlas arrays share their immutable storage.
package struct GPUFrameResources<Texture: GPUTextureAllocation, Buffer: GPUAllocation>: Sendable {
  package let layers: [UInt64: Texture]
  private let glyphs: [Texture]
  private let images: [Texture]
  private let outline: Texture?
  private let main: Texture?
  private let instance: Buffer?
  private let effectArena: Buffer?
  private let uniforms: [Buffer]
  private let scratch: [Texture]
  private let external: GPUExternalImages<Texture>

  package init(
    layers: [UInt64: Texture], glyphs: [Texture], images: [Texture], outline: Texture?,
    main: Texture?, instance: Buffer?, uniforms: [Buffer] = [], scratch: [Texture] = [],
    external: GPUExternalImages<Texture> = .init(), effectArena: Buffer? = nil
  ) {
    self.layers = layers
    self.glyphs = glyphs
    self.images = images
    self.outline = outline
    self.main = main
    self.instance = instance
    self.effectArena = effectArena
    self.uniforms = uniforms
    self.scratch = scratch
    self.external = external
  }

  package func record(in inventory: inout GPUResourceInventory, inFlight: Bool) {
    for (id, texture) in layers {
      inventory.recordLayer(id: id, texture: texture, inFlight: inFlight)
    }
    for texture in glyphs { inventory.record(texture) }
    for texture in images { inventory.record(texture) }
    for texture in scratch { inventory.record(texture) }
    external.record(in: &inventory)
    for buffer in uniforms { inventory.record(buffer) }
    inventory.record(main)
    inventory.record(outline)
    inventory.record(instance)
    inventory.record(effectArena)
  }
}

/// Diagnostic inventory built by walking backend references on demand, not from the gauges.
/// A submitted allocation may still be reusable, or exclusively owned by a pending submission.
package struct GPUResourceInventory: Sendable {
  package struct LayerBacking: Sendable, Equatable {
    package let size: SIMD2<Int>
    package let bytes: UInt64
  }

  package let ownerID: UInt64
  package private(set) var bytes = GPUMemoryBytes()
  package private(set) var layers: [UInt64: LayerBacking] = [:]
  package private(set) var inFlightIDs: Set<UInt64> = []
  private var recorded: Set<ObjectIdentifier> = []

  package init(ownerID: UInt64) {
    self.ownerID = ownerID
  }

  package mutating func record(_ allocation: (some GPUAllocation)?) {
    guard let allocation, recorded.insert(ObjectIdentifier(allocation)).inserted else { return }
    bytes.buffers += allocation.gpuBytes.buffers
    bytes.textures += allocation.gpuBytes.textures
  }

  fileprivate mutating func recordLayer(
    id: UInt64, texture: some GPUTextureAllocation, inFlight: Bool
  ) {
    record(texture)
    if inFlight {
      inFlightIDs.insert(id)
    } else {
      layers[id] = LayerBacking(
        size: SIMD2(texture.width, texture.height), bytes: texture.gpuBytes.textures)
    }
  }
}
