import Serena

struct MailAttachments: View {
  @State private var preview: MailAttachment?
  let attachments: [MailAttachment]
  @Environment(\.theme) private var theme
  @Environment(\.viewportSize) private var viewport

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let preview {
        HStack(alignment: .center, spacing: 10) {
          Text(preview.filename).font(.system(size: 13, weight: .medium))
          Spacer()
          MailIconButton(id: "mail-preview-close", label: "Close preview", symbol: "x") {
            self.preview = nil
          }
        }
        .fillCrossAxis()
        if preview.artwork == .document {
          Text(
            preview.filename == "Oak.pdf"
              ? "Oak handrail · Ø 42 mm · Oil finish"
              : "Eastbank Library · Reading room brief · River entrance and window seats"
          )
          .foregroundStyle(theme.palette.foregroundMuted)
          .padding(16)
          .background(theme.palette.surfaceInteractive)
        } else {
          thumbnail(preview, scale: 2.5)
            .id("mail-preview-art")
            .accessibilityLabel(preview.filename)
        }
      } else {
        files
      }
    }
    .fillCrossAxis()
  }

  @AppActor
  private var files: some View {
    HStack(alignment: .center, spacing: viewport.x < 1100 ? 12 : 30) {
      ForEach(attachments) { attachment in
        Button {
          preview = preview == attachment ? nil : attachment
        } label: {
          HStack(alignment: .center, spacing: 10) {
            thumbnail(attachment)
            VStack(alignment: .leading, spacing: 3) {
              Text(attachment.filename)
                .font(.system(size: 13, weight: .semiBold))
                .foregroundStyle(theme.palette.foreground)
                .lineLimit(1)
                .truncationMode(.middle)
              Text(attachment.sizeLabel)
                .font(.system(size: 12))
                .foregroundStyle(theme.palette.foregroundSubtle)
            }
            .flexShrink(1)
          }
        }
        .buttonStyle(.plain)
        .cursor(.pointer)
        .flexShrink(1)
        .id("mail-attachment-\(attachment.id)")
        .accessibilityLabel("Preview \(attachment.filename), \(attachment.sizeLabel)")
      }
      Spacer()
    }
    .fillCrossAxis()
  }

  @AppActor
  private func thumbnail(_ attachment: MailAttachment, scale: Float = 1) -> some View {
    if attachment.artwork == .document {
      Image(systemName: "doc.text", size: 28)
        .foregroundStyle(theme.palette.accent)
        .padding(11)
        .background(theme.palette.selection)
        .cornerRadius(7)
    } else {
      Canvas { ctx, size in
        if attachment.artwork == .elevation {
          Self.elevation(&ctx, size: size, scale: scale)
        } else {
          Self.garden(&ctx, size: size, scale: scale)
        }
      }
      .frame(width: scale * (viewport.x < 1100 && scale == 1 ? 60 : 88), height: 58 * scale)
      .cornerRadius(6)
      .clipped()
      .flexShrink(0)
    }
  }

  private static func elevation(_ context: inout GraphicsContext, size: SIMD2<Float>, scale: Float)
  {
    func point(_ x: Float, _ y: Float) -> SIMD2<Float> { SIMD2(x, y) * scale }
    let line = mailColor(0x49625F)
    let faint = mailColor(0xA7BBB6)
    let x = size.x / scale - 8
    context.fillRect(.zero, size: size, color: mailColor(0xE1EAE6), cornerRadius: 6)
    for y in [Float(13), 20, 24, 45] {
      context.strokeLine(from: point(4, y), to: point(x + 4, y), width: 0.6, color: faint)
    }
    context.strokeRect(point(8, 24), size: point(x - 8, 17), color: line)
    context.strokeRect(point(19, 20), size: point(x - 12, 4), color: line)
    context.strokeLine(from: point(8, 24), to: point(25, 13), color: line)
    context.strokeLine(from: point(25, 13), to: point(40, 24), color: line)
    for offset in stride(from: Float(24), to: x, by: 5) {
      context.strokeLine(from: point(offset, 24), to: point(offset, 41), width: 0.8, color: line)
    }
    context.strokeRect(point(12, 29), size: point(8, 12), color: line)
    context.strokeLine(from: point(4, 41), to: point(x + 4, 41), color: line)
    for offset in [Float(8), 24, x] {
      context.strokeLine(from: point(offset, 8), to: point(offset, 49), width: 0.6, color: faint)
    }
  }

  private static func garden(_ context: inout GraphicsContext, size: SIMD2<Float>, scale: Float) {
    func point(_ x: Float, _ y: Float) -> SIMD2<Float> { SIMD2(x, y) * scale }
    let x = size.x / scale
    let sky = mailColor(0xEADDC2)
    let wall = mailColor(0xC4845B)
    let shade = mailColor(0x88563C)
    let leaf = mailColor(0x506551)
    context.fillRect(.zero, size: size, color: sky, cornerRadius: 6)
    context.fillCircle(center: point(x * 0.62, 13), radius: 7 * scale, color: mailColor(0xFAF0D2))
    context.fillRect(point(0, 30), size: point(x, 28), color: mailColor(0x929C74))
    context.fillRect(point(0, 22), size: point(x * 0.55, 20), color: wall)
    context.fillTriangle(point(0, 22), point(x * 0.55, 22), point(0, 13), color: wall)
    context.fillRect(point(0, 30), size: point(x * 0.43, 12), color: shade)
    context.fillTriangle(point(0, 42), point(x * 0.55, 42), point(0, 55), color: leaf)
    context.fillTriangle(point(x * 0.28, 58), point(x * 0.55, 42), point(x, 58), color: sky)
    context.fillCircle(center: point(x, 26), radius: 18 * scale, color: mailColor(0x76875E))
    context.fillRect(point(x - 19, 23), size: point(3, 25), color: shade)
    context.fillCircle(center: point(x - 18, 26), radius: 13 * scale, color: leaf)
    context.fillCircle(center: point(x - 15, 17), radius: 11 * scale, color: leaf)
  }
}
