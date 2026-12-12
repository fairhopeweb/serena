import Observation
import SerenaCore
import SerenaRuntime
import SerenaText
import SerenaUI

#if canImport(FoundationEssentials)
  import FoundationEssentials
#else
  import Foundation
#endif

// MARK: - Custom Style Fixtures

internal struct PressedProbeButtonStyle: ButtonStyle, Equatable {
  func makeBody(configuration: ButtonStyleConfiguration) -> some View {
    HStack(spacing: 4) {
      configuration.label
      Text(configuration.isPressed ? "PRESSED" : "IDLE")
      if configuration.role == .destructive {
        Text("DESTRUCTIVE")
      }
    }
    .padding(6)
    .background(configuration.isPressed ? Color.red : Color.blue)
  }
}

internal struct PillProbeToggleStyle: ToggleStyle, Equatable {
  func makeBody(configuration: ToggleStyleConfiguration) -> some View {
    Button(configuration.isOn.wrappedValue ? "CUSTOM_ON" : "CUSTOM_OFF") {
      configuration.isOn.wrappedValue.toggle()
    }
    .id("custom-toggle-btn")
  }
}

internal struct FramedTextFieldStyle: TextFieldStyle, Equatable {
  let frameID: String
  let labelID: String

  init(frameID: String = "custom-tf-frame", labelID: String = "custom-tf-submit-label") {
    self.frameID = frameID
    self.labelID = labelID
  }

  func makeBody(configuration: TextFieldStyleConfiguration) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text("submit:\(configuration.submitLabel)")
        .id(labelID)
      configuration.field
    }
    .padding(4)
    .border(configuration.isFocused ? Color.green : Color.gray, width: 2)
    .id(frameID)
  }
}

internal struct ReversedLabelStyle: LabelStyle, Equatable {
  func makeBody(configuration: LabelStyleConfiguration) -> some View {
    HStack(spacing: 4) {
      configuration.title
      configuration.icon
    }
  }
}

// MARK: - Models & Views

@AppActor
@Observable
internal final class Controls23Model {
  var buttonHits = 0
  var isOn = false
  var username = "Hello"
  var bio = "LineA"
  var secret = ""
  var parentTick = 0
  var submitCount = 0
  var secureSubmitCount = 0
  var customText = "Seed"
  var customSecret = "Pin"
  var customTextChanges: [String] = []
  var customSecretChanges: [String] = []
  var showEphemeralField = true
  var richText: AttributedString = {
    var s = AttributedString("Alpha Beta")
    if let r = s.range(of: "Beta") {
      s[r].foregroundColor = Color.srgb(red: 0.9, green: 0.1, blue: 0.1)
      s[r].fontWeight = .bold
      s[r].italic = true
      s[r].underline = true
      s[r].strikethrough = true
    }
    return s
  }()
  var floatSlider: Float = 0.25
  var doubleSlider: Double = 50.0
  var editingEvents: [Bool] = []
  var int64Step: Int64 = 10
  var floatStep: Float = 1.5
  var customIncCount = 0
  var customDecCount = 0
  var openedURLs: [URL] = []
  var customLinkURLs: [URL] = []
}

internal struct ButtonStylesProbeView: View {
  @Bindable var model: Controls23Model

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Button("Auto") { model.buttonHits += 1 }.id("btn-auto")
      Button("Plain", role: .destructive) { model.buttonHits += 1 }
        .buttonStyle(.plain)
        .id("btn-plain")
      Button("Bordered", role: .destructive) { model.buttonHits += 1 }
        .buttonStyle(.bordered)
        .id("btn-bordered")
      Button("Prominent", role: .destructive) { model.buttonHits += 1 }
        .buttonStyle(.borderedProminent)
        .id("btn-prominent")
      Button("Borderless", role: .cancel) { model.buttonHits += 1 }
        .buttonStyle(.borderless)
        .id("btn-borderless")
      Button("Custom", role: .destructive) { model.buttonHits += 1 }
        .buttonStyle(PressedProbeButtonStyle())
        .id("btn-custom")
      Button("Flex") { model.buttonHits += 1 }
        .buttonSizing(.flexible)
        .id("btn-flex")
      Button("Fit") { model.buttonHits += 1 }
        .buttonSizing(.fitted)
        .id("btn-fit")
    }
    .padding(10)
    .frame(width: 300)
  }
}

internal struct ToggleStylesProbeView: View {
  @Bindable var model: Controls23Model

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Toggle("Switch", isOn: $model.isOn)
        .toggleStyle(.switch)
        .id("tog-switch")
      Toggle("Check", isOn: $model.isOn)
        .toggleStyle(.checkbox)
        .id("tog-checkbox")
      Toggle("Pill", isOn: $model.isOn)
        .toggleStyle(.button)
        .id("tog-button")
      Toggle(isOn: $model.isOn) { Text("Custom") }
        .toggleStyle(PillProbeToggleStyle())
        .id("tog-custom")
    }
    .padding(10)
  }
}

internal struct TextControls23View: View {
  @Bindable var model: Controls23Model

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Tick: \(model.parentTick)").id("tick-text")
      TextField("Username", text: $model.username, prompt: Text("Enter user"))
        .textFieldStyle(.roundedBorder)
        .submitLabel(.search)
        .onSubmit { model.submitCount += 1 }
        .id("tf-rounded")
      TextField("Plain", text: $model.username)
        .textFieldStyle(.plain)
        .id("tf-plain")
      TextField("Custom", text: $model.customText)
        .textFieldStyle(FramedTextFieldStyle())
        .submitLabel(.send)
        .onTextChange { model.customTextChanges.append($0) }
        .padding(6)
        .id("tf-custom")
      SecureField("CustomSecret", text: $model.customSecret)
        .textFieldStyle(
          FramedTextFieldStyle(frameID: "custom-sf-frame", labelID: "custom-sf-submit-label")
        )
        .submitLabel(.done)
        .onTextChange { model.customSecretChanges.append($0) }
        .padding(6)
        .id("sf-custom")
      TextField("Bio", text: $model.bio, axis: .vertical)
        .onSubmit { model.submitCount += 100 }
        .id("tf-vertical")
      SecureField("Password", text: $model.secret, prompt: Text("Secret"))
        .onSubmit { model.secureSubmitCount += 1 }
        .id("sf-submit")
      TextEditor(text: $model.richText)
        .frame(width: 260, height: 80)
        .id("te-attributed")
      if model.showEphemeralField {
        TextField("Ephemeral", text: $model.username)
          .id("tf-ephemeral")
      }
    }
    .padding(10)
  }
}

internal struct SliderStepperLinkLabelView: View {
  @Bindable var model: Controls23Model
  let live: Live<Float>

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Slider(
        value: $model.doubleSlider,
        in: 0...100,
        step: 10,
        ticks: [0, 25, 50, 75, 100],
        liveProgress: live,
        onEditingChanged: { model.editingEvents.append($0) }
      ) {
        Text("Volume")
      } minimumValueLabel: {
        Text("0")
      } maximumValueLabel: {
        Text("100")
      }
      .frame(width: 240)
      .id("tick-slider")

      Slider(value: $model.floatSlider, in: 0...1, step: 0.25)
        .frame(width: 160)
        .id("float-slider")

      Stepper("Count64", value: $model.int64Step, in: 8...12, step: 2)
        .id("step-i64")
      Stepper("GainF", value: $model.floatStep, in: 0.0...3.0, step: 0.5)
        .id("step-f32")
      Stepper(
        "Closure",
        onIncrement: { model.customIncCount += 1 },
        onDecrement: nil
      )
      .id("step-closure")

      Label("Settings", systemImage: "gear")
        .labelStyle(.titleAndIcon)
        .id("lbl-both")
      Label("Files", systemImage: "folder.fill")
        .labelStyle(.iconOnly)
        .id("lbl-icon")
      Label("Docs", systemImage: "doc")
        .labelStyle(.titleOnly)
        .id("lbl-title")
      Label {
        Text("RevTitle")
      } icon: {
        Text("RevIcon")
      }
      .labelStyle(ReversedLabelStyle())
      .id("lbl-custom")

      Link("Serena", destination: testURL("https://serena.dev/p23"))
        .id("link-env")
      Link(destination: testURL("https://serena.dev/custom")) {
        Label("CustomLink", systemImage: "star")
      }
      .id("link-label")
      Link("Override", destination: testURL("https://serena.dev/override")) { url in
        model.customLinkURLs.append(url)
      }
      .id("link-override")
      Link("BadURL", destination: testURL("javascript:alert(1)"))
        .id("link-xss")
      Link("BadFile", destination: testURL("file:///etc/passwd"))
        .id("link-file")
    }
    .padding(10)
    .environment(\.openURL, OpenURLAction { url in model.openedURLs.append(url) })
  }

  private func testURL(_ raw: String) -> URL {
    guard let url = URL(string: raw) else {
      preconditionFailure("Invalid fixture URL: \(raw)")
    }
    return url
  }
}
