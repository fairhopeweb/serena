public import SerenaRef
public import Subprocess

#if canImport(Darwin)
  private import Darwin
#elseif canImport(Glibc)
  private import Glibc
#elseif canImport(Musl)
  private import Musl
#elseif canImport(Android)
  private import Android
#endif

#if canImport(System)
  private import System
#else
  private import SystemPackage
#endif

@safe
private enum POSIXPipeGuard {
  private static let installed: Void = {
    #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Android)
      _ = signal(SIGPIPE, SIG_IGN)
    #endif
  }()

  static func ignoreSIGPIPE() {
    _ = Self.installed
  }
}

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

/// Streams raw RGBA8 framebuffers to `ffmpeg` via `Subprocess` 1.0 to encode `.mp4`, `.mov`, or
/// `.webm` recordings cleanly on macOS and Linux.
public struct VideoRecorder: Sendable {
  /// Maximum stderr bytes collected from `ffmpeg` for diagnostic messages.
  public static let maxStderrBytes: Int = 65_536

  private struct StdinWriteOutcome: Sendable {
    var writeError: String?
    var truncatedFrameIndex: Int?
    var expectedBytes: Int = 0
    var writtenBytes: Int = 0
  }

  public let executable: Executable
  public let environment: Environment

  public init(
    executable: Executable = .name("ffmpeg"),
    environment: Environment = .inherit
  ) {
    self.executable = executable
    self.environment = environment
  }

  /// Creates a recorder resolving `executableName` on the inherited `PATH`.
  public init(executableName: String) {
    self.executable = .name(executableName)
    self.environment = .inherit
  }

  /// Creates a recorder targeting an explicit executable file path.
  public init(executablePath: String) {
    self.executable = .path(FilePath(executablePath))
    self.environment = .inherit
  }

  /// Returns `true` when `executable` resolves to an existing executable file via `Subprocess` 1.0.
  public static func isFFmpegAvailable(
    executable: Executable = .name("ffmpeg"),
    environment: Environment = .inherit
  ) async -> Bool {
    do {
      let resolvedPath = try await executable.resolveExecutablePath(in: environment)
      return POSIXFileIO.isExecutableFile(at: resolvedPath.string)
    } catch {
      return false
    }
  }

  /// Resolves the configured `ffmpeg` binary on `PATH` or direct path and checks executability.
  public func isFFmpegAvailable() async -> Bool {
    await Self.isFFmpegAvailable(executable: executable, environment: environment)
  }

  /// Normalizes `outputPath` with an explicit `file:` protocol prefix so leading `-` flags or
  /// protocol schemes like `http://` cannot trigger `ffmpeg` option or network protocol injection.
  public static func safeFFmpegOutputTarget(_ outputPath: String) -> String {
    "file:\(outputPath)"
  }

  /// Builds the exact `ffmpeg` CLI arguments for streaming raw RGBA8 frames into `outputPath`.
  public static func buildFFmpegArguments(
    width: Int,
    height: Int,
    fps: Double,
    outputPath: String
  ) -> [String] {
    var args: [String] = [
      "-y",
      "-hide_banner",
      "-loglevel",
      "error",
      "-protocol_whitelist",
      "file,pipe",
      "-f",
      "rawvideo",
      "-pix_fmt",
      "rgba",
      "-s",
      "\(width)x\(height)",
      "-r",
      Self.formatFrameRate(fps),
      "-i",
      "pipe:0",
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
    POSIXPipeGuard.ignoreSIGPIPE()
    let (width, height) = try Self.validateInputs(frames: frames, fps: fps, outputPath: outputPath)
    let resolvedExecutable = try await resolveExecutable()
    let args = Self.buildFFmpegArguments(
      width: width,
      height: height,
      fps: fps,
      outputPath: outputPath
    )

    do {
      let result = try await Subprocess.run(
        resolvedExecutable,
        arguments: Arguments(args),
        environment: environment,
        input: .inputWriter,
        output: .discarded,
        error: .string(limit: Self.maxStderrBytes)
      ) { execution in
        var outcome = StdinWriteOutcome()
        for (index, frame) in frames.enumerated() {
          do {
            let written = try await execution.standardInputWriter.write(frame.bytes)
            if written != frame.bytes.count {
              outcome.truncatedFrameIndex = index
              outcome.expectedBytes = frame.bytes.count
              outcome.writtenBytes = written
              break
            }
          } catch let error as SubprocessError {
            outcome.writeError = error.description
            break
          }
        }
        try? await execution.standardInputWriter.finish()
        return outcome
      }

      try Self.verifyResult(
        status: result.terminationStatus,
        stderr: result.standardError,
        outcome: result.closureResult
      )
    } catch let error as VideoRecorderError {
      throw error
    } catch let error as SubprocessError {
      if error.code == .executableNotFound {
        throw .ffmpegNotFound(executable: executable.description)
      }
      if error.code == .outputLimitExceeded {
        throw .encodingFailed(status: "stderr-limit-exceeded", stderr: error.description)
      }
      throw .launchFailed(error.description)
    } catch {
      throw .launchFailed(String(describing: error))
    }
  }
}

extension VideoRecorder {
  private static func validateInputs(
    frames: [RGBA8Framebuffer],
    fps: Double,
    outputPath: String
  ) throws(VideoRecorderError) -> (width: Int, height: Int) {
    guard let first = frames.first else {
      throw .emptyFrames
    }
    let width = first.width
    let height = first.height
    guard width > 0 && height > 0 else {
      throw .invalidDimensions(width: width, height: height)
    }
    guard fps.isFinite && fps > 0.0 else {
      throw .invalidFrameRate(fps)
    }
    guard !outputPath.isEmpty else {
      throw .emptyOutputPath
    }
    guard !outputPath.utf8.contains(0) else {
      throw .invalidOutputPath(outputPath)
    }
    for (index, frame) in frames.enumerated() where frame.width != width || frame.height != height {
      throw .mismatchedFrameDimensions(
        expectedWidth: width,
        expectedHeight: height,
        actualWidth: frame.width,
        actualHeight: frame.height,
        frameIndex: index
      )
    }
    return (width, height)
  }

  private static func verifyResult(
    status: TerminationStatus,
    stderr rawStderr: String,
    outcome: StdinWriteOutcome
  ) throws(VideoRecorderError) {
    let stderr = Self.trimWhitespace(rawStderr)
    guard status.isSuccess else {
      throw .encodingFailed(status: status.description, stderr: stderr)
    }
    if let frameIndex = outcome.truncatedFrameIndex {
      let detail =
        "Short write on frame \(frameIndex): wrote \(outcome.writtenBytes) of "
        + "\(outcome.expectedBytes) bytes"
      throw .encodingFailed(
        status: status.description,
        stderr: stderr.isEmpty ? detail : "\(detail); \(stderr)"
      )
    }
    if let writeError = outcome.writeError {
      throw .encodingFailed(
        status: status.description,
        stderr: stderr.isEmpty ? writeError : "\(writeError); \(stderr)"
      )
    }
  }

  private func resolveExecutable() async throws(VideoRecorderError) -> Executable {
    do {
      let resolvedPath = try await executable.resolveExecutablePath(in: environment)
      guard POSIXFileIO.isExecutableFile(at: resolvedPath.string) else {
        throw VideoRecorderError.ffmpegNotFound(executable: executable.description)
      }
      return .path(resolvedPath)
    } catch let error as VideoRecorderError {
      throw error
    } catch let error as SubprocessError where error.code == .executableNotFound {
      throw .ffmpegNotFound(executable: executable.description)
    } catch {
      throw .launchFailed(String(describing: error))
    }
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

  private static func trimWhitespace(_ text: String) -> String {
    let bytes = Array(text.utf8)
    var start = 0
    var end = bytes.count
    while start < end && Self.isASCIIWhitespace(bytes[start]) {
      start += 1
    }
    while end > start && Self.isASCIIWhitespace(bytes[end - 1]) {
      end -= 1
    }
    return String(decoding: bytes[start..<end], as: UTF8.self)
  }

  private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
    byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D
  }
}
