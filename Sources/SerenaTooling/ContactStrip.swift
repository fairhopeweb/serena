public import SerenaRender

/// Errors thrown by `ContactStripComposer` when composing a contact-sheet image.
public enum ContactStripError: Error, Sendable, Equatable, CustomStringConvertible {
  case emptyFrames
  case invalidFrameDimensions(width: Int, height: Int)
  case mismatchedDimensions(
    expectedWidth: Int,
    expectedHeight: Int,
    actualWidth: Int,
    actualHeight: Int,
    frameIndex: Int
  )
  case dimensionsTooLarge(width: Int, height: Int)

  public var description: String {
    switch self {
    case .emptyFrames:
      return "Contact strip requires at least one framebuffer"
    case .invalidFrameDimensions(let width, let height):
      return "Frame dimensions must be positive (got \(width)x\(height))"
    case .mismatchedDimensions(let expW, let expH, let actW, let actH, let index):
      return "Frame \(index) has dimensions \(actW)x\(actH), expected \(expW)x\(expH)"
    case .dimensionsTooLarge(let width, let height):
      return "Contact strip dimensions \(width)x\(height) exceed safe raster limit"
    }
  }
}

/// Tiles an ordered sequence of `RGBA8Framebuffer` snapshots into a single contact-sheet
/// framebuffer or PNG (`--strip OUT.png`) with configurable columns and separator borders.
public enum ContactStripComposer {
  /// Default separator color between tiles (subtle dark slate).
  public static let defaultSeparatorColor = RGBA8Pixel(r: 44, g: 48, b: 56, a: 255)
  /// Default background fill for trailing empty grid cells.
  public static let defaultBackgroundColor = RGBA8Pixel(r: 18, g: 20, b: 24, a: 255)
  /// Maximum safe output dimension along either axis.
  public static let maxSheetDimension: Int = 16_384

  /// Composes `frames` left-to-right, top-to-bottom into one contact-sheet `RGBA8Framebuffer`.
  ///
  /// When `columns` exceeds `frames.count`, the sheet width shrinks to `frames.count` columns so
  /// single-row strips avoid dead trailing margin.
  public static func compose(
    _ frames: [RGBA8Framebuffer],
    columns: Int = 4,
    separatorWidth: Int = 1,
    includeOuterBorder: Bool = false,
    separatorColor: RGBA8Pixel = ContactStripComposer.defaultSeparatorColor,
    backgroundColor: RGBA8Pixel = ContactStripComposer.defaultBackgroundColor
  ) throws(ContactStripError) -> RGBA8Framebuffer {
    guard let first = frames.first else {
      throw .emptyFrames
    }
    let frameW = first.width
    let frameH = first.height
    guard frameW > 0 && frameH > 0 else {
      throw .invalidFrameDimensions(width: frameW, height: frameH)
    }
    for (index, frame) in frames.enumerated() where frame.width != frameW || frame.height != frameH
    {
      throw .mismatchedDimensions(
        expectedWidth: frameW,
        expectedHeight: frameH,
        actualWidth: frame.width,
        actualHeight: frame.height,
        frameIndex: index
      )
    }

    let effectiveCols = min(max(columns, 1), frames.count)
    let rows = (frames.count + effectiveCols - 1) / effectiveCols
    let sep = max(separatorWidth, 0)
    guard sep <= Self.maxSheetDimension else {
      throw .dimensionsTooLarge(width: sep, height: sep)
    }
    let outer = includeOuterBorder ? sep : 0

    let (sheetW, sheetH) = try Self.computeSheetSize(
      frameWidth: frameW,
      frameHeight: frameH,
      columns: effectiveCols,
      rows: rows,
      separator: sep,
      outer: outer
    )

    var sheet = RGBA8Framebuffer(
      width: sheetW,
      height: sheetH,
      clear: sep > 0 ? separatorColor : backgroundColor
    )

    for (index, frame) in frames.enumerated() {
      let col = index % effectiveCols
      let row = index / effectiveCols
      let dstX = outer + (col == 0 ? 0 : col * (frameW + sep))
      let dstY = outer + (row == 0 ? 0 : row * (frameH + sep))
      Self.blit(frame, into: &sheet, dstX: dstX, dstY: dstY)
    }

    let totalCells = rows * effectiveCols
    if frames.count < totalCells && backgroundColor != separatorColor {
      for cell in frames.count..<totalCells {
        let col = cell % effectiveCols
        let row = cell / effectiveCols
        let dstX = outer + (col == 0 ? 0 : col * (frameW + sep))
        let dstY = outer + (row == 0 ? 0 : row * (frameH + sep))
        Self.fillRect(
          in: &sheet,
          x: dstX,
          y: dstY,
          width: frameW,
          height: frameH,
          color: backgroundColor
        )
      }
    }
    return sheet
  }

  /// Composes `frames` into a contact-sheet framebuffer and encodes it as a valid RGBA8 PNG.
  public static func encodePNG(
    _ frames: [RGBA8Framebuffer],
    columns: Int = 4,
    separatorWidth: Int = 1,
    includeOuterBorder: Bool = false,
    separatorColor: RGBA8Pixel = ContactStripComposer.defaultSeparatorColor,
    backgroundColor: RGBA8Pixel = ContactStripComposer.defaultBackgroundColor,
    compression: PNGCodec.Compression = .fixedHuffman
  ) throws(ContactStripError) -> [UInt8] {
    let sheet = try Self.compose(
      frames,
      columns: columns,
      separatorWidth: separatorWidth,
      includeOuterBorder: includeOuterBorder,
      separatorColor: separatorColor,
      backgroundColor: backgroundColor
    )
    return PNGCodec.encode(sheet, compression: compression)
  }
}

extension ContactStripComposer {
  private static func computeSheetSize(
    frameWidth: Int,
    frameHeight: Int,
    columns: Int,
    rows: Int,
    separator: Int,
    outer: Int
  ) throws(ContactStripError) -> (width: Int, height: Int) {
    let (outerDouble, ovOuter) = outer.multipliedReportingOverflow(by: 2)
    let (_, ovStrideW) = frameWidth.addingReportingOverflow(separator)
    let (_, ovStrideH) = frameHeight.addingReportingOverflow(separator)

    let (cellsW, ov1) = frameWidth.multipliedReportingOverflow(by: columns)
    let (gapsW, ov2) = separator.multipliedReportingOverflow(by: max(columns - 1, 0))
    let (innerW, ov3) = cellsW.addingReportingOverflow(gapsW)
    let (totalW, ov4) = innerW.addingReportingOverflow(outerDouble)

    let (cellsH, ov5) = frameHeight.multipliedReportingOverflow(by: rows)
    let (gapsH, ov6) = separator.multipliedReportingOverflow(by: max(rows - 1, 0))
    let (innerH, ov7) = cellsH.addingReportingOverflow(gapsH)
    let (totalH, ov8) = innerH.addingReportingOverflow(outerDouble)

    let overflowed =
      ovOuter || ovStrideW || ovStrideH || ov1 || ov2 || ov3 || ov4 || ov5 || ov6 || ov7 || ov8
    if overflowed || totalW > Self.maxSheetDimension || totalH > Self.maxSheetDimension {
      throw .dimensionsTooLarge(width: totalW, height: totalH)
    }
    return (totalW, totalH)
  }

  private static func blit(
    _ source: RGBA8Framebuffer,
    into destination: inout RGBA8Framebuffer,
    dstX: Int,
    dstY: Int
  ) {
    let rowBytes = source.width * 4
    let dstStride = destination.width * 4
    for y in 0..<source.height {
      let srcStart = y * rowBytes
      let dstStart = (dstY + y) * dstStride + dstX * 4
      destination.bytes.replaceSubrange(
        dstStart..<(dstStart + rowBytes),
        with: source.bytes[srcStart..<(srcStart + rowBytes)]
      )
    }
  }

  private static func fillRect(
    in destination: inout RGBA8Framebuffer,
    x: Int,
    y: Int,
    width: Int,
    height: Int,
    color: RGBA8Pixel
  ) {
    var rowPattern = [UInt8](repeating: 0, count: width * 4)
    var offset = 0
    while offset < rowPattern.count {
      rowPattern[offset] = color.r
      rowPattern[offset + 1] = color.g
      rowPattern[offset + 2] = color.b
      rowPattern[offset + 3] = color.a
      offset += 4
    }
    let dstStride = destination.width * 4
    for row in 0..<height {
      let dstStart = (y + row) * dstStride + x * 4
      destination.bytes.replaceSubrange(dstStart..<(dstStart + rowPattern.count), with: rowPattern)
    }
  }
}
