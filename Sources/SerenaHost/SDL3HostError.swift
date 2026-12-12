/// Structured error diagnostics emitted by the live SDL3 window host backend.
package enum SDL3HostError: Error, Sendable, Equatable, CustomStringConvertible {
  case libraryUnavailable(searchedPaths: [String])
  case missingSymbol(String)
  case initializationFailed(String)
  case windowCreationFailed(String)
  case unsupportedVideoDriver(String)
  case surfaceExtractionFailed(String)
  case alreadyClosed
  case invalidSize(width: Int32, height: Int32)

  package var description: String {
    switch self {
    case .libraryUnavailable(let paths):
      return "SDL3 shared library unavailable (searched: \(paths.joined(separator: ", ")))"
    case .missingSymbol(let name):
      return "SDL3 shared library is missing required symbol '\(name)'"
    case .initializationFailed(let detail):
      return "SDL3 initialization failed: \(detail)"
    case .windowCreationFailed(let detail):
      return "SDL3 window creation failed: \(detail)"
    case .unsupportedVideoDriver(let driver):
      return "SDL3 video driver '\(driver)' does not support native WebGPU surface extraction"
    case .surfaceExtractionFailed(let detail):
      return "SDL3 native surface extraction failed: \(detail)"
    case .alreadyClosed:
      return "SDL3 window host has already been closed"
    case .invalidSize(let width, let height):
      return "Invalid window size: \(width)x\(height) (expected 1...16384)"
    }
  }
}
