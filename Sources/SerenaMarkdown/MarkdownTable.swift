internal import SerenaCore
private import SerenaLayout
internal import SerenaRuntime
internal import SerenaUI

extension MarkdownRenderer {
  private static let tableMeasurer = TextMeasurer()

  /// Measure the same styled text used by the grid, including font scale and pill insets.
  /// The natural measure supplies a fractional track weight. A narrow wrap probe finds the
  /// minimum usable width, including any unbreakable code or attachments wider than the probe.
  private struct Column {
    var minimum: Float = 0
    var preferred: Float = 0

    @AppActor
    mutating func include(_ text: Text, style: TextStyle, scale: Float, padding: Float) {
      var scaled = style
      scaled.fontSize *= scale
      var spans = text.spans
      if scale != 1 {
        for index in spans.indices { spans[index].fontSize? *= scale }
      }
      let natural = tableMeasurer.measure(text.content, spans: spans, style: scaled).width
      let probe = scaled.fontSize * 4
      let narrow =
        natural <= probe
        ? natural
        : max(
          probe,
          tableMeasurer.measure(
            text.content, spans: spans, style: scaled, maxWidth: probe
          ).width)
      minimum = max(minimum, narrow.rounded(.up) + padding)
      preferred = max(preferred, natural.rounded(.up) + padding)
    }

    var track: GridTrack {
      .minmax(min: .points(minimum), max: .fr(max(preferred, 1)))
    }
  }

  func table(
    header: [[MarkdownInline]], alignments: [MarkdownTableAlignment], rows: [[[MarkdownInline]]],
    key: String
  ) -> StyledView {
    guard !header.isEmpty else { return EmptyView().id(key) }
    let padding = theme.spacing.sm
    let border: Float = 0.5
    let insets = 2 * (padding + border)
    var columns = Array(repeating: Column(), count: header.count)
    var cells: [Text] = []
    for (row, values) in ([header] + rows).enumerated() {
      for col in header.indices {
        var style = theme.typography.body
        if row == 0 { style.weight = .semiBold }
        if alignments.indices.contains(col) {
          switch alignments[col] {
          case .leading: style.alignment = .leading
          case .center: style.alignment = .center
          case .trailing: style.alignment = .trailing
          }
        }
        let value = values.indices.contains(col) ? values[col] : []
        let text = inlineText(value, style: style, table: true)
        columns[col].include(text, style: style, scale: textScale, padding: insets)
        cells.append(text)
      }
    }
    let minimumWidth = columns.reduce(Float.zero) { $0 + $1.minimum }
    // Grid's fractional track solver freezes columns at their minima before redistributing
    // spare width. Only a sum of minima wider than the viewport creates a horizontal range.
    return ScrollView(.horizontal) {
      GridView(columns: columns.map(\.track)) {
        ForEach(0..<cells.count, id: \.self) { index in
          cells[index]
            .padding(horizontal: padding, vertical: theme.spacing.xs)
            .background(index < header.count ? theme.palette.surfaceSubtle : .clear)
            .border(theme.palette.border, width: border)
            .id("\(key).\(index / header.count).\(index % header.count)")
        }
      }
      .frame(width: .percent(1), minWidth: .points(minimumWidth))
      .id("\(key).grid")
    }
    .id(key)
  }
}
