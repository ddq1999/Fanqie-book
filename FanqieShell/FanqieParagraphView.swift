import SwiftUI
import UIKit

/// Native Fanqie-style paragraph renderer:
/// - True justified Chinese alignment + exact 2-char first-line indent
/// - Inline trailing comment count pill (`NSTextAttachment`) that flows naturally with text and NEVER overlaps characters
/// - Direct hit-test tap on the pill opens ParagraphCommentsSheet; tapping anywhere else toggles reader chrome
struct FanqieParagraphView: UIViewRepresentable {
    let text: String
    let fontOption: ReaderFontOption
    let fontSize: CGFloat
    let lineSpacing: CGFloat
    let firstLineIndent: Bool
    let isDark: Bool
    let commentCount: Int
    let showCommentBubble: Bool
    let onTapComment: () -> Void
    let onTapBody: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = false
        tv.isScrollEnabled = false
        tv.backgroundColor = .clear
        tv.textContainerInset = .zero
        tv.textContainer.lineFragmentPadding = 0
        tv.adjustsFontForContentSizeCategory = false
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.cancelsTouchesInView = false
        tv.addGestureRecognizer(tap)

        applyContent(to: tv, coordinator: context.coordinator)
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.parent = self
        let newKey = renderKey
        if context.coordinator.lastRenderKey != newKey {
            applyContent(to: uiView, coordinator: context.coordinator)
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 10 else { return nil }
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(fitted.height))
    }

    private var renderKey: String {
        "\(text.hashValue)|\(fontOption.rawValue)|\(fontSize)|\(lineSpacing)|\(firstLineIndent)|\(isDark)|\(showCommentBubble ? commentCount : 0)"
    }

    private func applyContent(to tv: UITextView, coordinator: Coordinator) {
        coordinator.lastRenderKey = renderKey

        let font = fontOption.uiFont(size: fontSize, weight: .regular)
        let textColor = ReaderTheme.textUI(isDark)

        let style = NSMutableParagraphStyle()
        style.alignment = .justified
        style.lineSpacing = lineSpacing
        style.lineBreakMode = .byWordWrapping
        style.firstLineHeadIndent = firstLineIndent ? ceil(fontSize * 2.0) : 0

        let attributed = NSMutableAttributedString(
            string: text,
            attributes: [
                .font: font,
                .foregroundColor: textColor,
                .paragraphStyle: style,
                .kern: 0.35
            ]
        )

        if showCommentBubble && commentCount > 0 {
            let countStr = ReaderTheme.formatCount(commentCount)
            let pillImage = Self.renderCommentPill(
                text: countStr,
                bgColor: ReaderTheme.bubbleUI(isDark),
                fgColor: ReaderTheme.mutedUI(isDark)
            )
            // Small leading non-breaking space so pill sits snugly right after final punctuation
            let spacer = NSAttributedString(
                string: "\u{200A}\u{2009}",
                attributes: [.font: font, .paragraphStyle: style]
            )
            attributed.append(spacer)

            let attachment = NSTextAttachment()
            attachment.image = pillImage
            // Vertically align pill nicely with CJK character midline
            let yOffset = (font.capHeight - pillImage.size.height) / 2.0 + 1.0
            attachment.bounds = CGRect(origin: CGPoint(x: 0, y: yOffset), size: pillImage.size)

            let attachRange = NSRange(location: attributed.length, length: 1)
            let attachStr = NSMutableAttributedString(attachment: attachment)
            attachStr.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: 1))
            attributed.append(attachStr)
            coordinator.commentAttachmentRange = attachRange
        } else {
            coordinator.commentAttachmentRange = nil
        }

        tv.attributedText = attributed
        tv.invalidateIntrinsicContentSize()
    }

    private static func renderCommentPill(text: String, bgColor: UIColor, fgColor: UIColor) -> UIImage {
        let labelFont = UIFont.systemFont(ofSize: 10.5, weight: .medium)
        let textSize = (text as NSString).size(withAttributes: [.font: labelFont])
        let iconCfg = UIImage.SymbolConfiguration(pointSize: 9.0, weight: .semibold)
        let iconImg = UIImage(systemName: "bubble.right.fill", withConfiguration: iconCfg)?
            .withTintColor(fgColor, renderingMode: .alwaysOriginal)

        let padH: CGFloat = 6.5
        let iconW: CGFloat = iconImg != nil ? 11.0 : 0
        let gap: CGFloat = iconImg != nil ? 2.5 : 0
        let pillH: CGFloat = 17.5
        let pillW: CGFloat = ceil(padH + iconW + gap + textSize.width + padH)
        let size = CGSize(width: pillW, height: pillH)

        let format = UIGraphicsImageRendererFormat.default()
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { _ in
            let rect = CGRect(origin: .zero, size: size)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: pillH / 2.0)
            bgColor.setFill()
            path.fill()

            var drawX = padH
            if let iconImg {
                let ih: CGFloat = 10.0
                iconImg.draw(in: CGRect(x: drawX, y: (pillH - ih) / 2.0 + 0.5, width: iconW, height: ih))
                drawX += iconW + gap
            }
            (text as NSString).draw(
                at: CGPoint(x: drawX, y: (pillH - textSize.height) / 2.0),
                withAttributes: [.font: labelFont, .foregroundColor: fgColor]
            )
        }
    }

    final class Coordinator: NSObject {
        var parent: FanqieParagraphView
        var lastRenderKey: String = ""
        var commentAttachmentRange: NSRange?

        init(_ parent: FanqieParagraphView) {
            self.parent = parent
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let tv = gesture.view as? UITextView else { return }
            let loc = gesture.location(in: tv)

            if let range = commentAttachmentRange {
                let tc = tv.textContainer
                let lm = tv.layoutManager
                let pt = CGPoint(x: loc.x - tv.textContainerInset.left, y: loc.y - tv.textContainerInset.top)
                let glyphRange = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                var rect = lm.boundingRect(forGlyphRange: glyphRange, in: tc)
                // Generous touch target around the tiny pill bubble
                rect = rect.insetBy(dx: -14, dy: -12)
                if rect.contains(pt) {
                    parent.onTapComment()
                    return
                }
            }
            parent.onTapBody()
        }
    }
}
