public import SerenaLayout

extension View {
  /// Applies a batch mutation to the view's flat `StylePatch` without nesting generic types,
  /// inserting a concrete `StyledView` layer barrier whenever `forceBarrier` is true or
  /// `conflicts` intersects already-set order-sensitive fields.
  package func updatingStyle(
    barrierConflictsWith conflicts: StylePatchFields = [],
    forceBarrier: Bool = false,
    _ mutate: (inout StylePatch) -> Void
  ) -> StyledView {
    if var existing = self as? StyledView {
      if forceBarrier
        || (!conflicts.isEmpty && !existing.stylePatch.assigned.isDisjoint(with: conflicts))
      {
        var barrier = StyledView(existing, isLayerBarrier: true)
        mutate(&barrier.stylePatch)
        return barrier
      }
      mutate(&existing.stylePatch)
      return existing
    }
    var styled = StyledView(self, isLayerBarrier: forceBarrier)
    mutate(&styled.stylePatch)
    return styled
  }

  // MARK: - Layout

  /// Positions this view within an explicit point-sized frame and optional alignment container.
  public func frame(
    width: Float? = nil,
    height: Float? = nil,
    alignment: Alignment? = nil
  ) -> StyledView {
    let alignmentBarrier =
      alignment != nil
      && (self as? StyledView).map {
        $0.stylePatch.assigned.contains(.id)
          || !$0.stylePatch.assigned.isDisjoint(with: .paddingGroup)
      } ?? false
    return updatingStyle(
      barrierConflictsWith: StylePatchFields.frameGroup
        .union(.visualBoxGroup)
        .union(.offsetGroup),
      forceBarrier: alignmentBarrier
    ) { patch in
      if let width {
        patch.layout.width = .points(width.isFinite ? max(width, 0) : 0)
        patch.assigned.insert(.width)
      }
      if let height {
        patch.layout.height = .points(height.isFinite ? max(height, 0) : 0)
        patch.assigned.insert(.height)
      }
      if let alignment {
        patch.frameAlignment = alignment
        patch.assigned.insert(.frameAlignment)
      }
    }
  }

  /// Positions this view within flexible minimum, ideal, and maximum bounds (supporting
  /// `.infinity` for flex expansion) and optional alignment container.
  public func frame(
    minWidth: Float? = nil,
    idealWidth: Float? = nil,
    maxWidth: Float? = nil,
    minHeight: Float? = nil,
    idealHeight: Float? = nil,
    maxHeight: Float? = nil,
    alignment: Alignment? = nil
  ) -> StyledView {
    let alignmentBarrier =
      alignment != nil
      && (self as? StyledView).map {
        $0.stylePatch.assigned.contains(.id)
          || !$0.stylePatch.assigned.isDisjoint(with: .paddingGroup)
      } ?? false
    return updatingStyle(
      barrierConflictsWith: StylePatchFields.frameGroup
        .union(.visualBoxGroup)
        .union(.offsetGroup),
      forceBarrier: alignmentBarrier
    ) { patch in
      if let minWidth, minWidth.isFinite {
        patch.layout.minWidth = .points(max(minWidth, 0))
        patch.assigned.insert(.minWidth)
      }
      if let idealWidth, idealWidth.isFinite, !patch.assigned.contains(.width) {
        patch.layout.width = .points(max(idealWidth, 0))
        patch.assigned.insert(.width)
      }
      if let maxWidth {
        if maxWidth == .infinity {
          patch.expandWidth = true
          patch.assigned.insert(.expandWidth)
        } else if maxWidth.isFinite {
          patch.layout.maxWidth = .points(max(maxWidth, 0))
          patch.assigned.insert(.maxWidth)
        }
      }
      if let minHeight, minHeight.isFinite {
        patch.layout.minHeight = .points(max(minHeight, 0))
        patch.assigned.insert(.minHeight)
      }
      if let idealHeight, idealHeight.isFinite, !patch.assigned.contains(.height) {
        patch.layout.height = .points(max(idealHeight, 0))
        patch.assigned.insert(.height)
      }
      if let maxHeight {
        if maxHeight == .infinity {
          patch.expandHeight = true
          patch.assigned.insert(.expandHeight)
        } else if maxHeight.isFinite {
          patch.layout.maxHeight = .points(max(maxHeight, 0))
          patch.assigned.insert(.maxHeight)
        }
      }
      if let alignment {
        patch.frameAlignment = alignment
        patch.assigned.insert(.frameAlignment)
      }
    }
  }

  /// Configures explicit `Dimension` sizing bounds (`.auto`, `.points`, `.percent`).
  public func frame(
    width: Dimension? = nil,
    height: Dimension? = nil,
    minWidth: Dimension? = nil,
    minHeight: Dimension? = nil,
    maxWidth: Dimension? = nil,
    maxHeight: Dimension? = nil
  ) -> StyledView {
    updatingStyle(
      barrierConflictsWith: StylePatchFields.frameGroup
        .union(.visualBoxGroup)
        .union(.offsetGroup)
    ) { patch in
      if let width {
        patch.layout.width = width
        patch.assigned.insert(.width)
      }
      if let height {
        patch.layout.height = height
        patch.assigned.insert(.height)
      }
      if let minWidth {
        patch.layout.minWidth = minWidth
        patch.assigned.insert(.minWidth)
      }
      if let minHeight {
        patch.layout.minHeight = minHeight
        patch.assigned.insert(.minHeight)
      }
      if let maxWidth {
        patch.layout.maxWidth = maxWidth
        patch.assigned.insert(.maxWidth)
      }
      if let maxHeight {
        patch.layout.maxHeight = maxHeight
        patch.assigned.insert(.maxHeight)
      }
    }
  }

  /// Adds the active theme's default spacing (`theme.spacing.md`) around all edges.
  public func padding() -> StyledView {
    padding(.all, nil)
  }

  /// Adds `length` (or `theme.spacing.md` when omitted) to the specified logical edges.
  public func padding(_ edges: Edge.Set, _ length: Float? = nil) -> StyledView {
    let conflicts = StylePatchFields.paddingGroup
      .union(.frameGroup)
      .union(.visualBoxGroup)
      .union(.offsetGroup)
    let paintedBarrier = StyledView.isUnwrappedPaintedLeaf(self)
    if let length {
      let safe = length.isFinite ? max(length, 0) : 0
      return updatingStyle(barrierConflictsWith: conflicts, forceBarrier: paintedBarrier) { patch in
        patch.layout.padding = EdgeInsets(
          top: edges.contains(.top) ? safe : 0,
          leading: edges.contains(.leading) ? safe : 0,
          bottom: edges.contains(.bottom) ? safe : 0,
          trailing: edges.contains(.trailing) ? safe : 0
        )
        patch.assigned.insert(.padding)
      }
    }
    return updatingStyle(barrierConflictsWith: conflicts, forceBarrier: paintedBarrier) { patch in
      patch.defaultPaddingEdges = edges
      patch.assigned.insert(.defaultPadding)
    }
  }

  public func padding(_ edges: EdgeInsets) -> StyledView {
    let conflicts = StylePatchFields.paddingGroup
      .union(.frameGroup)
      .union(.visualBoxGroup)
      .union(.offsetGroup)
    let paintedBarrier = StyledView.isUnwrappedPaintedLeaf(self)
    return updatingStyle(barrierConflictsWith: conflicts, forceBarrier: paintedBarrier) { patch in
      patch.layout.padding = edges
      patch.assigned.insert(.padding)
    }
  }

  public func padding(_ all: Float) -> StyledView {
    padding(.all(all))
  }

  public func padding(horizontal: Float, vertical: Float = 0) -> StyledView {
    padding(EdgeInsets(top: vertical, leading: horizontal, bottom: vertical, trailing: horizontal))
  }

  public func padding(vertical: Float) -> StyledView {
    padding(EdgeInsets(top: vertical, leading: 0, bottom: vertical, trailing: 0))
  }

  public func padding(
    top: Float,
    leading: Float = 0,
    bottom: Float = 0,
    trailing: Float = 0
  ) -> StyledView {
    padding(EdgeInsets(top: top, leading: leading, bottom: bottom, trailing: trailing))
  }

  public func margin(_ edges: EdgeInsets) -> StyledView {
    updatingStyle { patch in
      patch.layout.margin = edges
      patch.assigned.insert(.margin)
    }
  }

  public func margin(_ all: Float) -> StyledView {
    margin(.all(all))
  }

  public func flexGrow(_ value: Float) -> StyledView {
    updatingStyle { patch in
      patch.layout.flexGrow = value
      patch.assigned.insert(.flexGrow)
    }
  }

  public func flexShrink(_ value: Float) -> StyledView {
    updatingStyle { patch in
      patch.layout.flexShrink = value
      patch.assigned.insert(.flexShrink)
    }
  }

  /// Fills the available width in a vertical stack or height in a horizontal stack or grid.
  public func fillCrossAxis() -> StyledView {
    applyingStackAlignment(.stretch)
  }

  /// Overrides the horizontal alignment of this child in a vertical stack.
  public func stackAlignment(horizontal alignment: HorizontalAlignment?) -> StyledView {
    applyingStackAlignment(alignment?.alignItems)
  }

  /// Overrides the vertical alignment of this child in a horizontal stack or grid.
  public func stackAlignment(vertical alignment: VerticalAlignment?) -> StyledView {
    applyingStackAlignment(alignment?.alignItems)
  }

  private func applyingStackAlignment(_ alignment: AlignItems?) -> StyledView {
    updatingStyle { patch in
      patch.layout.alignSelf = alignment
      patch.assigned.insert(.alignSelf)
    }
  }

  public func position(
    _ type: PositionType,
    insets: PositionInsets = .none
  ) -> StyledView {
    updatingStyle { patch in
      patch.layout.position = type
      patch.layout.insets = insets
      patch.assigned.formUnion([.position, .insets])
    }
  }

  public func aspectRatio(_ ratio: Float?) -> StyledView {
    updatingStyle { patch in
      patch.layout.aspectRatio = ratio
      patch.assigned.insert(.aspectRatio)
    }
  }

  public func gridSpan(columns: UInt16 = 1, rows: UInt16 = 1) -> StyledView {
    updatingStyle { patch in
      patch.layout.gridColumnSpan = max(1, columns)
      patch.layout.gridRowSpan = max(1, rows)
      patch.assigned.insert(.gridSpan)
    }
  }
}
