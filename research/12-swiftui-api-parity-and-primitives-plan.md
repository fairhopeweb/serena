# 12 — Modern SwiftUI API Parity & Primitives Plan (Phases 22–26)

This specification audits Serena's `SerenaUI` and `SerenaKit` view surface against modern SwiftUI (macOS 26–27 / iOS 26–27) and defines **Phases 22–26** to align existing APIs cleanly with SwiftUI idioms, add lower-layer GPU/runtime capabilities where needed, fill missing primitives, and preserve Serena's intentional performance and additive desktop/developer capabilities.

**Baseline:** Builds on completed Phases 16–21 (`@State`, scoped `@Environment`, `.onChange`, pure-Swift `SerenaMetal`, macro-free zero-`swift-syntax` builds, `AnyView`, and declarative `@main` `App`/`Scene` with slim multi-window `DesktopWindowLoop`).

---

## 1. Design Principles: SwiftUI Parity + Additive Serena Extensions

Serena tracks modern SwiftUI closely so Swift developers move between SwiftUI and Serena with minimal friction, departing only for measurable latency/performance wins or genuine capability gaps:

1. **Default to modern SwiftUI signatures:** Use standard SwiftUI names, parameter labels, `Alignment` / `Axis.Set` / `Edge.Set` value types, `Binding` controls, style protocols, navigation containers, declarative presentation modifiers, and gesture/animation APIs across all core views.
2. **Preserve zero-compromise runtime architecture:** Keep `O(1)` flat `StyledView` / `StylePatch` type depth (preventing nested `ModifiedContent<...>` type-checker blowups), `@frozen BitwiseCopyable` 16-byte `SerenaCore.Color` and 128-byte `GPUInstance` packing, the two-actor `@AppActor` / `@RenderActor` boundary, lock-free `Live<T>` 120 Hz bindings, `ObservedSubtree` invalidation boundaries, Fenwick-tree `VariableHeightIndex` 1M-row virtualization, and macro-free `import Serena` builds (zero `swift-syntax` dependency).
3. **Keep additive Serena APIs alongside standard SwiftUI surfaces:**
   - **Layout escapes:** CSS Grid (`GridView`, `.gridSpan`) and explicit Flexbox weights (`.flexGrow`, `.flexShrink`, `Dimension.percent`) alongside `.frame(maxWidth: .infinity)` and SwiftUI `Grid`.
   - **120 Hz GPU reactivity:** `Live<T>` bindings (`.liveOffset`, `.liveColor`, `.liveOpacity`, `Slider(liveProgress:)`).
   - **Analytic GPU effects:** Single-pass uber-shader `.clipFade`, `.backdropBlur`, `.squircleRadius`, and `.stickyPin`.
   - **Rich editing & typography:** `TextFieldController` (`SerenaEdit.TextEdit` multi-cursor + undo/redo) and `Text(spans:)` / `StyledTextRun` byte-range spans alongside `Binding<String>` and `AttributedString`.
   - **Developer & agent-native kit (`SerenaKit`):** `CodeView`, `SplitDiffView`, `MarkdownView`, `ToastStack`, `Card`, `AnchorGeometry`, and `#fileID:#line` `SourceProvenance`.
4. **Clean pre-1.0 evolution:** Update drifted APIs in place and migrate every caller across `Sources/`, `Examples/`, `Tests/`, and docs within the same phase — zero deprecated shims or suffixed duplicates.

---

## 2. Current Surface Inventory

Audited directly across `Sources/SerenaUI/` (**45 files**) and `Sources/SerenaKit/` (**16 files**): **70 public `View`-conforming types**, **7 public `Scene`-conforming types**, **5 property wrappers**, and **~65 view modifiers**.

| Module | Category | Count | Public types |
| --- | --- | --- | --- |
| `SerenaUI` | Layout & stacking | 10 | `VStack`, `HStack`, `ZStack`, `Box`, `GridView`, `Group`, `GeometryReader`, `OverlayView`, `Spacer`, `Divider` |
| `SerenaUI` | Structural & reactive | 9 | `AnyView`, `EmptyView`, `TupleView`, `OptionalView`, `ConditionalView`, `ArrayView`, `ForEach`, `ObservedSubtree`, `StyledView` |
| `SerenaUI` | Content & media | 5 | `Text`, `Image`, `Label` (+ `LabelBadgeView`), `Link`, `ProgressView` |
| `SerenaUI` | Shapes & drawing | 7 | `Rectangle`, `RoundedRectangle`, `ContinuousRoundedRectangle`, `Circle`, `Capsule`, `StyledShapeView`, `Canvas` (`Shape`, `GraphicsContext`) |
| `SerenaUI` | Scrolling & lists | 8 | `ScrollView`, `ScrollViewReader`, `Section`, `List`, `LazyVStack`, `LazyHStack`, `LazyVGrid`, `VirtualList` |
| `SerenaUI` | Interactive controls | 10 | `Button`, `Toggle`, `TextField`, `TextEditor`, `SecureField`, `Slider`, `Checkbox`, `RadioGroup`, `Picker`, `Stepper` |
| `SerenaUI` | Declarative scenes | 7 | `EmptyScene`, `TupleScene`, `OptionalScene`, `ConditionalScene`, `Window`, `WindowGroup`, `NamedScene` |
| `SerenaUI` | Property wrappers | 5 | `@State`, `@Binding`, `@Bindable`, `@Environment`, `@FocusState` |
| `SerenaKit` | Overlays | 6 | `Popover`, `Tooltip`, `ModalDialog`, `DropdownMenu`, `ContextMenu`, `ToastStack` |
| `SerenaKit` | Navigation & chrome | 9 | `Tabs`, `SplitPane`, `Accordion`, `Scrollbar`, `ScrollFade`, `Badge`, `ProgressBar`, `Card`, `IconGlyphView` |
| `SerenaKit` | Data & dev widgets | 5 | `VirtualizedTable`, `TreeView`, `CodeView`, `SplitDiffView`, `MarkdownView` |

---

## 3. Architectural Design Decisions

These five cross-cutting decisions lock down the runtime invariants across Phases 22–26:

1. **Concrete `SerenaCore.Color` vs. semantic `ShapeStyle`:** Keep `SerenaCore.Color` as a `@frozen BitwiseCopyable` 16-byte premultiplied linear RGBA value (`4 × Float`) for zero-overhead GPU packing. Resolve semantic colors (`.primary`, `.secondary`, `.accentColor`, `.tint`) dynamically against `EnvironmentValues.theme` through `ShapeStyle` / `ColorStyle` in `SerenaUI` (alongside concrete named hues `.red`, `.orange`, `.yellow`, `.green`, `.mint`, `.teal`, `.cyan`, `.blue`, `.indigo`, `.purple`, `.pink`, `.brown`, `.gray` and `Color.opacity(_: Double)`).
2. **Order-preserving flat `StylePatch` barriers:** SwiftUI modifier chains such as `.padding().background(.red).padding().background(.blue)` are order-sensitive. `StyledView` merges commutative modifiers into its active `StylePatch` and inserts a lightweight `StyledView` layer barrier (stored inside an array/linked box without nesting generic types) whenever an order-sensitive boundary is crossed (`.background`, `.overlay`, `.clipShape`, `.mask`, `.offset`, `.scaleEffect`, `.rotationEffect`, or `.padding` after `.background`). This preserves SwiftUI visual order while maintaining `O(1)` generic type depth.
3. **Zero-macro lazy `@State` & type-keyed `@Environment`:** Verified under Swift 6.4.3 (`-swift-version 6`): `State.init(wrappedValue: @autoclosure @escaping @AppActor () -> Value)` defers evaluation of `@State private var store = WorkspaceStore()` until first mount (zero throwaway allocations on parent rebuilds, zero `swift-syntax` dependency). Type-keyed `.environment(observableModel)` / `@Environment(Model.self)` keys directly by `ObjectIdentifier(T.self)` in `EnvironmentValues`.
4. **Guarded `FoundationEssentials` for `URL` & `AttributedString`:** Guard `URL` (`Link`, `@Environment(\.openURL)`) and `AttributedString` (`TextEditor`, `Text`) with `#if canImport(FoundationEssentials) public import FoundationEssentials #else public import Foundation #endif` strictly inside `SerenaUI` (keeping `SerenaCore` stdlib-only). Confirm Linux Swift 6.4 `FoundationEssentials.AttributedString` API parity in an executable spike before exposing `Binding<AttributedString>` on `TextEditor`.
5. **Two-actor `withAnimation` transaction handoff:** `withAnimation(_:_:)` binds an `@TaskLocal` transaction curve during `@AppActor` mutations; the subsequent `SceneCommit` carries the active animation curve to `@RenderActor`'s `MotionScene`, retargeting layout, opacity, color, and transform tracks at 120 Hz with zero steady-frame heap allocations.

---

## 4. Phased Implementation Plan (Phases 22–26)

### Phase 22 — Value Types, `StylePatch` Order Barriers, & Core Modifiers

**Target modules:** `SerenaCore`, `SerenaLayout`, `SerenaUI`, `Examples/`, `Tests/`.

- **Alignment & geometry value types:**
  - Introduce `HorizontalAlignment` (`.leading`, `.center`, `.trailing`), `VerticalAlignment` (`.top`, `.center`, `.bottom`, `.firstTextBaseline`), 2D `Alignment` (unifying `StackAlignment` across `ZStack`, `.frame(alignment:)`, `.background(alignment:)`, and `.overlay(alignment:)`), `UnitPoint`, `Axis.Set`, and `Edge.Set`.
  - Update `EdgeInsets` (`Sources/SerenaLayout/CompactStyle.swift`) to `top`, `leading`, `bottom`, `trailing` for RTL readiness.
  - Extend `GeometryProxy` with `.frame(in: CoordinateSpace)` (`.local`, `.global`, `.named(_:)`) and `safeAreaInsets`, and pass `GeometryProxy` to `.onGeometryChange(for:of:action:)`.
- **`Color: View & ShapeStyle` & semantic styles:**
  - Conform `Color` to `View` and `ShapeStyle` in `SerenaUI`, add `Color.opacity(_ value: Double)` and standard named sRGB hues (`.red` ... `.gray`), and expose `Theme`-resolved `ShapeStyle` tokens (`.primary`, `.secondary`, `.accentColor`, `.tint`, `AnyShapeStyle`).
  - Expose `LinearGradient` (vertical/axis fast path initially, generalized in Phase 25) and `RadialGradient` conforming to `View` and `ShapeStyle` backed by `NodeGradient`.
- **Stacks, `Divider`, & order-preserving modifiers:**
  - Align `VStack(alignment: HorizontalAlignment = .center, spacing: Float? = nil)`, `HStack(alignment: VerticalAlignment = .center, spacing: Float? = nil)`, and `ZStack(alignment: Alignment = .center)` honoring `alignment` across all layered children (keeping optional `justify: JustifyContent? = nil` as an additive escape hatch).
  - Auto-orient `Divider()` vertically inside `HStack` and horizontally inside `VStack` (retaining optional `orientation:` override).
  - Implement order-preserving `StyledView` layer barriers and align modifiers:
    - Move background styling onto `.background(_ style: some ShapeStyle)` and `.background(alignment:content:)`, reserving `.fill(_:)` exclusively for `Shape`.
    - Unify text styling across `Text` and `View`: `.foregroundStyle(_:)`, `.font(_:)`, `.fontWeight(_:)`, `.bold(_:)`, `.italic(_:)`, `.underline(_:)`, `.strikethrough(_:)`, `.multilineTextAlignment(_:)`, `.lineLimit(_:)`.
    - Add `.frame(width:height:alignment:)` and `.frame(minWidth:idealWidth:maxWidth:minHeight:idealHeight:maxHeight:alignment:)` supporting `.infinity` (resolving cleanly to flex grow/stretch), preserving `Dimension` / `.flexGrow` / `.flexShrink`.
    - Add zero-arg `.padding()` (theme default spacing) and `.padding(_ edges: Edge.Set, _ length: Float? = nil)`.
    - Align `.blur(radius:)`, `.shadow(color:radius:x:y:)`, `.offset(x:y:)`, `.allowsHitTesting(_:)`, `.contentShape(_:)`, `.id<ID: Hashable>(_:)`, `.hidden()`, `.onTapGesture(count:perform:)`, and namespaced accessibility modifiers (`.accessibilityLabel`, `.accessibilityValue`, `.accessibilityHint`, `.accessibilityAddTraits`, `.accessibilityHidden`).
    - Align `Image` modifiers to `.resizable()`, `.aspectRatio(contentMode:)`, `.interpolation(_:)`, `.renderingMode(_:)`, plus `Image(systemName:)` / `Image(icon: BuiltInIcon)`.

**Exit Gate:** 50-modifier chained view compiles in `< 150 ms`; `.padding().background(.red).padding().background(.blue)` renders distinct concentric bands; `EdgeInsets` RTL and `GeometryProxy` coordinate spaces verified in `SerenaUITests`.

---

### Phase 23 — `Binding` Controls, Style Protocols, & Declarative `List` / `ScrollPosition`

**Target modules:** `SerenaUI`, `SerenaKit`, `SerenaPerf`, `Examples/`, `Tests/`.

- **Interactive controls & `@Environment` style protocols:**

| Control | Aligned SwiftUI API | Additive Serena overload retained |
| --- | --- | --- |
| `Button` | `Button("Title", role: ButtonRole?, action:)` & `Button(role:action:label:)` + `.buttonStyle(.automatic \| .plain \| .bordered \| .borderedProminent \| .borderless)` + `.buttonSizing(_:)` | — |
| `Toggle` | `Toggle<Label: View>("Title", isOn: Binding<Bool>)` & `Toggle(isOn:label:)` + `.toggleStyle(.switch \| .checkbox \| .button)` | — |
| `TextField` | `TextField("Placeholder", text: Binding<String>, prompt: Text?, axis: Axis = .horizontal)` + `.textFieldStyle(.plain \| .roundedBorder)` + `.onSubmit` / `.submitLabel` | `TextField(_:controller: TextFieldController, ...)` for multi-cursor & undo/redo |
| `TextEditor` | `TextEditor(text: Binding<String>)` (+ `Binding<AttributedString>` gated on Linux `FoundationEssentials` spike) | `TextEditor(controller: TextFieldController, ...)` |
| `Picker` | `Picker("Title", selection: Binding<Selection>) { ... }` with `.tag(_:)` + `.pickerStyle(.automatic \| .segmented \| .menu \| .inline \| .radioGroup \| .tabs)` | `Picker(_:selection:options:)` typed-array convenience |
| `Slider` | Generic `Slider<V: BinaryFloatingPoint>(value:in:step:label:minimumValueLabel:maximumValueLabel:onEditingChanged:)` + tick marks | `liveProgress: Live<Float>?` 120 Hz lock-free output |
| `Stepper` | Generic `Stepper<V: Strideable>(_ title:, value:, in:, step:)` + `Stepper(onIncrement:onDecrement:label:)` | — |
| `Label` | `Label<Title: View, Icon: View>` + `Label("Title", systemImage:)` + `.labelStyle(.automatic \| .iconOnly \| .titleOnly \| .titleAndIcon)` | `Label(_:badge:)` |
| `Link` | `Link("Title", destination: URL)` + `Link(destination: URL) { Label }` backed by `@Environment(\.openURL)` | `onOpen:` custom handler |
| `ProgressView` | Self-animating `@RenderActor` `ProgressView()` / `ProgressView("Loading...")` + `ProgressView(value:total:label:)` + `.progressViewStyle(.linear \| .circular)` | — |

- **`ScrollView`, value-type `ScrollPosition`, & declarative `@ViewBuilder` `List`:**
  - `ScrollView(_ axes: Axis.Set = .vertical) { ... }` with `.scrollIndicators(_:)`, `.scrollTargetBehavior(_:)`, `.scrollGestureAxisLock(_:)`, and `.scrollEdgeEffectStyle(_:for:)` (lowered directly to GPU `clipFade`).
  - Convert `ScrollPosition` from a reference class to a value struct bound via `.scrollPosition($position)` (`Binding<ScrollPosition>`).
  - Add `@ViewBuilder` initializers to `List { ... }` (composing `Section`, `ForEach`, and static rows directly), `LazyVStack(alignment:spacing:pinnedViews:)`, `LazyHStack(alignment:spacing:pinnedViews:)`, `LazyVGrid(columns: [GridItem], ...)`, and add `LazyHGrid(rows: [GridItem], ...)`.
  - Keep indexed `List(count:controller:estimatedRowHeight:)` and `LazyVStack(count:controller:)` as Serena's 1M-row `O(log N)` Fenwick-tree fast path.
  - Migrate `SerenaKit` (`VirtualizedTable`, `TreeView`, `CodeView`, `SplitDiffView`), `SerenaPerf` (`serena-bench` 1M-row scroll benchmark), and `Examples/SerenaShowcase` (`virtual-scrolled`) off `VirtualList`, then delete `VirtualList`.

**Exit Gate:** All 10 controls support `Binding` and environment style protocols; `serena-bench -c release --check-alloc` continues passing 1M-row scroll p95 `<= 1.5 ms` and `0` steady-frame cumulative allocations with `VirtualList` deleted.

---

### Phase 24 — Data Flow, Navigation, & Auto-Anchored Presentations

**Target modules:** `SerenaUI`, `SerenaKit`, `Examples/`, `Tests/`.

- **Core data flow & composition:**
  - Upgrade `State.init(wrappedValue:)` to lazy `@autoclosure @escaping @AppActor () -> Value` so `@State private var store = WorkspaceStore()` allocates strictly once per view lifetime with zero macros.
  - Add type-keyed `.environment(observableModel)` / `@Environment(Model.self)` plus built-in `@Environment(\.dismiss)` and `@Environment(\.openURL)`.
  - Implement upward `PreferenceKey` + `.preference(key:value:)` + `.onPreferenceChange(_:perform:)` and composable `ViewModifier` + `.modifier(_:)`.
- **Navigation & structural containers:**
  - `NavigationStack` + `NavigationPath` + `NavigationLink` + `.navigationDestination(for:)` + `.navigationTitle(_:)` + `.navigationSubtitle(_:)`.
  - `NavigationSplitView` (2- and 3-column adaptive sidebar/content/detail layout with collapsible sidebar state).
  - `TabView(selection:)` + `Tab("Title", systemImage:, value:) { ... }` with `.badge(_:)`.
  - `Form`, `DisclosureGroup`, `OutlineGroup`, `ContentUnavailableView`, `Menu`, and declarative `Table(rows, selection:, sortOrder:) { TableColumn(...) }` backed by `VariableHeightIndex`.
- **Auto-anchored declarative presentation modifiers (backed by `AnchorGeometry`):**
  - `.sheet(isPresented:onDismiss:content:)` & `.sheet(item:onDismiss:content:)`
  - `.popover(isPresented:attachmentAnchor:arrowEdge:content:)` & `.popover(item:...)` (auto-reads the modified view's committed `LayoutRect`)
  - `.alert(_:isPresented:actions:message:)` & `.alert(_:item:...)`
  - `.confirmationDialog(_:isPresented:...)` & `.confirmationDialog(_:item:...)`
  - `.inspector(isPresented:content:)`, `.contextMenu { ... }`, `.help(_:)`, `.searchable(text:prompt:)`, and `.toolbar { ToolbarItem / ToolbarSpacer }`.

**Exit Gate:** Executable spike in `Tests/SerenaSpikeTests/` proves lazy `@State` evaluates `0` times on rebuilds and `PreferenceKey` propagates bottom-up deterministically; `MasterDetailSplit`, `SearchableTable`, and `PopoverToolbar` views pass interactive + accessibility tests.

---

### Phase 25 — GPU Transforms/Gradients/Masks, `Canvas`/`Path`, Animation, & Gestures

**Target modules:** `SerenaRender`, `SerenaRef`, `SerenaGPU`, `SerenaMetal`, `SerenaRuntime`, `SerenaMotion`, `SerenaUI`, `Tests/`.

- **Lower-layer GPU & `SerenaRef` rendering capabilities (parity across WGSL, `SerenaMetal`, & `SerenaRef`):**
  - Extend `NodeGradient` and shaders for arbitrary-angle multi-stop `LinearGradient`, custom-center/radius `RadialGradient`, and `AngularGradient`.
  - Add 2D affine transform support (`.scaleEffect(_:anchor:)`, `.rotationEffect(_:anchor:)`) in `NodeVisual`, `RenderPipeline`, GPU/CPU backends, and inverse-transform `pick(at:)` hit-testing.
  - Add stencil / offscreen-layer `.clipShape(_:style:)` (for arbitrary `Shape`s) and `.mask(alignment:_:)` compositing in `LayerPlanner`, `WebGPURenderer`, `MetalRenderer`, and `SerenaRef`.
  - Implement `Material` (`.ultraThinMaterial`, `.regularMaterial`, `.thickMaterial`) and `.glassEffect` + `GlassEffectContainer` directly on GPU `backdropBlur` + continuous squircle shaders.
- **Shapes, `Path`, & `Canvas`:**
  - Unify `RoundedRectangle(cornerRadius:style: RoundedCornerStyle)` (`.circular`, `.continuous`), add `Ellipse`, `InsettableShape` (`.strokeBorder`), `ConcentricRectangle`, and Bézier `Path` tessellation into `CanvasPrimitive` records.
  - Size `Canvas` via `.frame(...)` and add `GraphicsContext` `fill(_:with:)`, `stroke(_:with:lineWidth:)`, and text/image `draw(_:at:)` calls.
- **Two-actor animations, transitions, & gestures:**
  - `withAnimation(_:_:)` and `.animation(_:value:)` stamping animation specs onto `SceneCommit` for 120 Hz `@RenderActor` `MotionScene` retargeting, composable `AnyTransition` (`.opacity`, `.scale`, `.slide`, `.move(edge:)`, `.combined(with:)`), `.contentTransition(.numericText())`, and `@Namespace` + `.matchedGeometryEffect(id:in:)`.
  - Composable `Gesture` protocol (`TapGesture`, `LongPressGesture`, `DragGesture`, `MagnifyGesture`, `RotateGesture`) with `.gesture(_:)`, `.simultaneousGesture(_:)`, `.highPriorityGesture(_:)`, `.keyboardShortcut(_:modifiers:)`, `.draggable` / `.dropDestination`, `.reorderContainer` + `.reorderable`, and `.swipeActionsContainer` + `.swipeActions`.

**Exit Gate:** Real GPU vs. `SerenaRef` pixel parity (`maxChannelDelta <= 2`) holds for angled/angular gradients, scaled/rotated layers, arbitrary clip/mask shapes, and `.glassEffect` across Apple Metal and Linux Lavapipe; `Gesture` composition spike passes; 1,000-node animated springs maintain 0 steady-frame allocations.

---

### Phase 26 — Advanced Layout & `SerenaKit` Modernization

**Target modules:** `SerenaLayout`, `SerenaUI`, `SerenaKit`, `Examples/`, `Sources/Serena/Serena.docc/`, `docs/`, `Tests/`.

- **Advanced declarative layout & media:**
  - `Grid` + `GridRow` (2D cross-row aligned declarative grid), `ViewThatFits`, custom `Layout` protocol + `AnyLayout`, `TimelineView(.animation / .periodic(from:by:))`, and `AsyncImage` backed by `SerenaImage.ImageCache`.
- **`SerenaKit` deduplication & modernization:**
  - Remove overlaps with `SerenaUI` (`ProgressBar` -> `ProgressView`; make `Tooltip`, `Popover`, `ModalDialog`, and `ContextMenu` internal/backing chrome for `.help`/`.popover`/`.sheet`/`.contextMenu` while keeping `AnchorGeometry` public).
  - Migrate `Tabs`, `SplitPane`, and `Accordion` to `Binding`-based APIs.
  - Retain `CodeView`, `SplitDiffView`, `MarkdownView`, `ToastStack`, `Card`, and `IconGlyphView` as Serena's additive developer/agent kit.
- **Examples & documentation alignment:**
  - Update `SerenaShowcase`, `SerenaAgentWorkspace`, `SerenaStudio`, `ProjectScaffolder` templates, and DocC guides to idiomatic SwiftUI-aligned Serena APIs.

**Exit Gate:** Representative SwiftUI views (`Counter`, `SettingsForm`, `MasterDetailSplit`, `SearchableTable`, `PopoverToolbar`) compile cleanly under `import Serena` with zero `AppKit`/`SwiftUI`/`swift-syntax` dependencies; `swift format lint --strict`, `swift build`, and `SERENA_REQUIRE_GPU=1 swift test` pass green across Linux (`swift:6.4` + Lavapipe) and macOS (`Xcode 27` + `SerenaMetal`) automatic CI (with Windows verified on demand via `.github/workflows/windows.yml`).
