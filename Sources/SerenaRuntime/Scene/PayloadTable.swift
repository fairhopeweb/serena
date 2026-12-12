import SerenaCore

/// Dense contiguous table mapping `NodeID` to `PresentedNodePayload` using swap-remove slot
/// indexing, avoiding sparse 65,536-bucket dictionary overhead for large payload values.
internal struct PayloadTable: Sendable {
  private var storage: [PresentedNodePayload] = []
  private var slotByID: [NodeID: Int32] = [:]

  internal var count: Int { storage.count }
  internal var capacity: Int { storage.capacity }
  internal var isEmpty: Bool { storage.isEmpty }
  internal var values: [PresentedNodePayload] { storage }
  internal var keys: Dictionary<NodeID, Int32>.Keys { slotByID.keys }

  internal mutating func reserveCapacity(_ minimumCapacity: Int) {
    storage.reserveCapacity(minimumCapacity)
    slotByID.reserveCapacity(minimumCapacity)
  }

  internal subscript(nodeID: NodeID) -> PresentedNodePayload? {
    get {
      guard let idx = slotByID[nodeID] else { return nil }
      return storage[Int(idx)]
    }
    set {
      if let payload = newValue {
        precondition(payload.nodeID == nodeID, "PayloadTable key mismatch")
        if let existingIdx = slotByID[nodeID] {
          storage[Int(existingIdx)] = payload
        } else {
          let nextIdx = Int32(storage.count)
          storage.append(payload)
          slotByID[nodeID] = nextIdx
        }
      } else {
        _ = removeValue(forKey: nodeID)
      }
    }
  }

  @discardableResult
  internal mutating func removeValue(forKey nodeID: NodeID) -> PresentedNodePayload? {
    guard let rawIdx = slotByID.removeValue(forKey: nodeID) else {
      return nil
    }
    let idx = Int(rawIdx)
    let lastIdx = storage.count - 1
    let removed = storage[idx]
    if idx != lastIdx {
      let moved = storage.removeLast()
      storage[idx] = moved
      slotByID[moved.nodeID] = rawIdx
    } else {
      storage.removeLast()
    }
    return removed
  }
}
