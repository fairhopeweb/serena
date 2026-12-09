import Observation
import Serena

/// Top-level categorized macOS System Settings panes.
enum SettingsPane: String, CaseIterable, Sendable, Hashable, Identifiable {
  case wifi
  case bluetooth
  case notifications
  case sound
  case focus
  case general
  case appearance
  case displays
  case battery
  case privacy
  case keyboard

  var id: String { rawValue }

  var title: String {
    switch self {
    case .wifi: "Wi-Fi"
    case .bluetooth: "Bluetooth"
    case .notifications: "Notifications"
    case .sound: "Sound"
    case .focus: "Focus"
    case .general: "General"
    case .appearance: "Appearance"
    case .displays: "Displays"
    case .battery: "Battery"
    case .privacy: "Privacy & Security"
    case .keyboard: "Keyboard"
    }
  }

  var symbolName: String {
    switch self {
    case .wifi: "wifi"
    case .bluetooth: "bluetooth"
    case .notifications: "bell.fill"
    case .sound: "speaker.wave.2"
    case .focus: "moon"
    case .general: "gearshape.fill"
    case .appearance: "paintbrush"
    case .displays: "display"
    case .battery: "battery.100"
    case .privacy: "shield.fill"
    case .keyboard: "keyboard"
    }
  }

  var badgeColor: Color {
    switch self {
    case .wifi: .srgb(red: 0.04, green: 0.48, blue: 0.99)
    case .bluetooth: .srgb(red: 0.04, green: 0.48, blue: 0.99)
    case .notifications: .srgb(red: 0.99, green: 0.24, blue: 0.22)
    case .sound: .srgb(red: 0.94, green: 0.24, blue: 0.45)
    case .focus: .srgb(red: 0.35, green: 0.34, blue: 0.84)
    case .general: .srgb(red: 0.56, green: 0.56, blue: 0.58)
    case .appearance: .srgb(red: 0.20, green: 0.52, blue: 0.98)
    case .displays: .srgb(red: 0.06, green: 0.48, blue: 0.98)
    case .battery: .srgb(red: 0.19, green: 0.78, blue: 0.35)
    case .privacy: .srgb(red: 0.06, green: 0.48, blue: 0.98)
    case .keyboard: .srgb(red: 0.36, green: 0.38, blue: 0.43)
    }
  }

  var usesMultiToneBadge: Bool { self == .appearance }

  var categoryIndex: Int {
    switch self {
    case .wifi, .bluetooth: 0
    case .notifications, .sound, .focus: 1
    case .general, .appearance, .displays, .battery, .privacy, .keyboard: 2
    }
  }
}

/// Visual Appearance theme selector mode.
enum AppearanceMode: String, CaseIterable, Sendable, Hashable {
  case light
  case dark
  case auto

  var title: String {
    switch self {
    case .light: "Light"
    case .dark: "Dark"
    case .auto: "Auto"
    }
  }
}

/// macOS semantic accent color swatch options.
enum AccentSwatch: String, CaseIterable, Sendable, Hashable, Identifiable {
  case blue
  case purple
  case pink
  case red
  case orange
  case yellow
  case green
  case graphite

  var id: String { rawValue }

  var title: String {
    switch self {
    case .blue: "Blue"
    case .purple: "Purple"
    case .pink: "Pink"
    case .red: "Red"
    case .orange: "Orange"
    case .yellow: "Yellow"
    case .green: "Green"
    case .graphite: "Graphite"
    }
  }

  var color: Color {
    switch self {
    case .blue: .srgb(red: 0.04, green: 0.48, blue: 0.99)
    case .purple: .srgb(red: 0.62, green: 0.32, blue: 0.87)
    case .pink: .srgb(red: 0.96, green: 0.30, blue: 0.54)
    case .red: .srgb(red: 0.92, green: 0.25, blue: 0.24)
    case .orange: .srgb(red: 0.96, green: 0.54, blue: 0.14)
    case .yellow: .srgb(red: 0.96, green: 0.76, blue: 0.12)
    case .green: .srgb(red: 0.24, green: 0.74, blue: 0.34)
    case .graphite: .srgb(red: 0.54, green: 0.55, blue: 0.58)
    }
  }
}

/// Drill-down detail routes pushed onto the right-pane `NavigationStack`.
enum SettingsRoute: Hashable, Sendable {
  case aboutMac
  case softwareUpdate

  var title: String {
    switch self {
    case .aboutMac: "About This Mac"
    case .softwareUpdate: "Software Update"
    }
  }
}

/// Reactive `@Observable` state powering `serena-settings`.
@AppActor
@Observable
final class SettingsModel {
  var selectedPane: SettingsPane? = .appearance
  var searchQuery = ""
  var columnVisibility: NavigationSplitViewVisibility = .all
  var navigationPath: [SettingsRoute] = []

  // Appearance & Desktop
  var appearanceMode: AppearanceMode = .light
  var accentSwatch: AccentSwatch = .blue
  var sidebarIconSize = "Medium"
  var scrollBarMode = "When scrolling"
  var defaultBrowser = "Safari"
  var allowWallpaperTinting = true
  var autoHideMenuBar = false
  var reduceMotion = false
  var textSizeScale: Double = 2.0
  var repeatDelay = 3

  // General & Handoff
  var allowHandoff = true
  var airDropPolicy = "Contacts Only"
  var autoInstallUpdates = true

  // Sound
  var alertSound = "Boop"
  var outputDevice = "MacBook Pro Speakers"
  var alertVolume: Double = 0.72
  var playUISoundEffects = true
  var playStartupSound = true
  var playVolumeFeedback = false

  // Displays
  var brightness: Double = 0.82
  var trueTone = true
  var autoBrightness = true
  var refreshRate = "ProMotion (120 Hz)"
  var colorProfile = "Apple XDR Display (P3-1600 nits)"
  var advancedDisplayExpanded = false
  var nightShiftEnabled = false
  var hdrReferenceMode = true

  // Connectivity, Privacy, Battery, & Keyboard
  var wifiEnabled = true
  var bluetoothEnabled = true
  var allowNotifications = true
  var focusScheduled = false
  var lowPowerMode = false
  var fileVaultEnabled = true
  var firewallEnabled = true
  var keyRepeatRate: Double = 0.80

  // Reset modal sheet
  var isResetSheetPresented = false
  var resetConfirmedCount = 0

  var activePane: SettingsPane { selectedPane ?? .appearance }

  var filteredPanes: [SettingsPane] {
    let q = searchQuery.trimmingASCIIWhitespace().lowercased()
    guard !q.isEmpty else { return SettingsPane.allCases }
    return SettingsPane.allCases.filter { $0.title.lowercased().contains(q) }
  }

  func toggleSidebar() {
    columnVisibility = (columnVisibility == .all) ? .detailOnly : .all
  }

  func resetDefaults() {
    appearanceMode = .light
    accentSwatch = .blue
    sidebarIconSize = "Medium"
    scrollBarMode = "When scrolling"
    defaultBrowser = "Safari"
    allowWallpaperTinting = true
    autoHideMenuBar = false
    reduceMotion = false
    textSizeScale = 2.0
    repeatDelay = 3
    allowHandoff = true
    alertVolume = 0.72
    playUISoundEffects = true
    trueTone = true
    brightness = 0.82
    resetConfirmedCount += 1
    isResetSheetPresented = false
  }

  static func preset(for sceneName: String) -> SettingsModel {
    let model = SettingsModel()
    switch sceneName {
    case "appearance-dark":
      model.selectedPane = .appearance
      model.appearanceMode = .dark
    case "sound":
      model.selectedPane = .sound
    case "displays":
      model.selectedPane = .displays
      model.advancedDisplayExpanded = true
    default:
      model.selectedPane = .appearance
      model.appearanceMode = .light
    }
    return model
  }
}
