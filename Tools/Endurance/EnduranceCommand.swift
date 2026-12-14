import SerenaEndurance

@main
struct EnduranceCommand {
  static func main() async throws {
    try EnduranceProbe.configureStandaloneLogging()
    try await EnduranceProbe.timed.run()
  }
}
