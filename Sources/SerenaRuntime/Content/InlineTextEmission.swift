import SerenaCore
import SerenaImage
import SerenaLayout
import SerenaRender
import SerenaText

extension CachedTextSpec {
  internal func matchesLayout(of other: Self) -> Bool {
    source == other.source && style.layoutProjection == other.style.layoutProjection
      && spans.elementsEqual(other.spans) { $0.layoutProjection == $1.layoutProjection }
  }
}

extension AppTextEmitter {
  internal func stageInlineFragments(
    _ fragments: [TextInlineFragment],
    node: NodeDescriptor,
    scale: Float,
    imageManager: AppImageManager,
    staged: inout [(image: NodeImage, allocation: ImageAtlasAllocation?)],
    emitted: inout [GPUInstance]
  ) -> [InlineBackground] {
    guard !fragments.isEmpty else {
      inlineHits[node.id] = nil
      return []
    }
    var slots: [Range<Int>: InlineHover] = [:]
    for hit in inlineHits[node.id] ?? [] {
      if let hover = hit.hover { slots[hit.range] = hover }
    }
    let spans = node.textSpans
    let baseline = node.text?.1.baselineOffset ?? 0
    var backgrounds: [InlineBackground] = []
    var hits: [InlineTextHit] = []
    for fragment in fragments where spans.indices.contains(fragment.spanIndex) {
      let span = spans[fragment.spanIndex]
      var rect = fragment.rect
      rect.y -= baseline
      guard rect.x.isFinite && rect.y.isFinite && rect.z.isFinite && rect.w.isFinite,
        rect.z > 0 && rect.w > 0
      else { continue }
      var hover: InlineHover?
      if let decoration = span.background {
        if decoration.hoverFill != nil || decoration.hoverBorderColor != nil {
          hover = slots[span.range] ?? InlineHover()
          slots[span.range] = hover
        }
        backgrounds.append(
          Self.background(decoration, rect: rect * scale, scale: scale, hover: hover)
        )
      }
      hits.append(
        InlineTextHit(
          range: span.range, rect: LayoutRect(x: rect.x, y: rect.y, width: rect.z, height: rect.w),
          wasTruncated: fragment.wasTruncated, hover: hover
        )
      )
      if let id = fragment.attachmentID, span.attachment?.id == id,
        let box = fragment.attachmentRect, let image = node.inlineImages[span.range],
        let item = imageManager.stageInlineImage(
          image, rect: (box - SIMD4(0, baseline, 0, 0)) * scale
        )
      {
        staged.append((image, item.allocation))
        emitted.append(item.instance)
      }
    }
    inlineHits[node.id] = hits
    return backgrounds
  }

  private static func background(
    _ decoration: TextSpanDecoration, rect: SIMD4<Float>, scale: Float, hover: InlineHover?
  ) -> InlineBackground {
    let border = decoration.borderColor ?? .clear
    let radius = min(
      AppSession.finiteNonNegative(decoration.cornerRadius) * scale, min(rect.z, rect.w) * 0.5
    )
    let instance = GPUInstance.roundedRect(
      rect: rect, radius: decoration.continuousCorners ? -radius : radius, fill: decoration.fill,
      border: border, borderWidth: AppSession.finiteNonNegative(decoration.borderWidth) * scale
    )
    return InlineBackground(
      instance: instance,
      fillDelta: (decoration.hoverFill ?? decoration.fill).simd - instance.fill,
      borderDelta: (decoration.hoverBorderColor ?? border).simd - instance.border,
      hover: hover
    )
  }
}
