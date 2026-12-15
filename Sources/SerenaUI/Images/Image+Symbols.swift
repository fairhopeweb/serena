private import SerenaA11y
internal import SerenaCore
internal import SerenaImage
private import SerenaLayout
internal import SerenaRender
internal import SerenaRuntime
private import SerenaText

extension Image {
  @AppActor
  internal func lower(
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    switch source {
    case .framebuffer(let key, let fb):
      return lowerFramebuffer(
        key: key,
        framebuffer: fb,
        displaySize: intrinsicDisplaySize ?? SIMD2(Float(fb.width), Float(fb.height)),
        label: defaultAccessibilityLabel,
        tintOverride: resolveFramebufferTint(
          environment: session.environment, overlay: overlayPatch
        ),
        in: &session,
        path: path,
        overlayPatch: overlayPatch
      )
    case .systemSymbol(let name, let explicitSize):
      return lowerSymbolSource(
        resolvedIcon: session.environment.symbolCatalog.resolve(
          named: name, variant: session.environment.symbolVariant
        ),
        fallbackName: name,
        explicitSize: explicitSize,
        in: &session,
        path: path,
        overlayPatch: overlayPatch
      )
    case .directSymbol(let icon, let explicitSize):
      let variant = session.environment.symbolVariant
      let resolved =
        variant == .none ? icon : SymbolCatalog.applyVariant(variant, to: icon)
      return lowerSymbolSource(
        resolvedIcon: resolved,
        fallbackName: icon.name,
        explicitSize: explicitSize,
        in: &session,
        path: path,
        overlayPatch: overlayPatch
      )
    }
  }

  @AppActor
  private func lowerSymbolSource(
    resolvedIcon: SymbolIcon?,
    fallbackName: String,
    explicitSize: Float?,
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    let env = session.environment
    let baseLogical =
      explicitSize
      ?? (Self.resolveFontSize(environment: env, overlay: overlayPatch)
        * env.imageScale.multiplier)
    let logicalH = Self.sanitizeLogicalSize(baseLogical, fallback: 16)

    guard let icon = resolvedIcon else {
      let emptyFB = RGBA8Framebuffer(width: 1, height: 1)
      let emptyKey = ImageKey.from(bytes: Array(fallbackName.utf8), targetWidth: 1, targetHeight: 1)
      let fallbackTint = resolveFramebufferTint(environment: env, overlay: overlayPatch)
      return lowerFramebuffer(
        key: emptyKey,
        framebuffer: emptyFB,
        displaySize: SIMD2(logicalH, logicalH),
        label: defaultAccessibilityLabel ?? fallbackName,
        tintOverride: fallbackTint,
        in: &session,
        path: path,
        overlayPatch: overlayPatch
      )
    }

    let displaySize =
      intrinsicDisplaySize
      ?? Self.aspectDisplaySize(logicalHeight: logicalH, viewBox: icon.viewBox)
    let (key, fb, nodeTint) = rasterizeSymbol(
      icon: icon,
      displaySize: displaySize,
      environment: env,
      scale: session.scale,
      overlayPatch: overlayPatch
    )
    return lowerFramebuffer(
      key: key,
      framebuffer: fb,
      displaySize: displaySize,
      label: icon.accessibilityLabel,
      tintOverride: nodeTint,
      in: &session,
      path: path,
      overlayPatch: overlayPatch
    )
  }

  @AppActor
  private func rasterizeSymbol(
    icon: SymbolIcon,
    displaySize: SIMD2<Float>,
    environment env: EnvironmentValues,
    scale rawScale: Float,
    overlayPatch: StylePatch?
  ) -> (ImageKey, RGBA8Framebuffer, Color?) {
    let rasterLogical = Self.resolveRasterLogicalSize(
      displaySize: displaySize,
      isResizable: isResizable,
      overlay: overlayPatch
    )
    let scale = (rawScale.isFinite && rawScale > 0) ? rawScale : 1.0
    let pixelW = Self.clampedPixelDimension(rasterLogical.x, scale: scale)
    let pixelH = Self.clampedPixelDimension(rasterLogical.y, scale: scale)

    let weight = Self.resolveFontWeight(environment: env, overlay: overlayPatch)
    let opticalStroke = SymbolMetrics.opticalStrokeWidth(
      base: icon.defaultStrokeWidth,
      weight: weight,
      logicalSize: max(rasterLogical.x, rasterLogical.y)
    )
    let primaryColor = resolvePrimaryColor(environment: env, overlay: overlayPatch)
    let secondaryColor = env.secondaryForegroundStyle?.resolve(in: env).primaryColor
    let tertiaryColor = env.tertiaryForegroundStyle?.resolve(in: env).primaryColor
    let effectiveMode = resolveSymbolRenderingMode(
      icon: icon,
      environment: env,
      hasPaletteSecondary: secondaryColor != nil || tertiaryColor != nil
    )

    let raster = SymbolRasterCache.shared.rasterize(
      icon: icon,
      pixelSize: (width: pixelW, height: pixelH),
      strokeWidth: opticalStroke,
      renderingMode: effectiveMode,
      primaryColor: primaryColor,
      secondaryColor: secondaryColor,
      tertiaryColor: tertiaryColor
    )
    let fb = raster?.framebuffer ?? RGBA8Framebuffer(width: 1, height: 1)
    let key =
      raster?.key
      ?? ImageKey.from(bytes: Array(icon.name.utf8), targetWidth: 1, targetHeight: 1)
    let nodeTint: Color? =
      if effectiveMode == .monochrome {
        if let tint {
          tint
        } else if renderingMode == .template {
          primaryColor
        } else {
          nil
        }
      } else {
        nil
      }
    return (key, fb, nodeTint)
  }

  @AppActor
  private func lowerFramebuffer(
    key: ImageKey,
    framebuffer fb: RGBA8Framebuffer,
    displaySize: SIMD2<Float>,
    label: String?,
    tintOverride: Color?,
    in session: inout LoweringSession,
    path: StructuralPath,
    overlayPatch: StylePatch?
  ) -> [LoweredNode] {
    var base = StylePatch()
    base.role = .image
    if let label {
      base.label = label
    }

    let valid = Self.isValidFramebuffer(fb)
    if valid {
      base.visual.image = NodeImage(
        key: key,
        framebuffer: fb,
        contentMode: contentMode,
        tint: tintOverride,
        nearest: nearest
      )
      let intrinsicW = displaySize.x
      let intrinsicH = displaySize.y
      let aspect = explicitAspectRatio ?? (intrinsicW / max(intrinsicH, 1e-6))
      let hasExplicitWidth =
        overlayPatch?.assigned.contains(.width) == true && overlayPatch?.layout.width != .auto
      let hasExplicitHeight =
        overlayPatch?.assigned.contains(.height) == true && overlayPatch?.layout.height != .auto
      let hasFlexibleExpand =
        overlayPatch?.assigned.contains(.flexGrow) == true
        || overlayPatch?.layout.alignSelf == .stretch
      if !hasExplicitWidth && !hasExplicitHeight {
        if isResizable && hasFlexibleExpand {
          base.layout.aspectRatio = aspect
        } else {
          base.layout.width = .points(intrinsicW)
          base.layout.height = .points(intrinsicH)
        }
      } else if hasExplicitWidth != hasExplicitHeight {
        base.layout.aspectRatio = aspect
      }
    }

    var merged = overlayPatch.map { base.merged(with: $0) } ?? base
    if valid && !isResizable && merged.layout.width == .auto && merged.layout.height == .auto {
      merged.layout.width = .points(displaySize.x)
      merged.layout.height = .points(displaySize.y)
    }
    let nodePath = session.resolvePath(path, key: merged.id)
    return [
      session.makeLeafNode(
        path: nodePath,
        patch: merged,
        text: nil,
        provenance: provenance
      )
    ]
  }
}

extension Image {
  @AppActor
  private func resolveFramebufferTint(
    environment: EnvironmentValues,
    overlay: StylePatch?
  ) -> Color? {
    if let tint { return tint }
    guard renderingMode == .template else { return nil }
    return resolvePrimaryColor(environment: environment, overlay: overlay)
  }

  @AppActor
  private func resolvePrimaryColor(
    environment: EnvironmentValues,
    overlay: StylePatch?
  ) -> Color {
    if let tint { return tint }
    if let envStyle = environment.foregroundStyle {
      return envStyle.resolve(in: environment).primaryColor
    }
    if let patchColor = overlay?.textColor {
      return patchColor
    }
    return environment.theme.palette.foreground
  }

  private func resolveSymbolRenderingMode(
    icon: SymbolIcon,
    environment: EnvironmentValues,
    hasPaletteSecondary: Bool
  ) -> SymbolRenderingMode {
    if let explicit = environment.symbolRenderingMode {
      return explicit
    }
    if hasPaletteSecondary {
      return .palette
    }
    if icon.isMulticolor && renderingMode == .original {
      return .multicolor
    }
    return .monochrome
  }

  @AppActor
  private static func resolveFontSize(
    environment: EnvironmentValues,
    overlay: StylePatch?
  ) -> Float {
    if let patchSize = overlay?.fontSize, patchSize.isFinite && patchSize > 0 {
      return patchSize
    }
    if let textStyle = environment.font, textStyle.fontSize.isFinite && textStyle.fontSize > 0 {
      return textStyle.fontSize
    }
    if let semanticFont = environment.semanticFont {
      let resolved = semanticFont.resolvedTextStyle(in: environment.theme).fontSize
      if resolved.isFinite && resolved > 0 { return resolved }
    }
    return 16.0
  }

  @AppActor
  private static func resolveFontWeight(
    environment: EnvironmentValues,
    overlay: StylePatch?
  ) -> FontWeight {
    if let patchWeight = overlay?.fontWeight { return patchWeight }
    if let envBold = environment.isBold { return envBold ? .bold : .regular }
    if let envWeight = environment.fontWeight { return envWeight }
    if let textStyle = environment.font { return textStyle.weight }
    if let semanticFont = environment.semanticFont {
      return semanticFont.resolvedTextStyle(in: environment.theme).weight
    }
    return .regular
  }

  private static func resolveRasterLogicalSize(
    displaySize: SIMD2<Float>,
    isResizable: Bool,
    overlay: StylePatch?
  ) -> SIMD2<Float> {
    guard isResizable, let overlay else { return displaySize }
    var w = displaySize.x
    var h = displaySize.y
    if overlay.assigned.contains(.width), case .points(let pw) = overlay.layout.width,
      pw.isFinite && pw > 0
    {
      w = max(w, pw)
    }
    if overlay.assigned.contains(.height), case .points(let ph) = overlay.layout.height,
      ph.isFinite && ph > 0
    {
      h = max(h, ph)
    }
    return SIMD2(w, h)
  }

  internal func defaultSymbolRaster() -> CachedSymbolRaster {
    let icon: SymbolIcon?
    let explicitSize: Float?
    switch source {
    case .framebuffer(let key, let fb):
      return CachedSymbolRaster(key: key, framebuffer: fb)
    case .systemSymbol(let name, let size):
      icon = SymbolCatalog.default.resolve(named: name)
      explicitSize = size
    case .directSymbol(let direct, let size):
      icon = direct
      explicitSize = size
    }
    guard let icon else {
      let fb = RGBA8Framebuffer(width: 1, height: 1)
      let key = ImageKey.from(
        bytes: Array((defaultAccessibilityLabel ?? "").utf8),
        targetWidth: 1,
        targetHeight: 1
      )
      return CachedSymbolRaster(key: key, framebuffer: fb)
    }
    let logical = explicitSize ?? 24.0
    let px = Self.clampedPixelDimension(logical, scale: 2.0)
    let mode: SymbolRenderingMode =
      (icon.isMulticolor && renderingMode == .original) ? .multicolor : .monochrome
    if let cached = SymbolRasterCache.shared.rasterize(
      icon: icon,
      pixelSize: (width: px, height: px),
      strokeWidth: icon.defaultStrokeWidth,
      renderingMode: mode,
      primaryColor: .white
    ) {
      return cached
    }
    let fb = RGBA8Framebuffer(width: 1, height: 1)
    let key = ImageKey.from(bytes: Array(icon.name.utf8), targetWidth: 1, targetHeight: 1)
    return CachedSymbolRaster(key: key, framebuffer: fb)
  }

  internal static func sanitizeLogicalSize(_ value: Float, fallback: Float) -> Float {
    guard value.isFinite && value > 0 else { return fallback }
    return min(max(value, 6.0), 512.0)
  }

  internal static func aspectDisplaySize(
    logicalHeight: Float,
    viewBox: SIMD4<Float>
  ) -> SIMD2<Float> {
    let h = sanitizeLogicalSize(logicalHeight, fallback: 16.0)
    let vbW = (viewBox.z.isFinite && viewBox.z > 1e-3) ? Double(viewBox.z) : 24.0
    let vbH = (viewBox.w.isFinite && viewBox.w > 1e-3) ? Double(viewBox.w) : 24.0
    let rawW = Double(h) * (vbW / vbH)
    let w = rawW.isFinite ? Float(min(max(rawW, 6.0), 512.0)) : 512.0
    return SIMD2(w, h)
  }

  internal static func clampedPixelDimension(_ logical: Float, scale: Float) -> Int {
    if logical.isNaN || scale.isNaN || logical <= 0 || scale <= 0 {
      return 16
    }
    if !logical.isFinite || !scale.isFinite {
      return 512
    }
    let raw = (Double(logical) * Double(scale)).rounded(.up)
    guard raw.isFinite else { return 512 }
    return Int(min(max(raw, 16.0), 512.0))
  }

  internal static func svgLooksMulticolor(_ svg: String) -> Bool {
    if SymbolIcon.containsASCIIFolded(svg, needle: "currentcolor") {
      return false
    }
    return SymbolIcon.containsASCIIFolded(svg, needle: "fill=\"#")
      || SymbolIcon.containsASCIIFolded(svg, needle: "fill='#")
      || SymbolIcon.containsASCIIFolded(svg, needle: "fill=\"rgb")
      || SymbolIcon.containsASCIIFolded(svg, needle: "stroke=\"#")
      || SymbolIcon.containsASCIIFolded(svg, needle: "stroke='#")
      || SymbolIcon.containsASCIIFolded(svg, needle: "stroke=\"rgb")
      || (SymbolIcon.detectFullSVGDocument(svg)
        && !SymbolIcon.containsASCIIFolded(svg, needle: "fill=\"none\""))
  }

  internal static func isValidFramebuffer(_ fb: RGBA8Framebuffer) -> Bool {
    let w = fb.width
    let h = fb.height
    guard w > 0 && h > 0 else { return false }
    let (pixels, pOverflow) = w.multipliedReportingOverflow(by: h)
    let (_, bOverflow) = pixels.multipliedReportingOverflow(by: 4)
    return !pOverflow && !bOverflow && fb.bytes.count >= pixels * 4
  }
}

extension Image {
  @AppActor
  internal func inlineImage(
    size: SIMD2<Float>, environment: EnvironmentValues, scale: Float
  ) -> NodeImage? {
    let icon: SymbolIcon
    switch source {
    case .framebuffer(let key, let framebuffer):
      guard Self.isValidFramebuffer(framebuffer) else { return nil }
      return NodeImage(
        key: key, framebuffer: framebuffer, contentMode: contentMode,
        tint: resolveFramebufferTint(environment: environment, overlay: nil), nearest: nearest
      )
    case .systemSymbol(let name, _):
      guard
        let resolved = environment.symbolCatalog.resolve(
          named: name, variant: environment.symbolVariant
        )
      else { return nil }
      icon = resolved
    case .directSymbol(let symbol, _):
      let variant = environment.symbolVariant
      icon = variant == .none ? symbol : SymbolCatalog.applyVariant(variant, to: symbol)
    }
    let (key, bitmap, color) = rasterizeSymbol(
      icon: icon, displaySize: size, environment: environment, scale: scale, overlayPatch: nil
    )
    return NodeImage(
      key: key, framebuffer: bitmap, contentMode: contentMode, tint: color, nearest: nearest
    )
  }
}
