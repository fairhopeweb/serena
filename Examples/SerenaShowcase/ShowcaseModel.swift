import Observation
import Serena
import SerenaInspector

/// Live-tunable showcase parameters registered directly with `InspectorKnobStore`.
struct ShowcaseKnobs: Sendable {
  static let cardRadiusID = "showcase.cardRadius"
  static let accentBoostID = "showcase.accentBoost"

  var cardRadius: Float = 14
  var accentBoost: Double = 1.0

  /// Registers all showcase knob descriptors into `store`.
  func register(into store: InspectorKnobStore) {
    store.registerFloat(
      id: Self.cardRadiusID,
      value: Double(cardRadius),
      min: 4,
      max: 28,
      description: "Card Corner Radius",
      provenance: SourceProvenance()
    )
    store.registerFloat(
      id: Self.accentBoostID,
      value: accentBoost,
      min: 0.6,
      max: 1.4,
      description: "Accent Luminance Boost",
      provenance: SourceProvenance()
    )
  }

  /// Creates an `InspectorKnobStore` pre-populated with default showcase knobs.
  static func makeStore(initial: ShowcaseKnobs = ShowcaseKnobs()) -> InspectorKnobStore {
    let store = InspectorKnobStore()
    initial.register(into: store)
    return store
  }
}

/// `@AppActor @Observable` state powering `SerenaShowcase`.
@AppActor
@Observable
final class ShowcaseModel {
  static let totalRowCount = 100_000
  static let listRowHeight: Float = 32
  static let listViewportHeight: Float = 360

  var lightsOn: Bool
  var isDark: Bool
  let notesController: TextFieldController
  var virtualScrollOffset: Double
  let audioLevel: Live<Float>
  var pulseCount: Int
  let knobStore: InspectorKnobStore

  private var didToggleTheme: Bool
  private let defaultKnobs = ShowcaseKnobs()

  init(
    lightsOn: Bool = false,
    isDark: Bool = false,
    notes: String = "Inspect with --tree or --inspector-sock",
    virtualScrollOffset: Double = 0.0,
    audioLevel: Float = 0.42,
    knobStore: InspectorKnobStore = ShowcaseKnobs.makeStore()
  ) {
    self.lightsOn = lightsOn
    self.isDark = isDark
    self.notesController = TextFieldController(text: notes)
    self.virtualScrollOffset = max(0.0, virtualScrollOffset)
    self.audioLevel = Live(min(max(audioLevel, 0.0), 1.0))
    self.pulseCount = 0
    self.knobStore = knobStore
    self.didToggleTheme = isDark
  }

  /// Creates the configured model preset matching one of the registered showcase scene names.
  static func preset(
    for sceneName: String,
    knobStore: InspectorKnobStore
  ) -> ShowcaseModel {
    switch sceneName {
    case "lights-on":
      return ShowcaseModel(
        lightsOn: true,
        isDark: false,
        notes: "Studio key lights warm at 5600K",
        virtualScrollOffset: 120.0 * Double(Self.listRowHeight),
        audioLevel: 0.86,
        knobStore: knobStore
      )
    case "dark-mode":
      return ShowcaseModel(
        lightsOn: true,
        isDark: true,
        notes: "Dark palette + frosted glass telemetry",
        virtualScrollOffset: 2_048.0 * Double(Self.listRowHeight),
        audioLevel: 0.74,
        knobStore: knobStore
      )
    case "virtual-scrolled":
      return ShowcaseModel(
        lightsOn: false,
        isDark: false,
        notes: "Deep scroll precision at row 42,000",
        virtualScrollOffset: 42_000.0 * Double(Self.listRowHeight),
        audioLevel: 0.64,
        knobStore: knobStore
      )
    default:
      return ShowcaseModel(knobStore: knobStore)
    }
  }

  /// Active card corner radius read live from `InspectorKnobStore`.
  var cardRadius: Float {
    let raw =
      knobStore.floatValue(for: ShowcaseKnobs.cardRadiusID) ?? Double(defaultKnobs.cardRadius)
    return Float(min(max(raw, 4.0), 28.0))
  }

  /// Active accent luminance boost read live from `InspectorKnobStore`.
  var accentBoost: Double {
    let raw = knobStore.floatValue(for: ShowcaseKnobs.accentBoostID) ?? defaultKnobs.accentBoost
    return min(max(raw, 0.6), 1.4)
  }

  /// Index of the top visible row in the 100,000-row virtual feed.
  var firstVisibleRow: Int {
    let maxRow = max(0, Self.totalRowCount - 1)
    let row = Int((virtualScrollOffset / Double(Self.listRowHeight)).rounded(.down))
    return min(max(row, 0), maxRow)
  }

  /// Resolves the active `Theme` combining CLI environment tokens with interactive theme state.
  func resolvedTheme(from envTheme: Theme) -> Theme {
    if isDark {
      return envTheme.colorScheme == .dark ? envTheme : .dark
    }
    if didToggleTheme {
      return envTheme.colorScheme == .light ? envTheme : .light
    }
    return envTheme
  }

  /// Computes the knob-modulated accent color in premultiplied linear RGBA space.
  func boostedAccent(for theme: Theme) -> Color {
    let base = theme.palette.accent
    let factor = Float(accentBoost)
    return Color(
      red: min(max(base.red * factor, 0), 1),
      green: min(max(base.green * factor, 0), 1),
      blue: min(max(base.blue * factor, 0), 1),
      alpha: base.alpha
    )
  }

  /// Updates the studio lights switch and bumps the lock-free 120 Hz meter accordingly.
  func setLightsOn(_ next: Bool) {
    lightsOn = next
    setAudioLevel(next ? 0.84 : 0.36)
  }

  /// Switches between light and dark semantic palettes.
  func setDark(_ next: Bool) {
    isDark = next
    didToggleTheme = true
  }

  /// Updates the 120 Hz lock-free meter bar without triggering an `@AppActor` view commit.
  func setAudioLevel(_ level: Float) {
    let clamped = level.isFinite ? min(max(level, 0.05), 1.0) : 0.05
    _ = audioLevel.set(clamped)
  }

  /// Pulses the audio meter and increments the interaction counter.
  func pulseMeter() {
    pulseCount += 1
    let steps: [Float] = [0.92, 0.68, 0.45, 0.82, 0.58]
    setAudioLevel(steps[pulseCount % steps.count])
  }

  /// Applies an incremental scroll delta to the 100,000-row virtual list offset.
  func scrollVirtualList(by deltaY: Float) {
    guard deltaY.isFinite else { return }
    let contentHeight = Double(Self.totalRowCount) * Double(Self.listRowHeight)
    let maxOffset = max(0.0, contentHeight - Double(Self.listViewportHeight))
    virtualScrollOffset = min(max(virtualScrollOffset + Double(deltaY), 0.0), maxOffset)
  }

  /// Jumps the 100,000-row virtual list directly to `row`.
  func jumpToRow(_ row: Int) {
    let clamped = min(max(row, 0), Self.totalRowCount - 1)
    virtualScrollOffset = Double(clamped) * Double(Self.listRowHeight)
  }

  /// Deterministic O(1) synthetic telemetry entry for any row in `0..<100_000`.
  nonisolated static func rowSummary(at index: Int) -> (tag: String, label: String, latency: String)
  {
    let tags = ["GPU", "TXT", "LAY", "SPR", "RPC"]
    let labels = [
      "SDF uber-shader commit",
      "Atlas R8 tile uploaded",
      "Flex + Grid layout pass",
      "Spring C1 retarget ok",
      "Semantic tree snapshot",
    ]
    let slot = abs(index) % tags.count
    let wholeMs = 1 + (abs(index) % 6)
    let tenthMs = (abs(index) * 3) % 10
    return (tags[slot], labels[slot], "\(wholeMs).\(tenthMs)ms")
  }
}
