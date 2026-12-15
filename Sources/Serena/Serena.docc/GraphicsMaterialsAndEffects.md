# Graphics, materials, and effects

Draw analytic vector shapes, immediate-mode ``Canvas`` graphics, gradients, physical Liquid Glass surfaces, expressive GPU effects, and Mermaid diagrams across Metal, WebGPU, and `SerenaRef.TiledRasterizer`.

## InsettableShape, Path, gradients, clipping, and masks

Built-in ``InsettableShape`` types (`Rectangle`, `RoundedRectangle`, `Circle`, `Capsule`, `Ellipse`, `ConcentricRectangle`) lower directly onto GPU SDF primitives with `.fill(_:)`, `.stroke(_:lineWidth:)`, and `.strokeBorder(_:lineWidth:)`. Compose arbitrary Bezier geometry with ``Path``:

```swift
Path { path in
  path.move(to: SIMD2(8, 40))
  path.addQuadCurve(
    to: SIMD2(92, 12),
    control: SIMD2(50, 4)
  )
}
.stroke(theme.palette.accent, lineWidth: 2.5)
.frame(width: 100, height: 48)
```

Fill shapes and backgrounds with ``LinearGradient``, ``RadialGradient``, or ``AngularGradient``. Constrain rendered output with `.clipShape(_:style:)` (SDF-rounded or arbitrary path clipping) and `.mask(alignment:_:)` (isolated linear `RGBA16Float` alpha compositing).

## Immediate-mode Canvas

Use ``Canvas`` for dense charts, sparklines, node graphs, or waveforms that would otherwise create thousands of layout nodes. Every ``GraphicsContext`` call encodes onto one retained node:

```swift
Canvas { ctx, size in
  ctx.fillRect(.zero, size: size, color: theme.palette.surfaceSubtle, cornerRadius: 10)
  for idx in 0..<samples.count {
    let x = Float(idx) / Float(max(samples.count - 1, 1)) * size.x
    let h = samples[idx] * size.y
    ctx.fillRect(
      SIMD2(x, size.y - h),
      size: SIMD2(3, h),
      color: theme.palette.accent,
      cornerRadius: 1.5
    )
  }
}
.frame(width: 280, height: 72)
```

### Compose and stroke an outline

Use `Path.union(_:using:scale:)` to attach a caret to a bubble before stroking it.
The shared base disappears from the outline. `subtracting` cuts holes and
`intersection` keeps the area covered by both paths. Use `containsStroked(_:style:)`
with the same pen for hit testing.

```swift
let bubble = Path(LayoutRect(x: 3, y: 8, width: 56, height: 24))
var tip = Path()
tip.addLines([SIMD2(26, 8), SIMD2(30, 3), SIMD2(34, 8)])
tip.closeSubpath()
let contour = bubble.union(tip)
let pen = StrokeStyle(lineWidth: 0.5, lineJoin: .round, dash: [5, 3])
Canvas { context, size in
  let ramp = Gradient(colors: [.white, .red])
  context.fill(contour, with: .linearGradient(ramp, startPoint: .zero, endPoint: size))
  context.stroke(contour, with: .color(.black), style: pen)
}
.frame(width: 64, height: 40)
.loopEffect(
  property: .lineDashPhase, from: 0, to: 8, duration: 1,
  waveform: .sawtooth, autoreverses: false)
```

The loop advances the dash by one full period on the render thread. For a group of
overlapping shapes, use `context.withLayer` to apply the current opacity and clip once.
Transformations made inside the layer are local to that group.

## Translucent Material and physical Liquid Glass

- **Backdrop-blurred ``Material``**: Apply `.background(.ultraThinMaterial)`, `.thinMaterial`, `.regularMaterial`, `.thickMaterial`, or `.ultraThickMaterial` for color-scheme-adaptive frosted surfaces powered by dual-filter linear blur.
- **Physical ``Glass`` and ``GlassEffectContainer``**: Apply `.glassEffect(_:in:)` with ``Glass`` (`.regular`, `.clear`, `.identity`, `.tint(_:)`, `.interactive(_:)`) for refracted Liquid Glass surfaces with Fresnel highlights. Group adjacent glass elements inside ``GlassEffectContainer`` so neighboring surfaces blend smoothly via polynomial smooth-minimum (`smin`) fields:

```swift
GlassEffectContainer(spacing: 16) {
  HStack(spacing: 12) {
    Button("Play") { togglePlay() }
      .padding(horizontal: 14, vertical: 8)
      .glassEffect(.regular.interactive(), in: Capsule())
      .id("glass-play-button")
    Button("Share") { shareItem() }
      .padding(horizontal: 14, vertical: 8)
      .glassEffect(.regular.tint(theme.palette.accent), in: Capsule())
      .id("glass-share-button")
  }
}
```

For a continuous surface, place up to eight siblings in one group. Zero spacing
keeps the surfaces separate. Supply `border: false` or `shadow: false` on
`.glassEffect` when the enclosing control provides those details. Use
``MetaballBackdrop`` for a single-color bridge among bubbles at known local
positions. Each bubble can be a circle or a rounded rectangle.

### Isolate a knockout

Place a punch-out shape after the content it erases. Apply `.layerIsolation()`
to the enclosing group to preserve anything behind it.

```swift
ZStack {
  Circle().fill(Color.blue).frame(width: 36, height: 36)
  Circle().fill(Color.white).frame(width: 12, height: 12)
    .offset(x: 12, y: 12).blendMode(.destinationOut)
}
.layerIsolation()
```

Use `.destinationIn` to keep only the covered destination and `.plusLighter`
to add premultiplied colors. A positive `.brightness` lightens the result
without changing coverage. A shadow on a custom shape follows its painted alpha.

### Window materials and display settings

On a desktop scene, `.behindWindowMaterial(.hudWindow)` requests a native
backdrop beneath the content. Use `@Environment(\.setBehindWindowMaterial)`
to switch the open window to `.none`, `.hudWindow` or `.glass()`. The
optional `BackdropMask` takes an ellipse in normalized coordinates. An
opaque root background will cover the native effect.

A scene's `.themeResolver` receives the color scheme and Increase Contrast flag.
Compute your palette inside that closure to honor both when they change.
The environment supplies `reducedMotion`, `reduceTransparency`,
`increaseContrast`, `voiceOverEnabled` and `systemAccentColor`. Materials
use opaque fills under Reduce Transparency. You can check the resulting
foreground and background with `Color.contrastRatio(against:)`.

## Built-in expressive effects and custom shaders

`PrimitiveKind.effect` runs dual-backend MSL, WGSL, and CPU reference effects with zero `GPUInstance` ABI changes:

- **``MeshGradient``**: Standalone view or `.meshGradient(colors:speed:intensity:)` modifier rendering smooth 2x2 bilinear color meshes.
- **Declarative visual effects**: `.glowEffect(color:radius:intensity:style:)` (`.soft`, `.neon`, `.aura`), `.pulseEffect(color:radius:speed:intensity:style:)` (`.radar`, `.breathe`, `.ripple`), `.shimmerEffect(color:speed:angle:intensity:bandWidth:)`, and `.grainEffect(intensity:color:)`.
- **Custom shaders**: Register custom shader implementations in `EffectRegistry` and apply draw-phase effects with `.shaderEffect(_:)` (``ShaderEffectSpec``) or backdrop-sampling effects with `.layerEffect(_:)` (``LayerEffectSpec``), optionally driven by live uniform bindings.

```swift
VStack(alignment: .leading, spacing: 6) {
  Text("Deployment preview")
    .font(theme.typography.headline)
  Text("Review the build settings")
    .foregroundStyle(.secondary)
}
.padding(16)
.background(theme.palette.surface)
.cornerRadius(12)
.glowEffect(color: theme.palette.accent, radius: 18, intensity: 0.75, style: .soft)
.shimmerEffect(color: .white, speed: 0.8, intensity: 0.35)
```

### Publish a live uniform block

Register a shader once and retain its ID for the lifetime of the effect. Each
`EffectUniforms` binding holds up to 64 vectors (1,024 bytes). Publishing a changed block
wakes mounted views without a scene commit. An oversized update returns `false` and leaves
the current values intact. A 336-byte block uses 21 vectors.

```swift
let uniforms = EffectUniforms()
var values = InlineArray<21, SIMD4<Float>>(repeating: .zero)
values[20] = SIMD4(0.2, 0.4, 1, 1)
uniforms.set(values.span)

let id = EffectRegistry.shared.register(
  name: "Tint",
  wgslFunction: """
    fn eval_custom_effect(
      p: vec2<f32>, uv: vec2<f32>, payload: EffectPayload,
      backdrop: vec4<f32>, blurred: vec4<f32>
    ) -> vec4<f32> {
      return effect_uniform(20u);
    }
    """,
  mslFunction: """
    inline float4 eval_custom_effect(
      float2 p, float2 uv, constant GPUEffectPayload &payload,
      float4 backdrop, float4 blurred, thread const EffectInputs &inputs
    ) {
      return effect_uniform(inputs, 20u);
    }
    """,
  safeMath: true
) { _, _, _, _, block, _ in
  block.count > 20 ? block[20] : .zero
}

let view = Box().frame(width: 80, height: 48)
  .shaderEffect(ShaderEffectSpec(shaderID: id, uniforms: uniforms))
```

Return premultiplied linear RGBA from each implementation. Set `safeMath` for Metal shaders
that depend on precise floating-point behavior, such as hash-based noise. Pass external
texture IDs as `auxiliary0` and `auxiliary1` on either effect spec. Read a slot at normalized
coordinates with `effect_sample(slot, uv)` in WGSL, `effect_sample(inputs, slot, uv)` in MSL,
or the CPU evaluator's last argument. Sampling uses linear filtering with edge clamping.
An sRGB pixel format decodes RGB before filtering. The shader controls alpha conversion.
An empty slot returns transparent black.

Call `EffectRegistry.shared.unregister(id)` when all consumers have been removed. Retire each
texture separately through `ExternalTextureRegistry.shared.unregister(id:)`.

## Mermaid diagrams

- **`SerenaMermaid` (`MermaidDiagramView` and `MermaidParser`, opt-in library)**: Parses and renders 10 Mermaid diagram types (flowcharts, sequence, state, class, ER, Gantt, pie, timeline, journey, and mindmap) incrementally during LLM streaming using theme-derived OKLab palettes. Plug `MermaidDiagramView` into `SerenaMarkdown`'s `MarkdownView` via its `codeBlockRenderer` hook or `.markdownCodeBlockRenderer(...)` modifier.

```swift
MermaidDiagramView(
  """
  flowchart LR
    AppActor --> SceneCommit --> RenderActor --> GPU
  """,
  maxWidth: 640
)
```

## See also

- <doc:AnimationsAndGestures>
- <doc:MetalAndGPUBackends>
- <doc:PrimitivesAndLists>
