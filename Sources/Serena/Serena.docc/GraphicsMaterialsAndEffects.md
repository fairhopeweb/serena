# Graphics, materials, and effects

Draw analytic vector shapes, immediate-mode ``Canvas`` graphics, gradients, physical Liquid Glass surfaces, expressive GPU effects, Mermaid diagrams, and audio/video playback across Metal, WebGPU, and ``/SerenaTooling/TiledRasterizer``.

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

## Built-in expressive effects and custom shaders

`PrimitiveKind.effect` runs dual-backend MSL, WGSL, and CPU reference effects with zero `GPUInstance` ABI changes:

- **``MeshGradient``**: Standalone view or `.meshGradient(colors:speed:intensity:)` modifier rendering smooth 2x2 bilinear color meshes.
- **Declarative visual effects**: `.glowEffect(color:radius:intensity:style:)` (`.soft`, `.neon`, `.aura`), `.pulseEffect(color:radius:speed:intensity:style:)` (`.radar`, `.breathe`, `.ripple`), `.shimmerEffect(color:speed:angle:intensity:bandWidth:)`, and `.grainEffect(intensity:color:)`.
- **Custom shaders**: Register custom shader implementations in ``EffectRegistry`` and apply draw-phase effects with `.shaderEffect(_:)` (``ShaderEffectSpec``) or backdrop-sampling effects with `.layerEffect(_:)` (``LayerEffectSpec``), optionally driven at 120 Hz via lock-free live uniform bindings.

```swift
VStack(alignment: .leading, spacing: 6) {
  Text("Ready to deploy")
    .font(theme.typography.headline)
  Text("All verification gates passed")
    .foregroundStyle(.secondary)
}
.padding(16)
.background(theme.palette.surface)
.cornerRadius(12)
.glowEffect(color: theme.palette.accent, radius: 18, intensity: 0.75, style: .soft)
.shimmerEffect(color: .white, speed: 0.8, intensity: 0.35)
```

## Mermaid diagrams and native media

- **`SerenaMermaid` (``MermaidDiagramView`` and ``MermaidParser``)**: Parses and renders 10 Mermaid diagram types (flowcharts, sequence, state, class, ER, Gantt, pie, timeline, journey, and mindmap) incrementally during LLM streaming using theme-derived OKLab palettes. Fenced ` ```mermaid ` blocks inside ``MarkdownView`` render automatically.

```swift
MermaidDiagramView(
  """
  flowchart LR
    AppActor --> SceneCommit --> RenderActor --> GPU
  """,
  maxWidth: 640
)
```

- **`SerenaMedia` (``MediaPlayer``, ``AudioRecorder``, ``VideoPlayerView``)**: Decodes WAV/AIFF and platform media streams, captures microphone input with 16-band FFT analysis feeding ``LiveBars`` / ``LiveWaveformView``, and renders synchronized video frames with an accessible transport bar via ``VideoPlayerView``.

```swift
VideoPlayerView(player: mediaPlayer, showsControls: true, maxFrameWidth: 640, maxFrameHeight: 360)
```

## See also

- <doc:AnimationsAndGestures>
- <doc:MetalAndGPUBackends>
- <doc:PrimitivesAndLists>
