import Serena
import SerenaAppTooling
import SerenaCode
import SerenaMarkdown
import SerenaMermaid
import SerenaWebView

@main
struct ReferenceApp: ToolingApp {
  static let executableName = "serena-hub-reference"
  static let abstract = "Work with a local conversation, a document and a code review."

  private let workspace = WorkspaceState()

  var body: some Scene {
    Window("Workspace", id: "workspace", width: 1440, height: 900) {
      Workspace(
        model: workspace,
        conversation: Conversation(workspace: workspace),
        review: PortableReview(), console: ReportPreview())
    }
    .behindWindowMaterial(.hudWindow)
    .keepAliveWhenAllWindowsClosed()
    .workspaceCommands(workspace)
    workspace.quick.scene(owner: "workspace", in: workspace)
    Settings {
      WorkspaceSettings(model: workspace)
    }
  }
}

struct PortableReview: View {
  @State private var split = true
  @Environment(\.theme) private var theme
  private let patch: [DiffLine] = [
    .init(
      id: "fn", kind: .context, oldLineNumber: 1, newLineNumber: 1,
      text: "func label(_ count: Int) -> String {"),
    .init(id: "plural", kind: .removed, oldLineNumber: 2, text: #"  "\(count) runs""#),
    .init(
      id: "count", kind: .added, newLineNumber: 2,
      text: #"  count == 1 ? "1 run" : "\(count) runs""#),
    .init(id: "end", kind: .context, oldLineNumber: 3, newLineNumber: 3, text: "}"),
  ]

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        Text("Activity report").font(ReferenceFonts.shared.font(22, weight: 630))
          .accessibilityRole(.heading)
        MarkdownView(
          "Show **1 run** for a single result. Keep the plural for zero and for grouped runs.",
          keyPrefix: "report")
        HStack {
          Text("Report.swift").font(ReferenceFonts.shared.font(13, code: true))
          Spacer()
          Toggle("Side by side", isOn: $split)
        }
        .fillCrossAxis()
        SplitDiffView(
          lines: patch, language: .swift, mode: split ? .split : .unified,
          keyPrefix: "report-diff"
        )
        .fillCrossAxis()
        .border(theme.palette.border, width: 1)
        .cornerRadius(8)
        Text("Build and test").font(ReferenceFonts.shared.font(14, weight: 620))
        MermaidDiagramView(
          """
          flowchart LR
            A[Activity] --> B[Group by hour]
            B --> C[Format label]
            C --> D[Test]
          """, maxWidth: 540)
      }
      .padding(top: 64, leading: 24, bottom: 24, trailing: 24)
      .fillCrossAxis()
    }
    .frame(width: .percent(1), height: .percent(1))
    .background(theme.palette.surface)
  }
}

struct ReportPreview: View {
  @State private var browser = false

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Toggle("Browser preview", isOn: $browser)
      if browser {
        WebView(
          html: """
            <!doctype html><meta charset="utf-8"><title>Activity</title>
            <style>body {font: 15px system-ui; padding: 16px; color-scheme: light dark}</style>
            <h2>Activity</h2><p>08h · 2 runs</p><p>09h · 1 run</p><p>10h · 4 runs</p>
            """
        )
        .frame(width: .percent(1), height: .percent(1))
      } else {
        CodeView(
          """
          import Testing

          @Test func activityCounts() {
            #expect(label(0) == "0 runs")
            #expect(label(1) == "1 run")
            #expect(label(4) == "4 runs")
          }
          """, language: .swift, showLineNumbers: true, fontSize: 13, lineHeight: 20)
      }
    }
    .padding(20)
    .fillCrossAxis()
  }
}
