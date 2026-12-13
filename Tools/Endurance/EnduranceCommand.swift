import SerenaEndurance

@main
struct EnduranceCommand {
  static func main() async throws {
    try await EnduranceProbe.timed.run()
  }
}
