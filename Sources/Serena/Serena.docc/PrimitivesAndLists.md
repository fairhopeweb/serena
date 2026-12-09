# Primitives, lists, and SerenaKit

Build declarative interfaces with Serena's SwiftUI-aligned `@ViewBuilder` DSL, order-preserving `StylePatch` barriers, reactive bindings, navigation and auto-anchored presentations, GPU materials, gestures, advanced layout primitives, 1,000,000-row variable-height lists, and `SerenaKit` developer components.

## Declarative DSL, value types, and order-preserving StylePatch barriers

Views conform to `View` (or `PrimitiveView` for built-in leaves) and compose children with `@ViewBuilder` (`TupleView`, `OptionalView`, `ConditionalView`, `ArrayView`, `ForEach`, `EmptyView`, `AnyView`) and reusable `ViewModifier` types via `.modifier(_:)`.

View modifiers write into a flat 8-byte Copy-on-Write `StylePatch` rather than wrapping deeply nested generic modifier types, keeping compile times predictable while automatically emitting order-preserving layer barriers whenever modifier order matters (for example, `.padding().background(.regularMaterial).padding().border(...)`).

Core value types and modifier families include:

- **Alignment, geometry, and style values**: `HorizontalAlignment`, `VerticalAlignment`, `Alignment`, `UnitPoint`, `Axis.Set`, `Edge.Set`, RTL-aware `EdgeInsets`, `CoordinateSpace`, `Color` (16-byte `BitwiseCopyable` `View & ShapeStyle`), semantic `ShapeStyle` tokens (`.primary`, `.secondary`, `.tertiary`, `.tint`, `.background`), and `LinearGradient` / `RadialGradient` / `AngularGradient`.
- **Layout**: `.frame(width:height:alignment:)`, `.frame(minWidth:idealWidth:maxWidth:minHeight:idealHeight:maxHeight:alignment:)`, `.padding(...)`, `.margin(...)`, `.flexGrow(_:)`, `.flexShrink(_:)`, `.alignSelf(_:)`, `.position(...)`, `.aspectRatio(_:contentMode:)`, `.gridSpan(columns:rows:)`, `.fixedSize(...)`, `.layoutPriority(_:)`, `.safeAreaPadding(...)`.
- **Visuals, transforms, clips, and glass**: `.background(_:)`, `.foregroundStyle(_:)`, `.tint(_:)`, `.cornerRadius(_:)`, `.cornerRadii(_:)`, `.squircleRadius(_:)`, `.border(_:width:)`, `.shadow(color:radius:x:y:)`, `.elevation(_:)`, `.scaleEffect(_:anchor:)`, `.rotationEffect(_:anchor:)`, `.clipShape(_:style:)`, `.mask(alignment:_:)`, `.clipToBounds(_:)`, `.clipFade(...)`, `.backdropBlur(_:)`, `.blur(radius:)`, `.opacity(_:)`, `.offset(x:y:)`, `Material` (`.ultraThinMaterial`, `.regularMaterial`, `.thickMaterial`), `.glassEffect(_:in:)`, `GlassEffectContainer`, `.layerIsolation(_:)`, `.zIndex(_:)`.
- **Motion, animations, and live bindings**: `withAnimation(_:_:)`, `.animation(_:value:)`, `.transition(_:)` with composable `AnyTransition` (`.opacity`, `.scale`, `.slide`, `.move(edge:)`, `.combined(with:)`), `.contentTransition(.numericText())`, `@Namespace` + `.matchedGeometryEffect(id:in:)`, `.motion(_:)`, `.liveOffset(_:)`, `.liveColor(_:)`, `.liveOpacity(_:)`.
- **Gestures, interactions, and semantics**: Composable `Gesture` protocol (`TapGesture`, `LongPressGesture`, `DragGesture`, `MagnifyGesture`, `RotateGesture`) via `.gesture(_:)`, `.simultaneousGesture(_:)`, `.highPriorityGesture(_:)`, `.onTapGesture(count:perform:)`, `.keyboardShortcut(_:modifiers:)`, `.draggable` / `.dropDestination`, `.reorderContainer` / `.reorderable`, `.swipeActionsContainer` / `.swipeActions`, `.id(_:)`, `.accessibilityLabel(_:)`, `.accessibilityValue(_:)`, `.accessibilityHint(_:)`, `.accessibilityAddTraits(_:)`, `.accessibilityHidden(_:)`, `.allowsHitTesting(_:)`, `.contentShape(_:)`, `.disabled(_:)`, `.focusable(_:)`, `.hidden()`, `.liveRegion(_:)`, `.onPress(_:)`, `.onHover(_:)`, `.onPointerEvent(_:)`, `.onKeyDown(_:)`.

Wrap expensive subtrees in `ObservedSubtree` to scope SE-0506 `Observation` tracking per branch so mutations outside a subtree skip lowering and reuse cached `LoweredNode` outputs.

## State, bindings, environment, preferences, focus, and lifecycle

Serena pairs cross-platform `Observation` (`@Observable`) with macro-free reactive wrappers isolated to `@AppActor`:

- **Lazy `@State`**: `@State` stores view-local state keyed by `StructuralPath` using `@autoclosure` lazy initialization so reference models and initializers execute once per mounted view identity and persist across parent rebuilds.
- **`Binding<Value>` and `@Bindable`**: `Binding` supports `@dynamicMemberLookup` key-path projection (`$binding.childField`) and `Binding.constant(_:)`. `@Bindable` projects any `ReferenceWritableKeyPath` on an `@AppActor @Observable` class into two-way `Binding` values via `$model.property`.
- **`EnvironmentValues` and `@Environment`**: Read key-path environment values (`theme`, `colorScheme`, `isEnabled`, `reducedMotion`, `controlSize`, `viewportSize`, `safeAreaInsets`, `dismiss`, `openURL`, `asyncImageLoader`, `imageCache`, or custom `EnvironmentKey`s) via `@Environment(\.keyPath)`, and inject or read `@Observable` objects by type via `.environment(model)` and `@Environment(Model.self)`. Override subtree values with `.environment(\.keyPath, value)`, `.preferredColorScheme(_:)`, or `.preferredTheme(_:)`.
- **`PreferenceKey`**: Propagate structured data upward from descendant views via `.preference(key:value:)` and react to changes via `.onPreferenceChange(_:perform:)`.
- **`@FocusState`**: Bind a `Bool` or optional `Hashable & Sendable` focus field directly to `SerenaAppHost`'s `FocusStateMachine` using `.focused(_:)` or `.focused(_:equals:)`.
- **Lifecycle modifiers**: Attach `.onAppear(_:)`, `.onDisappear(_:)`, `.onChange(of:initial:_:)`, `.task(priority:_:)`, and `.task(id:priority:_:)` to any view. Structured tasks start on mount, cancel and restart automatically when `id` changes, and cancel cleanly on unmount or host teardown.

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
  @State private var model = SearchModel()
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
      .buttonStyle(.bordered)
    }
    .onAppear { focusedField = .query }
    .task(id: model.query) {
      model.results = model.query.isEmpty ? [] : ["Match: \(model.query)"]
    }
  }
}
```

## Layout containers, custom Layout, Grid, ViewThatFits, and media

Arrange views with `VStack`, `HStack`, `ZStack`, `Box`, CSS `GridView`, `Spacer`, `Divider`, `Group`, `GeometryReader`, `.onGeometryChange`, `.background(alignment:content:)`, and `.overlay(alignment:content:)`, plus advanced declarative layout and live media primitives:

- **2D declarative `Grid` and `GridRow`**: Align columns uniformly across rows with `.gridColumnAlignment(_:)`, span multiple columns with `.gridCellColumns(_:)`, opt decorative cells out of sizing with `.gridCellUnsizedAxes(_:)`, and span full-width non-`GridRow` elements such as `Divider` automatically.
- **`ViewThatFits`**: Measure candidate views in declaration order along specified `Axis.Set` bounds and render the first candidate that fits (falling back to the last candidate when none fits).
- **Custom `Layout` protocol and `AnyLayout`**: Implement `sizeThatFits(proposal:subviews:cache:)` and `placeSubviews(in:proposal:subviews:cache:)` over `LayoutSubviews` (`ProposedViewSize`, `.layoutPriority(_:)`), or swap dynamically between layouts with `AnyLayout` (`VStackLayout`, `HStackLayout`, `ZStackLayout`).
- **`TimelineView`**: Re-evaluate content on structured `.task(id:)` schedules (`TimelineView(.animation)`, `.periodic(from:by:)`, `.everyMinute`, `.explicit(_:)`), automatically adapting cadence when `@Environment(\.reducedMotion)` is enabled.
- **`AsyncImage`**: Load and decode remote, `file://`, or `data:` images off-actor through `@Environment(\.asyncImageLoader)` and `@Environment(\.imageCache)` (`SerenaImage.ImageCache`), exposing `AsyncImagePhase` (`.empty`, `.success(Image)`, `.failure(Error)`) with in-flight request coalescing and structured cancellation.

## Navigation, structural containers, and auto-anchored presentations

Compose multi-pane desktop applications and modal workflows declaratively in `SerenaUI`:

- **Navigation and tabular views**: `NavigationStack` (`NavigationPath`, `NavigationLink`, `.navigationDestination(for:)`, `.navigationTitle(_:)`, `.navigationSubtitle(_:)`), 2- and 3-column `NavigationSplitView` (`NavigationSplitViewVisibility`), `TabView` (`Tab`, `.tabViewStyle`), and declarative `Table` (`TableColumn`, `KeyPathComparator`, `SortOrder`, single/multi-row selection, and 1M-row virtualization).
- **Structural containers**: `Form`, `Section`, `DisclosureGroup`, `OutlineGroup`, `ContentUnavailableView`, and declarative `Menu`.
- **Auto-anchored presentations and chrome**: Attach `.sheet(isPresented:onDismiss:content:)` / `.sheet(item:)`, `.popover(isPresented:attachmentAnchor:arrowEdge:content:)` / `.popover(item:)`, `.alert(_:isPresented:actions:message:)`, `.confirmationDialog(_:isPresented:actions:message:)`, `.inspector(isPresented:content:)` (`.inspectorColumnWidth`), `.contextMenu`, `.help(_:)`, `.searchable(text:prompt:)`, and `.toolbar { ToolbarItem / ToolbarSpacer }`. Popovers, tooltips, and context menus read committed layout bounds and resolve collision-aware viewport flips and shifts automatically through `AnchorGeometry`, while sheets, popovers, and inspectors wire `@Environment(\.dismiss)` automatically.

## Interactive controls and style protocols

`SerenaUI` provides keyboard-accessible, theme-aware controls using two-way `Binding` values and `@Environment` style protocols (`ButtonStyle`, `ToggleStyle`, `TextFieldStyle`, `PickerStyle`, `LabelStyle`, `ProgressViewStyle`):

| Control | Capabilities |
| --- | --- |
| `Button` | Push button honoring `.buttonStyle(_:)` (`.automatic`, `.plain`, `.bordered`, `.borderedProminent`, `.borderless`, `.link`, custom `ButtonStyle`) |
| `Toggle` | Binary switch honoring `.toggleStyle(_:)` (`.automatic`, `.switch`, `.checkbox`, `.button`, custom `ToggleStyle`) |
| `TextField` | Single-line `Binding<String>` or `TextFieldController` input honoring `.textFieldStyle(_:)` (`.plain`, `.roundedBorder`), `.submitLabel`, `.onSubmit`, IME, and undo/redo |
| `TextEditor` | Multi-line `Binding<String>` or `TextFieldController` editing surface backed by `SerenaEdit` |
| `SecureField` | Masked single-line `Binding<String>` or `TextFieldController` password input |
| `Slider` | Continuous or stepped horizontal slider (`Double`/`Float` `Binding`) with optional lock-free `Live<Float>` output |
| `Checkbox` | Toggleable checkbox with checked/unchecked semantic states |
| `RadioGroup` | Mutually exclusive `RadioOption` selection group with vertical or horizontal `ControlAxis` |
| `Picker` | Single-value `Binding` selection control honoring `.pickerStyle(_:)` (`.automatic`, `.menu`, `.segmented`, `.inline`, `.radioGroup`) |
| `Stepper` | Bounded increment/decrement numeric stepper with keyboard and semantic adjust actions |
| `Link` | Focusable hyperlink control invoking `@Environment(\.openURL)` or a custom URL handler |
| `Label` | Leading icon view paired with a styled text label honoring `.labelStyle(_:)` (`.titleAndIcon`, `.titleOnly`, `.iconOnly`) |
| `ProgressView` | Determinate or self-animating indeterminate indicator honoring `.progressViewStyle(_:)` (`.automatic`, `.linear`, `.circular`) |

Pair controls with `Text` (supporting rich `Text(spans:)`, `AttributedString`, and `Text + Text` composition) and GPU-textured `Image` (PNG, JPEG, WebP, SVG, or `BuiltInIcon`, with `.resizable()`, `.interpolation(_:)`, `.renderingMode(_:)`, and `.aspectRatio(contentMode:)`).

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

## SerenaKit developer and desktop components

`SerenaKit` provides Serena's additive brand-free developer and desktop component kit on top of `SerenaUI` and semantic `Theme` tokens:

- **Menus and notifications**: `DropdownMenu` (`MenuItem`, `MenuNavigation`) positioned with `SerenaUI.AnchorGeometry`, and spring-animated `ToastStack` (`ToastItem`, `ToastSeverity`, `ToastPosition`).
- **Navigation and chrome**: `Binding`-based `Tabs` (`TabItem`, pointer + Left/Right arrow navigation), `SplitPane` (`SplitOrientation`, `Binding<Float>` live pointer dragging via `SplitPaneDragController`, arrow-key resizing), `Accordion` (`AccordionItem`, `Binding<Set<String>>` disclosure sections), `Scrollbar`, `ScrollFade`, `Badge` (`BadgeVariant`), and `Card`.
- **Data and developer views**: `VirtualizedTable` (`VirtualizedTableColumn`, `TableSort`, `SortDirection`), `TreeView` (`TreeNode`, `FlattenedTreeRow`), `CodeTokenizer` (`CodeLanguage`, `SyntaxPalette`), `CodeView`, `SplitDiffView` (`DiffMode`, `DiffLine`, `SplitDiffRow`), streaming `MarkdownView` (`MarkdownParser`), and crisp SVG `IconGlyphView` (`BuiltInIcon`).
