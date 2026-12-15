# Animations, gestures, and live values

Drive analytic springs, transitions, matched geometry, keyframe and phase animators, continuous render-thread loops, composable gestures, and ``Live`` bindings on `RenderActor`.

## Implicit and explicit animations with completion criteria

Wrap state mutations in ``withAnimation(_:_:)`` or ``withAnimation(_:completionCriteria:_:completion:)`` to animate layout and visual deltas on `RenderActor` with analytic `Spring` or cubic Bezier curves:

```swift
Button(isExpanded ? "Collapse" : "Expand") {
  withAnimation(.spring(response: 0.32, dampingFraction: 0.82), completionCriteria: .logicallyComplete) {
    isExpanded.toggle()
  } completion: {
    didFinishTransition = true
  }
}
.id("expand-toggle")
```

`AnimationCompletionCriteria` supports `.logicallyComplete` (fires as soon as a spring settles within visual tolerance) and `.removed` (fires when the track is fully removed). Attach `.animation(_:value:)` to a view subtree for value-driven implicit animations. Respect `@Environment(\.reducedMotion)` automatically or adjust non-essential motion when reduced motion is enabled.

## Animate custom shapes and capture a view

Give a value-type shape an `animatableData` property and conform it to `Animatable`.
Use the data and the supplied bounds to compute a path. Each display sample can then
update the leaf without laying out siblings. Keep path generation independent of
application state. Prefer a transform when only the position or size changes.

```swift
struct ProgressFill: Shape, Animatable {
  var animatableData: Float

  func path(in rect: LayoutRect) -> Path {
    Path(LayoutRect(x: rect.x, y: rect.y, width: rect.width * animatableData, height: rect.height))
  }
}
```

Use `withTransaction(AnimationTransaction(disablesAnimations: true)) { ... }`
to jump directly to a target. The enclosing transaction resumes when the closure exits.

To crossfade a card during a transition, capture it before removing it from the view tree.
Call `SnapshotRenderer.capture(view:size:scale:environment:)` on the app actor.
Pass the logical size in points and the environment that supplies your text styles
and colors. The returned image has RGBA8 pixels on a transparent background.
Each scaled dimension must be between 1 and 8,192 pixels, and fractional pixels round down.
An offscreen capture does not run appearance callbacks or mount live native views.

## Transitions and @Namespace matched geometry

Attach `.transition(_:)` with composable ``AnyTransition`` (`.opacity`, `.scale`, `.slide`, `.move(edge:)`, `.combined(with:)`) so mounting and unmounting views animate smoothly while `MotionScene` tracks exiting nodes until completion.

Coordinate hero transitions between two view locations with ``Namespace`` and `.matchedGeometryEffect(id:in:)`:

```swift
struct SegmentedTabs: View {
  @Environment(\.theme) private var theme
  @Namespace private var tabNamespace
  @State private var selected = "code"

  var body: some View {
    HStack(spacing: 8) {
      ForEach(["code", "diff", "preview"], id: \.self) { tab in
        Button(tab) {
          withAnimation(.snappy) { selected = tab }
        }
        .padding(horizontal: 12, vertical: 6)
        .background {
          if selected == tab {
            RoundedRectangle(cornerRadius: 8)
              .fill(theme.palette.accentSubtle)
              .matchedGeometryEffect(id: "active-pill", in: tabNamespace)
          }
        }
        .id("tab-\(tab)")
      }
    }
  }
}
```

## PhaseAnimator, KeyframeAnimator, and render-thread LoopTrack

Serena provides three structured motion primitives that avoid `Task.sleep` timer drift:

- **``PhaseAnimator``**: Cycles through a sequence of `Equatable & Sendable` phases (triggered on value changes or looping continuously), advancing strictly on `RenderActor` completion callbacks.
- **``KeyframeAnimator``**: Evaluates multi-track keyframe timelines (`LinearKeyframe`, `SpringKeyframe`, `CubicKeyframe`, `MoveKeyframe`) synchronized with `RenderActor` frame pacing.
- **Render-thread `LoopTrack` via `.loopEffect(...)`**: Evaluates repeating sine, triangle, sawtooth, or eased oscillations directly on `RenderActor` at native display refresh rate (or stepped `fps`) with zero `AppActor` wakeups or commits:

```swift
Circle()
  .fill(theme.palette.accent)
  .frame(width: 12, height: 12)
  .loopEffect(
    property: .scale,
    from: 0.92,
    to: 1.12,
    duration: 1.4,
    waveform: .sine,
    reducedMotionValue: 1.0
  )
```

## Composable gestures and VelocityTracker

Attach ``TapGesture``, ``LongPressGesture``, ``DragGesture``, ``MagnifyGesture``, and ``RotateGesture`` via `.gesture(_:)`, `.simultaneousGesture(_:)`, or `.highPriorityGesture(_:)`. Compose gestures with `.sequenced(before:)`, `.simultaneously(with:)`, and `.exclusively(before:)`.

``DragGesture`` tracks pointer velocity internally via `VelocityTracker` (least-squares velocity estimation over recent pointer samples) so flicks hand off continuous momentum into spring settle targets without velocity discontinuities:

Use `.onWindowKeyDown(priority: .intercept)` for a window command that takes precedence over
the focused control. Use `.fallback` to handle an unclaimed key. `KeyEvent.unshiftedCharacter`
identifies the layout-specific key. Read `@Environment(\.heldModifiers)` or attach
`.onModifiersChange` for held-key hints. The window clears its modifiers on focus loss.

`.onWindowPointerDown` can consume an outside click or pass it through. With
`.onContinuousHover(coordinateSpace:)`, a pointer resting over scrolling content gets updated
local or named coordinates as the content moves. The callback receives `.ended` on exit.
Set `.drawsWhileInactive()` on a scene to track movement while the window is inactive.

`.onScrollEvent` can consume a sample, pass it through to scrolling or return `.latchToSelf`
to keep a gesture and its momentum on one handler. Trackpad velocity and device direction are
available on the event. Pinch magnification multiplies successive scale factors. A sample with
zero delta keeps the gesture alive until an explicit end or cancellation.

```swift
RoundedRectangle(cornerRadius: 12)
  .fill(theme.palette.surfaceElevated)
  .frame(width: 160, height: 96)
  .offset(x: dragOffset.x, y: dragOffset.y)
  .gesture(
    DragGesture()
      .onChanged { value in
        dragOffset = value.translation
      }
      .onEnded { value in
        withAnimation(.spring(response: 0.35, dampingFraction: 0.78)) {
          dragOffset = .zero
        }
      }
  )
```

## Zero-commit Live<T> and LiveBars

When a value updates every frame from hardware input, playback position, or microphone FFT, publish into ``Live`` or ``LiveBars`` so `RenderActor` reads the latest value without another view evaluation:

```swift
struct AudioMeterView: View {
  let bars: LiveBars
  let progress: Live<Float>

  var body: some View {
    VStack(spacing: 12) {
      LiveWaveformView(
        bars: bars,
        color: Color.srgb(red: 0.22, green: 0.74, blue: 0.97),
        barCount: 16
      )
      .frame(width: 240, height: 48)
      RoundedRectangle(cornerRadius: 4)
        .fill(Color.srgb(red: 0.22, green: 0.74, blue: 0.97))
        .frame(width: 240, height: 6)
        .liveOpacity(progress)
    }
  }
}
```

## Auditing motion continuity with MotionAuditReport

Verify smooth velocity continuity and zero frame hitches in `Swift Testing` via `HeadlessSession.recordTrace(for:fps:)`, which returns a ``/SerenaTesting/MotionAuditReport``:

```swift
let report = try await session.recordTrace(for: .milliseconds(600), fps: 60)
#expect(!report.hasHitch)
#expect(report.maxVelocityJump(id: "active-pill") < 2_500)
```

During interactive sessions, inspect live motion state over MCP with `serena_capture_strip`, `serena_motion_inspect`, and `serena_trace_export`.

## See also

- <doc:GraphicsMaterialsAndEffects>
- <doc:TestingAndVerification>
- <doc:Architecture>
