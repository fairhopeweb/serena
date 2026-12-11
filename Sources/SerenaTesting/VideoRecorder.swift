private import SerenaCore
public import SerenaRender

/// Errors thrown by `VideoRecorder` when validating inputs, locating `ffmpeg`, or encoding video.
public enum VideoRecorderError: Error, Sendable, Equatable, CustomStringConvertible {
  case emptyFrames
  case invalidDimensions(width: Int, height: Int)
  case mismatchedFrameDimensions(
    expectedWidth: Int,
    expectedHeight: Int,
    actualWidth: Int,
    actualHeight: Int,
    frameIndex: Int
  )
  case invalidFrameRate(Double)
  case emptyOutputPath
  case invalidOutputPath(String)
  case ffmpegNotFound(executable: String)
  case encodingFailed(status: String, stderr: String)
  case launchFailed(String)

  public var description: String {
    switch self {
    case .emptyFrames:
      return "Video encoding requires at least one framebuffer"
    case .invalidDimensions(let width, let height):
      return "Video dimensions must be positive (got \(width)x\(height))"
    case .mismatchedFrameDimensions(let expW, let expH, let actW, let actH, let index):
      return "Frame \(index) has dimensions \(actW)x\(actH), expected \(expW)x\(expH)"
    case .invalidFrameRate(let fps):
      return "Frame rate must be finite and greater than zero (got \(fps))"
    case .emptyOutputPath:
      return "Output video path must not be empty"
    case .invalidOutputPath(let path):
      return "Output video path '\(path)' contains an embedded NUL byte"
    case .ffmpegNotFound(let executable):
      return "Executable '\(executable)' was not found on PATH"
    case .encodingFailed(let status, let stderr):
      let detail = stderr.isEmpty ? "no stderr output" : stderr
      return "ffmpeg encoding failed (\(status)): \(detail)"
    case .launchFailed(let message):
      return "Failed to launch ffmpeg subprocess: \(message)"
    }
  }
}

/// Streams raw RGBA8 framebuffers to `ffmpeg` to encode `.mp4`, `.mov`, or `.webm` recordings
/// cleanly on macOS and Linux with zero `Subprocess` or `NIOCore` dependencies.
public struct VideoRecorder: Sendable {
  /// Maximum stderr bytes collected from `ffmpeg` for diagnostic messages.
  package static let maxStderrBytes: Int = 65_536

  private enum ExecutableSpec: Sendable {
    case name(String)
    case path(String)

    var label: String {
      switch self {
      case .name(let name): return name
      case .path(let path): return path
      }
    }
  }

  private let executableSpec: ExecutableSpec

  public init() {
    self.executableSpec = .name("ffmpeg")
  }

  /// Creates a recorder resolving `executableName` on the inherited `PATH`.
  public init(executableName: String) {
    self.executableSpec = .name(executableName)
  }

  /// Creates a recorder targeting an explicit executable file path.
  public init(executablePath: String) {
    self.executableSpec = .path(executablePath)
  }

  /// Returns `true` when `executableName` resolves to an existing executable file on `PATH`.
  public static func isFFmpegAvailable(executableName: String = "ffmpeg") async -> Bool {
    Self.resolveExecutableOnPATH(named: executableName) != nil
  }

  /// Resolves the configured `ffmpeg` binary on `PATH` or direct path and checks executability.
  public func isFFmpegAvailable() async -> Bool {
    resolveExecutablePath() != nil
  }

  /// Normalizes `outputPath` with an explicit `file:` protocol prefix so leading `-` flags or
  /// protocol schemes like `http://` cannot trigger `ffmpeg` option or network protocol injection.
  package static func safeFFmpegOutputTarget(_ outputPath: String) -> String {
    "file:\(outputPath)"
  }

  /// Builds the exact `ffmpeg` CLI arguments for streaming raw RGBA8 frames into `outputPath`.
  package static func buildFFmpegArguments(
    width: Int,
    height: Int,
    fps: Double,
    outputPath: String
  ) -> [String] {
    var args: [String] = [
      "-y", "-hide_banner", "-loglevel", "error",
      "-protocol_whitelist", "file,pipe",
      "-f", "rawvideo", "-pix_fmt", "rgba",
      "-s", "\(width)x\(height)", "-r", Self.formatFrameRate(fps),
      "-i", "pipe:0",
    ]
    if width % 2 != 0 || height % 2 != 0 {
      args.append(contentsOf: ["-vf", "pad=ceil(iw/2)*2:ceil(ih/2)*2"])
    }
    if Self.isWebMPath(outputPath) {
      args.append(contentsOf: [
        "-c:v", "libvpx-vp9", "-pix_fmt", "yuv420p", "-b:v", "0", "-crf", "30",
      ])
    } else {
      args.append(contentsOf: [
        "-c:v", "libx264", "-pix_fmt", "yuv420p", "-movflags", "+faststart",
      ])
    }
    args.append(Self.safeFFmpegOutputTarget(outputPath))
    return args
  }

  /// Encodes an array of uniform-dimension `RGBA8Framebuffer` values into `outputPath`.
  public func encode(
    frames: [RGBA8Framebuffer],
    fps: Double = 60.0,
    outputPath: String
  ) async throws(VideoRecorderError) {
    let (width, height) = try Self.validateInputs(frames: frames, fps: fps, outputPath: outputPath)
    guard let resolvedPath = resolveExecutablePath() else {
      throw .ffmpegNotFound(executable: executableSpec.label)
    }
    let args = Self.buildFFmpegArguments(
      width: width, height: height, fps: fps, outputPath: outputPath
    )
    let outcome = try await Self.runOffActor(
      executablePath: resolvedPath, arguments: args, frames: frames
    )
    try Self.verifyOutcome(outcome)
  }
}

extension VideoRecorder {
  internal struct ProcessOutcome: Sendable {
    var exitCode: Int32?
    var terminatingSignal: Int32?
    var stderr: String
    var writeError: String?
  }

  @concurrent
  private static func runOffActor(
    executablePath: String,
    arguments: [String],
    frames: [RGBA8Framebuffer]
  ) async throws(VideoRecorderError) -> ProcessOutcome {
    try POSIXFFmpegRunner.run(
      executablePath: executablePath,
      arguments: arguments,
      frames: frames,
      maxStderrBytes: Self.maxStderrBytes
    )
  }

  private static func validateInputs(
    frames: [RGBA8Framebuffer],
    fps: Double,
    outputPath: String
  ) throws(VideoRecorderError) -> (width: Int, height: Int) {
    guard let first = frames.first else { throw .emptyFrames }
    let width = first.width
    let height = first.height
    guard width > 0 && height > 0 else {
      throw .invalidDimensions(width: width, height: height)
    }
    guard fps.isFinite && fps > 0.0 else { throw .invalidFrameRate(fps) }
    guard !outputPath.isEmpty else { throw .emptyOutputPath }
    guard !outputPath.utf8.contains(0) else { throw .invalidOutputPath(outputPath) }
    for (index, frame) in frames.enumerated() where frame.width != width || frame.height != height {
      throw .mismatchedFrameDimensions(
        expectedWidth: width, expectedHeight: height,
        actualWidth: frame.width, actualHeight: frame.height, frameIndex: index
      )
    }
    return (width, height)
  }

  private static func verifyOutcome(_ outcome: ProcessOutcome) throws(VideoRecorderError) {
    let stderr = outcome.stderr.trimmingASCIIWhitespace()
    let statusLabel: String
    let succeeded: Bool
    if let code = outcome.exitCode {
      statusLabel = "exited(\(code))"
      succeeded = code == 0
    } else if let sig = outcome.terminatingSignal {
      statusLabel = "signaled(\(sig))"
      succeeded = false
    } else {
      statusLabel = "unknown"
      succeeded = false
    }
    guard succeeded else {
      throw .encodingFailed(status: statusLabel, stderr: stderr)
    }
    if let writeError = outcome.writeError {
      throw .encodingFailed(
        status: statusLabel,
        stderr: stderr.isEmpty ? writeError : "\(writeError); \(stderr)"
      )
    }
  }

  private func resolveExecutablePath() -> String? {
    switch executableSpec {
    case .path(let path):
      return POSIXFileIO.isExecutableFile(at: path) ? path : nil
    case .name(let name):
      return Self.resolveExecutableOnPATH(named: name)
    }
  }

  private static func resolveExecutableOnPATH(named name: String) -> String? {
    guard POSIXFileIO.isValidPath(name) else { return nil }
    if name.contains("/") || name.contains("\\") {
      return POSIXFileIO.isExecutableFile(at: name) ? name : nil
    }
    guard let pathEnv = SerenaConfiguration.environmentVariable("PATH") else { return nil }
    #if os(Windows)
      let sep: Character = ";"
    #else
      let sep: Character = ":"
    #endif
    for rawDir in pathEnv.split(separator: sep, omittingEmptySubsequences: true) {
      let dir = String(rawDir)
      let candidate = dir.hasSuffix("/") ? "\(dir)\(name)" : "\(dir)/\(name)"
      if POSIXFileIO.isExecutableFile(at: candidate) {
        return candidate
      }
    }
    return nil
  }

  private static func isWebMPath(_ path: String) -> Bool {
    path.lowercased().hasSuffix(".webm")
  }

  private static func formatFrameRate(_ fps: Double) -> String {
    let rounded = fps.rounded()
    if abs(fps - rounded) < 1e-6 && rounded >= 1.0 && rounded <= 10_000.0 {
      return String(Int(rounded))
    }
    return String(fps)
  }
}
