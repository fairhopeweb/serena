import Observation
import Serena

/// Privacy & Security grouped settings pane.
struct PrivacySettingsPane: View {
  @Bindable var model: SettingsModel

  var body: some View {
    Form {
      Section("Security") {
        Toggle("FileVault disk encryption", isOn: $model.fileVaultEnabled)
          .frame(minHeight: 24)
        Toggle("Application firewall", isOn: $model.firewallEnabled)
          .frame(minHeight: 24)
        LabeledContent("Sandbox Runtime", value: "Strict Memory Safety Enabled")
      }
      Section("Accessibility & Input") {
        LabeledContent("AccessKit Bridge", value: "VoiceOver · AT-SPI · UIA")
        LabeledContent("Hardware GPU", value: "SerenaMetal (Pure Swift)")
      }
    }
    .formStyle(.grouped)
    .id("settings-privacy-pane")
  }
}

/// Secondary grouped pane for connectivity, notifications, focus, battery, and keyboard rows.
struct ConnectivityAndSystemPane: View {
  @Bindable var model: SettingsModel
  let pane: SettingsPane

  var body: some View {
    Form {
      switch pane {
      case .wifi:
        Section("Wi-Fi") {
          Toggle("Wi-Fi", isOn: $model.wifiEnabled)
            .frame(minHeight: 24)
          LabeledContent("Current Network", value: "Vercel-5GHz · Connected")
          LabeledContent("IP Address", value: "10.24.0.42")
        }
      case .bluetooth:
        Section("Bluetooth") {
          Toggle("Bluetooth", isOn: $model.bluetoothEnabled)
            .frame(minHeight: 24)
          LabeledContent("Magic Trackpad", value: "Connected · 88%")
          LabeledContent("AirPods Max", value: "Not Connected")
        }
      case .notifications:
        Section("Notifications") {
          Toggle("Allow notifications when display is sleeping", isOn: $model.allowNotifications)
            .frame(minHeight: 24)
          LabeledContent("Serena Mail", value: "Banners, Sounds, Badges")
        }
      case .focus:
        Section("Focus") {
          Toggle("Share across devices", isOn: $model.focusScheduled)
            .frame(minHeight: 24)
          LabeledContent("Do Not Disturb", value: "Off")
        }
      case .battery:
        Section("Battery Health") {
          Toggle("Low Power Mode", isOn: $model.lowPowerMode)
            .frame(minHeight: 24)
          LabeledContent("Battery Condition", value: "Normal · 100%")
        }
      default:
        Section("Keyboard") {
          Slider(value: $model.keyRepeatRate, in: 0...1, ticks: [0, 0.25, 0.5, 0.75, 1.0]) {
            Text("Key repeat rate")
          }
          Stepper("Delay until repeat", value: $model.repeatDelay, in: 1...6)
        }
      }
    }
    .formStyle(.grouped)
    .id("settings-pane-\(pane.rawValue)")
  }
}

/// Drill-down sub-pane pushed via `NavigationLink(value: SettingsRoute.aboutMac)`.
struct AboutMacSubPane: View {
  @Environment(\.theme) private var theme

  var body: some View {
    Form {
      Section {
        VStack(alignment: .center, spacing: 8) {
          ZStack(alignment: .center) {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
              .fill(theme.palette.surfaceSubtle)
              .frame(width: 56, height: 56)
            Image(systemName: "laptopcomputer", size: 28)
              .foregroundStyle(theme.palette.accent)
          }
          .frame(width: 56, height: 56)
          Text("MacBook Pro")
            .font(.system(size: 18, weight: .bold))
            .foregroundStyle(theme.palette.foreground)
          Text("16-inch · Apple M5 Pro")
            .font(.system(size: 12.5, weight: .regular))
            .foregroundStyle(theme.palette.foregroundMuted)
        }
        .padding(vertical: 8)
        .fillCrossAxis()
      }

      Section("Hardware") {
        LabeledContent("Chip", value: "Apple M5 Pro (18-Core)")
        LabeledContent("Memory", value: "48 GB Unified")
        LabeledContent("macOS", value: "27.2.0")
        LabeledContent("UI Renderer", value: "SerenaMetal · 120 Hz")
      }
    }
    .formStyle(.grouped)
    .navigationTitle("About This Mac")
    .id("settings-about-mac-subpane")
  }
}

/// Drill-down sub-pane pushed via `NavigationLink(value: SettingsRoute.softwareUpdate)`.
struct SoftwareUpdateSubPane: View {
  @Bindable var model: SettingsModel

  var body: some View {
    Form {
      Section("Available Update") {
        LabeledContent("Serena Desktop Runtime", value: "v0.3.0-dev")
        LabeledContent("Swift Toolchain", value: "Swift 6.4.4")
        Toggle("Automatically keep my Mac up to date", isOn: $model.autoInstallUpdates)
          .frame(minHeight: 24)
      }
    }
    .formStyle(.grouped)
    .navigationTitle("Software Update")
    .id("settings-software-update-subpane")
  }
}

/// Modal confirmation `.sheet` resetting all settings to macOS defaults.
struct ResetDefaultsSheetView: View {
  @Bindable var model: SettingsModel
  @Environment(\.theme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(alignment: .center, spacing: 10) {
        SettingsIconBadge(
          symbolName: "exclamationmark.triangle.fill",
          fillColor: theme.palette.warning
        )
        Text("Reset System Settings to Defaults?")
          .font(.system(size: 15, weight: .bold))
          .foregroundStyle(theme.palette.foreground)
      }
      Text(
        "Appearance mode, accent color, sidebar icon size, sound volume, and display preferences "
          + "will revert to their factory defaults."
      )
      .font(.system(size: 13, weight: .regular))
      .foregroundStyle(theme.palette.foregroundMuted)

      HStack(alignment: .center, spacing: 8) {
        Spacer()
        Button("Cancel") {
          model.isResetSheetPresented = false
        }
        .buttonStyle(.bordered)
        .id("settings-reset-cancel")

        Button("Reset Settings", role: .destructive) {
          model.resetDefaults()
        }
        .buttonStyle(.borderedProminent)
        .id("settings-reset-confirm")
      }
    }
    .padding(18)
    .frame(width: 420)
    .id("settings-reset-sheet")
  }
}
