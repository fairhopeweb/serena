# Primitives, lists, and SerenaKit

Build declarative interfaces with Serena's `@ViewBuilder` DSL, reactive bindings, analytic shapes, 120 Hz scroll surfaces, 1,000,000-row variable-height lists, and `SerenaKit` components.

## Declarative DSL and flat StylePatch lowering

Views conform to `View` (or `PrimitiveView` for built-in leaves) and compose children with `@ViewBuilder` (`TupleView`, `OptionalView`, `ConditionalView`, `ArrayView`, `ForEach`, `EmptyView`). View modifiers write into a single 8-byte Copy-on-Write `StylePatch` rather than wrapping deeply nested generic modifier types, keeping lowering flat and compile times predictable.

Core modifier families include:

- **Layout**: `.frame(...)`, `.padding(...)`, `.margin(...)`, `.flexGrow(_:)`, `.flexShrink(_:)`, `.alignSelf(_:)`, `.position(...)`, `.aspectRatio(_:)`, `.gridSpan(columns:rows:)`, `.fixedSize(...)`, `.layoutPriority(_:)`, `.safeAreaPadding(...)`.
- **Visuals and layers**: `.background(_:)`, `.foregroundStyle(_:)`, `.gradient(_:)`, `.cornerRadius(_:)`, `.cornerRadii(_:)`, `.squircleRadius(_:)`, `.border(_:width:)`, `.shadow(color:radius:x:y:)`, `.elevation(_:)`, `.backdropBlur(_:)`, `.blur(radius:)`, `.opacity(_:)`, `.offset(x:y:)`, `.clipToBounds(_:)`, `.clipFade(...)`, `.layerIsolation(_:)`, `.zIndex(_:)`.
- **Motion and live bindings**: `.motion(_:)`, `.transition(_:)`, `.liveOffset(_:)`, `.liveColor(_:)`, `.liveOpacity(_:)`.
- **Semantics and events**: `.id(_:)`, `.accessibilityLabel(_:)`, `.accessibilityValue(_:)`, `.accessibilityHint(_:)`, `.accessibilityAddTraits(_:)`, `.accessibilityHidden(_:)`, `.allowsHitTesting(_:)`, `.contentShape(_:)`, `.disabled(_:)`, `.focusable(_:)`, `.modal(_:)`, `.hidden()`, `.liveRegion(_:)`, `.onTapGesture(count:perform:)`, `.onPress(_:)`, `.onHover(_:)`, `.onPointerEvent(_:)`, `.onKeyDown(_:)`.

Wrap expensive subtrees in `ObservedSubtree` to scope SE-0506 `Observation` tracking per branch so mutations outside a subtree skip lowering and reuse cached `LoweredNode` outputs.

## State, bindings, environment, focus, and lifecycle

Serena pairs cross-platform `Observation` (`@Observable`) with SwiftUI-compatible reactive wrappers isolated to `@AppActor`:

- **`Binding<Value>` and `@Bindable`**: `Binding` supports `@dynamicMemberLookup` key-path projection (`$binding.childField`) and `Binding.constant(_:)`. `@Bindable` projects any `ReferenceWritableKeyPath` on an `@AppActor @Observable` class into two-way `Binding` values via `$model.property`.
- **`EnvironmentValues` and `@Environment`**: Read active `theme`, `colorScheme`, `isEnabled`, `reducedMotion`, `controlSize`, `viewportSize`, `safeAreaInsets`, or custom `EnvironmentKey` values with `@Environment(\.keyPath)`. Override subtree values with `.environment(\.keyPath, value)` or `.preferredTheme(_:)`.
- **`@FocusState`**: Bind a `Bool` or optional `Hashable & Sendable` focus field directly to `SerenaAppHost`'s `FocusStateMachine` using `.focused(_:)` or `.focused(_:equals:)`.
- **Lifecycle modifiers**: Attach `.onAppear(_:)`, `.onDisappear(_:)`, `.task(priority:_:)`, and `.task(id:priority:_:)` to any view. Structured tasks start on mount, cancel and restart automatically when `id` changes, and cancel cleanly on unmount or host teardown.

```swift
import Observation
import Serena

@AppActor
@Observable
final class SearchModel {
  var query = ""
  var results: [String] = []
}

struct SearchBar: View {
  enum Field: Hashable, Sendable { case query }

  @Environment(\.theme) var theme
  @Bindable var model: SearchModel
  @FocusState var focusedField: Field?

  var body: some View {
    HStack(spacing: theme.spacing.sm) {
      TextField("Search symbols...", text: $model.query)
        .focused($focusedField, equals: .query)
        .id("search-input")
      Button("Clear") {
        model.query = ""
        focusedField = .query
      }
    }
    .onAppear { focusedField = .query }
    .task(id: model.query) {
      model.results = model.query.isEmpty ? [] : ["Match: \(model.query)"]
    }
  }
}
```

## Layout containers and layering

Arrange views with `Box`, `VStack`, `HStack`, `ZStack`, `GridView`, `Spacer`, and `Divider`. Additional structural primitives handle grouping, measurement, and layered composition:

- **`Group`**: Groups children transparently without emitting an extra layout container node.
- **`GeometryReader` and `.onGeometryChange`**: Supplies the node's committed geometry through `GeometryProxy` (`size`, `safeAreaInsets`, and `frame(in: CoordinateSpace)`) and schedules a follow-up commit whenever measured bounds change.
- **`.background(alignment:content:)` and `.overlay(alignment:content:)`**: Attach behind-content or above-content layers aligned with `Alignment` (`topLeading`, `center`, `bottomTrailing`, and related edges).

## Interactive controls

`SerenaUI` provides keyboard-accessible, theme-aware controls wired to `SemanticTree` actions and `FocusStateMachine`:

| Control | Capabilities |
| --- | --- |
| `Button` | Push button with pointer press, focus ring, disabled styling, and semantic `.press` action |
| `Toggle` | Spring-animated binary switch with `.switchControl` role |
| `TextField` | Single-line input backed by `TextFieldController` and `SerenaEdit` (selection, clipboard, IME, undo/redo) |
| `TextEditor` | Multi-line editing surface backed by `SerenaEdit` multi-caret buffer, line wrapping, and selection |
| `SecureField` | Masked single-line password input backed by `TextFieldController` |
| `Slider` | Continuous or stepped horizontal slider (`Double` or `Float` `Binding`) with optional lock-free `Live<Float>` output |
| `Checkbox` | Toggleable checkbox with checked/unchecked semantic states |
| `RadioGroup` | Mutually exclusive `RadioOption` selection group with vertical or horizontal `ControlAxis` |
| `Picker` | Single-value selection control supporting `PickerStyle` variants |
| `Stepper` | Bounded increment/decrement numeric stepper with keyboard and semantic adjust actions |
| `Link` | Focusable hyperlink control invoking a URL handler on press |
| `Label` | Leading icon view paired with a styled text label (`LabelBadgeView` badge support) |
| `ProgressView` | Determinate or indeterminate linear progress indicator |

Pair controls with `Text` (including rich `Text(spans:)` and `Text + Text` `StyledTextRun` composition) and GPU-textured `Image` (PNG, JPEG, WebP, or SVG with `.contentMode(_:)`, `.tinted(_:)`, and `.nearestSampling(_:)`).

## Analytic shapes, Path, and immediate-mode Canvas

`InsettableShape` primitives compile directly to GPU SDF geometry with `.fill(_:)`, `.stroke(_:lineWidth:)`, and `.strokeBorder(_:lineWidth:)`: `Rectangle`, `RoundedRectangle(cornerRadius:style:)` (supporting `.circular` and Apple `.continuous` squircle curvature), `Circle`, `Capsule`, `Ellipse`, `ConcentricRectangle`, and Bézier `Path`.

For dense charts, waveforms, or telemetry diagrams, `Canvas` is sized via `.frame(...)` and invokes a draw closure with `GraphicsContext` (`fill(_:with:)`, `stroke(_:with:lineWidth:)`, `draw(_:at:anchor:)`, `draw(_:in:)`, and direct primitive helpers) lowering every primitive onto a single retained node with zero child layout nodes:

```swift
Canvas { ctx, size in
  ctx.fillRect(.zero, size: size, color: theme.palette.surfaceSubtle, cornerRadius: 8)
  ctx.strokeLine(
    from: SIMD2(12, size.y - 16),
    to: SIMD2(size.x - 12, 16),
    width: 2,
    color: theme.palette.accent
  )
  ctx.fillCircle(center: SIMD2(size.x - 12, 16), radius: 4, color: theme.palette.accent)
}
.frame(width: 240, height: 80)
```

## ScrollView and sticky sections

`ScrollView(_ axes: Axis.Set = .vertical, showsIndicators: Bool = true)` runs inertial scroll physics on `@RenderActor` at 120 Hz and exposes declarative controls on `@AppActor`:

- **Value-type `ScrollPosition`**: `Sendable`, `Equatable`, `Hashable` scroll state bound via `.scrollPosition($position)` (`Binding<ScrollPosition>`), supporting `scrollTo(id:anchor:)`, `scrollTo(edge:)`, `scrollTo(x:)`, `scrollTo(y:)`, `scrollTo(point:)`, `viewID(type:)`, and bidirectional user-scroll writeback (`isPositionedByUser`).
- **`ScrollViewReader`**: Passes a `ScrollViewProxy` into its closure for programmatic `proxy.scrollTo(id, anchor:animated:)` jumps.
- **Indicators, snapping, axis locking, edge fades, and geometry**: Configure `.scrollIndicators(_:)` (`ScrollIndicatorVisibility`), `.scrollTargetBehavior(_:)` (`ScrollTargetBehavior`: `.free`, `.viewAligned`, `.paging` resolved by `ScrollSnapPlanner`), `.scrollGestureAxisLock(_:)` (`Axis.Set`), `.scrollEdgeEffectStyle(_:for:)` (`ScrollEdgeEffectStyle`: `.automatic`, `.soft`, `.hard`, `.none` lowered directly onto GPU `clipFade`), and `.onScrollGeometryChange(for:of:action:)`.
- **Sticky `Section` headers**: Wrap grouped content in `Section` inside a vertical `ScrollView`, declarative `List`, or `LazyVStack(pinnedViews: [.sectionHeaders])` to attach GPU-pinned sticky headers (`StickyPinSpec` and `.zIndex(10)`) resolved in `Double`-precision virtual coordinates by `StickySectionMath`.

## Declarative and million-row variable-height List, lazy stacks, and grids

`List`, `LazyVStack`, `LazyHStack`, `LazyVGrid`, and `LazyHGrid` support both SwiftUI-aligned declarative `@ViewBuilder` composition (`Section`, `ForEach`, static rows, `PinnedScrollableViews`, and `GridItem` tracks) and high-scale `O(1)` realized-node virtualization backed by `SerenaLayout.VariableHeightIndex` and `ListController`:

- **Declarative `@ViewBuilder` composition**: Compose `List { Section("A") { ... }; ForEach(...) }`, `List(selection: $selected) { ... }`, `LazyVStack(alignment:spacing:pinnedViews:)`, `LazyHStack(alignment:spacing:pinnedViews:)`, `LazyVGrid(columns: [GridItem], ...)`, and `LazyHGrid(rows: [GridItem], ...)` with `.fixed`, `.flexible`, and `.adaptive` `GridItem` tracks.
- **Fenwick-tree `VariableHeightIndex`**: Stores row heights in `Double`-precision virtual coordinates using a `UniqueArray<Double>` Binary Indexed Tree. When all rows match `estimatedRowHeight`, initialization allocates zero Fenwick storage and runs offset queries in `O(1)`. Once measured heights diverge, height updates, prefix-sum offsets (`offset(of:)`), and offset-to-row binary lifting (`rowIndex(atOffset:)`) run in `O(log N)`.
- **Anchor-locked height measurement**: Calling `ListController.reportMeasuredHeight(at:height:anchorIndex:)` adjusts `scrollOffset` atomically whenever rows above the visible anchor change height, preventing scroll jumps.
- **Zero intra-window commits and 120 Hz scroll sync**: `ListController.needsWindowCommit(forScrollOffset:)` avoids view lowering while scrolling stays within the materialized overscan window, while indexed `List(count:controller:...)` synchronizes live 120 Hz `ScrollPhysics` coasting, overscroll bounce, and row-window updates seamlessly.
- **Sections, selection, and grids**: Indexed `List` supports sticky `ListSectionDescriptor` headers, `ScrollViewReader` jumps, `.scrollPosition($position)`, and keyboard/pointer selection. Indexed `LazyVGrid` and `LazyHGrid` arrange virtualized cells across `[GridItem]` column and row tracks in `O(1)` realized nodes.

```swift
List(
  count: 1_000_000,
  controller: model.listController,
  sections: model.sections,
  estimatedRowHeight: 36.0,
  spacing: 4.0,
  sectionHeader: { descriptor in
    Text(descriptor.id)
      .font(theme.typography.caption)
      .padding(horizontal: 10, vertical: 4)
      .background(theme.palette.surfaceElevated)
  }
) { index in
  HStack(spacing: 8) {
    Text("#\(index)")
      .font(theme.typography.code)
      .foregroundStyle(.secondary)
    Text("Row \(index)")
      .foregroundStyle(.primary)
  }
  .padding(horizontal: 10, vertical: 6)
}
```

## SerenaKit components

`SerenaKit` builds a brand-free desktop component suite on top of `SerenaUI` and semantic `Theme` tokens:

- **Overlays and menus**: `AnchorGeometry` and `AnchorPlacement`, `Popover`, `Tooltip`, `DropdownMenu`, `ContextMenu`, `ModalDialog`, and `ToastStack` (`ToastItem`, `ToastSeverity`, `ToastPosition`).
- **Navigation and chrome**: `Tabs` (`TabItem`), `SplitPane` (`SplitOrientation`, `SplitPaneDragController`), `Accordion` (`AccordionItem`), `Scrollbar`, `ScrollFade`, `Badge` (`BadgeVariant`), `ProgressBar`, and `Card`.
- **Data and developer views**: `VirtualizedTable` (`VirtualizedTableColumn`, `TableSort`, `SortDirection`), `TreeView` (`TreeNode`, `FlattenedTreeRow`), `CodeTokenizer` (`CodeLanguage`, `SyntaxPalette`), `CodeView`, `SplitDiffView` (`DiffMode`, `DiffLine`, `SplitDiffRow`), streaming `MarkdownView` (`MarkdownParser`), and crisp SVG `IconGlyphView` (`BuiltInIcon`).
