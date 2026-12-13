/// Probe assertions must throw in optimized builds, including outside a Swift Testing process.
struct EnduranceFailure: Error, CustomStringConvertible {
  let description: String
}

func check(
  _ condition: Bool, _ message: String, fileID: StaticString = #fileID, line: UInt = #line
) throws(EnduranceFailure) {
  guard condition else { throw EnduranceFailure(description: "\(fileID):\(line): \(message)") }
}

func unwrap<Value>(
  _ value: Value?, _ message: String, fileID: StaticString = #fileID, line: UInt = #line
) throws(EnduranceFailure) -> Value {
  guard let value else { throw EnduranceFailure(description: "\(fileID):\(line): \(message)") }
  return value
}
