# Layout and styling

Compose responsive desktop interfaces with Serena's pure-Swift Flexbox, CSS Grid, 2D ``Grid``, custom ``Layout``, ``ViewThatFits``, semantic ``Theme`` tokens, and live layout diagnostics.

## Flexbox and CSS Grid containers

Serena's `LayoutStore` evaluates Flexbox, CSS Grid, Block, and Absolute positioning directly in pure Swift without external C layout engines:

- **Stacks**: Use ``HStack`` for a row, ``VStack`` for a column, and ``ZStack`` for overlapping views. In a row or column, `alignment:` aligns children across the stack, while `contentAlignment:` positions the group along the stack. For example, `HStack(spacing: 8, contentAlignment: .trailing)` keeps 8 points between children and places the group at the trailing edge. `HStack(minimumSpacing: 8)` divides extra space equally between gaps instead.
- **Child alignment**: Override one child's alignment with `.stackAlignment(vertical: .top)` in a row or `.stackAlignment(horizontal: .leading)` in a column. Use `.fillCrossAxis()` to fill the row's height or the column's width.
- **CSS ``GridView``**: Defines explicit CSS track templates (fixed lengths, fractional `fr` tracks, and gaps) paired with `.gridSpan(columns:rows:)` on child items.

```swift
HStack(alignment: .center, spacing: theme.spacing.md) {
  VStack(alignment: .leading, spacing: theme.spacing.xs) {
    Text("Build pipeline")
      .font(theme.typography.headline)
    Text("macOS Metal + Linux Vulkan")
      .font(theme.typography.caption)
      .foregroundStyle(.secondary)
  }
  .flexGrow(1)

  Button("Run") { startBuild() }
    .buttonStyle(.borderedProminent)
    .id("run-build-button")
}
.padding(theme.spacing.md)
.background(theme.palette.surface)
.cornerRadius(theme.radii.md)
```

## Declarative 2D Grid and GridRow

Use ``Grid`` and ``GridRow`` when columns must align automatically across rows without specifying fixed column widths:

```swift
Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
  GridRow {
    Text("Backend").font(theme.typography.caption).foregroundStyle(.secondary)
    Text("Parity").font(theme.typography.caption).foregroundStyle(.secondary)
  }
  Divider()
  GridRow {
    Text("SerenaMetal")
    Text("maxChannelDelta <= 1")
      .gridColumnAlignment(.trailing)
  }
  GridRow {
    Text("Target: Metal and Vulkan")
      .gridCellColumns(2)
      .foregroundStyle(.secondary)
  }
}
```

Non-``GridRow`` children such as `Divider` span the full grid width automatically. Use `.gridCellUnsizedAxes(_:)` to keep decorative backgrounds from inflating column tracks.

## Responsive switching with ViewThatFits

``ViewThatFits`` measures each candidate child in declaration order against the proposed bounds along the chosen `Axis.Set` and renders the first candidate that fits (falling back to the last candidate if none fits):

```swift
ViewThatFits(in: .horizontal) {
  HStack(spacing: 12) {
    toolbarButtons
  }
  VStack(alignment: .leading, spacing: 8) {
    toolbarButtons
  }
}
```

## Custom Layout protocol and AnyLayout

Implement ``Layout`` when you need custom geometric placement such as radial menus, flow-wrapping tag clouds, or masonry columns:

```swift
import Serena

struct FlowRowLayout: Layout {
  var spacing: Float = 8

  @AppActor
  func sizeThatFits(
    proposal: ProposedViewSize,
    subviews: LayoutSubviews,
    cache: inout ()
  ) -> SIMD2<Float> {
    let maxWidth = proposal.width ?? .infinity
    var lineWidth: Float = 0
    var lineHeight: Float = 0
    var totalWidth: Float = 0
    var totalHeight: Float = 0

    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
      if lineWidth > 0 && lineWidth + spacing + size.x > maxWidth {
        totalWidth = max(totalWidth, lineWidth)
        totalHeight += lineHeight + spacing
        lineWidth = size.x
        lineHeight = size.y
      } else {
        lineWidth = lineWidth > 0 ? lineWidth + spacing + size.x : size.x
        lineHeight = max(lineHeight, size.y)
      }
    }
    totalWidth = max(totalWidth, lineWidth)
    totalHeight += lineHeight
    return SIMD2(totalWidth, totalHeight)
  }

  @AppActor
  func placeSubviews(
    in bounds: LayoutRect,
    proposal: ProposedViewSize,
    subviews: LayoutSubviews,
    cache: inout ()
  ) {
    var x = bounds.x
    var y = bounds.y
    var lineHeight: Float = 0

    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
      if x > bounds.x && x + size.x > bounds.x + bounds.width {
        x = bounds.x
        y += lineHeight + spacing
        lineHeight = 0
      }
      subview.place(
        at: SIMD2(x, y),
        proposal: ProposedViewSize(width: size.x, height: size.y)
      )
      x += size.x + spacing
      lineHeight = max(lineHeight, size.y)
    }
  }
}
```

Use ``AnyLayout`` (`VStackLayout`, `HStackLayout`, `ZStackLayout`, or custom ``Layout`` types) to transition container geometry dynamically while preserving child view identity.

## Build a layer from child geometry

Use `.backgroundPreferenceValue` to draw behind a group of measured children, or
`.overlayPreferenceValue` to draw above them. For a background connecting several
chat bubbles, give the parent a named coordinate space. Each child can report its
`GeometryReader` frame in that space through a `PreferenceKey`. Reduce the frames
in paint order, then build the connecting shape in the background closure.

Layers take the bounds of the content they decorate. Their size does not expand the
parent. Geometry-dependent builders can run during measurement and final layout,
so put side effects in lifecycle callbacks.

## Semantic Theme and live tokens.json overrides

Read active design tokens from `@Environment(\.theme)` (``Theme``) so views adapt automatically to light and dark modes (`theme.palette`, `theme.typography`, `theme.spacing`, `theme.radii`, `theme.elevation`).

Apply `.preferredTheme(.dark)` to a view to set the theme and color scheme for its subtree.
Use `.environment(\.colorScheme, .dark)` to override only the color scheme and keep the
current theme tokens. To set a scene's initial color scheme, apply `.preferredColorScheme(.dark)`
to the scene.

During development, pass `--tokens tokens.json` to `serena dev` (or `--hot-tokens tokens.json`
to any ``/SerenaAppTooling/ToolingApp``) to patch tokens live via
``/SerenaAppTooling/TokenPatchLoader`` without restarting:

```json
{
  "colorScheme": "dark",
  "palette": {
    "accent": "#38bdf8",
    "surface": "#111827"
  },
  "radii": {
    "md": 10
  },
  "spacing": {
    "md": 14
  }
}
```

## Debugging sizing with layout.explain

`LayoutStore` computes `LayoutExplanation` records lazily on demand with zero steady-frame overhead. Inspect why a view received specific dimensions in three ways:

- **In `Swift Testing`**: Call `try await session.explainLayout(key: "run-build-button")` on ``/SerenaTesting/HeadlessSession``.
- **Over MCP**: Call `serena_layout_explain` with `{"key": "run-build-button"}` and pair with `serena_layout_overlay` to visualize bounding boxes and `.id(...)` labels.
- **Over JSON-RPC**: Invoke `layout.explain` against `InspectorServer` to inspect `display`, `availableWidth`, `availableHeight`, `intrinsicSize`, `clampedByMinMax`, `flexDelta`, `finalRect`, and `reason`.

## See also

- <doc:PrimitivesAndLists>
- <doc:AgentInspectionAndMCP>
- <doc:TestingAndVerification>
