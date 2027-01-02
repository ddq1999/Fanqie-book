import SwiftUI
import UIKit

/// Native Fanqie-style paragraph renderer optimized for locked 120fps scrolling:
/// - True justified Chinese alignment + exact 2-char first-line indent
/// - Static NSCache for rendered outlined comment pill images (0ms on scroll)
/// - Adapts cleanly across all 4 paper themes (暖白 / 羊皮纸 / 护眼绿 / 暗夜)
/// - Tags UITextView with `scrollTagID` so scroll position can be read on idle/exit with ZERO GeometryReaders
struct FanqieParagraphView: UIViewRepresentable {
    let text: String
    let fontOption: ReaderFontOption
    let fontSize: CGFloat
    let lineSpacing: CGFloat
    let firstLineIndent: Bool
    let paperTheme: ReaderPaperTheme
    let commentCount: Int
    let showCommentBubble: Bool
    let scrollTagID: String
    let onTapComment: () -> Void
    let onTapBody: () -> Void

    private static let pillImageCache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 400
        return c
    }()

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
        tv.accessibilityIdentifier = scrollTagID

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.cancelsTouchesInView = false
        tv.addGestureRecognizer(tap)

        applyContent(to: tv, coordinator: context.coordinator)
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        context.coordinator.parent = self
        if uiView.accessibilityIdentifier != scrollTagID {
            uiView.accessibilityIdentifier = scrollTagID
        }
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
        "\(text.hashValue)|\(fontOption.rawValue)|\(fontSize)|\(lineSpacing)|\(firstLineIndent)|\(paperTheme.rawValue)|\(showCommentBubble ? commentCount : 0)"
    }

    private func applyContent(to tv: UITextView, coordinator: Coordinator) {
        coordinator.lastRenderKey = renderKey

        let font = fontOption.uiFont(size: fontSize, weight: .regular)
        let textColor = paperTheme.textUI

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
                .kern: 0.3
            ]
        )

        if showCommentBubble && commentCount > 0 {
            let countStr = ReaderTheme.formatCount(commentCount)
            let pillImage = Self.cachedOutlinedCommentPill(text: countStr, paperTheme: paperTheme)
            let spacer = NSAttributedString(
                string: "\u{2003}\u{200A}",
                attributes: [.font: UIFont.systemFont(ofSize: max(10, fontSize * 0.55)), .paragraphStyle: style]
            )
            attributed.append(spacer)

            let attachment = NSTextAttachment()
            attachment.image = pillImage
            let yOffset = (font.capHeight - pillImage.size.height) / 2.0 + 0.5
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

    private static func cachedOutlinedCommentPill(text: String, paperTheme: ReaderPaperTheme) -> UIImage {
        let cacheKey = "\(text)|\(paperTheme.rawValue)" as NSString
        if let hit = pillImageCache.object(forKey: cacheKey) {
            return hit
        }
        let isDark = paperTheme.isDark
        let borderColor = isDark
            ? UIColor.white.withAlphaComponent(0.20)
            : paperTheme.mutedUI.withAlphaComponent(0.36)
        let fillColor = isDark
            ? UIColor.white.withAlphaComponent(0.03)
            : UIColor.black.withAlphaComponent(0.025)
        let fgColor = isDark
            ? UIColor(white: 0.62, alpha: 1.0)
            : paperTheme.mutedUI

        let labelFont = UIFont.monospacedDigitSystemFont(ofSize: 11.0, weight: .regular)
        let textSize = (text as NSString).size(withAttributes: [.font: labelFont])
        let iconCfg = UIImage.SymbolConfiguration(pointSize: 10.0, weight: .regular)
        let iconImg = UIImage(systemName: "message", withConfiguration: iconCfg)?
            .withTintColor(fgColor, renderingMode: .alwaysOriginal)

        let padH: CGFloat = 7.5
        let iconW: CGFloat = iconImg != nil ? 12.0 : 0
        let gap: CGFloat = iconImg != nil ? 3.5 : 0
        let pillH: CGFloat = 20.0
        let strokeW: CGFloat = 0.85
        let pillW: CGFloat = ceil(padH + iconW + gap + textSize.width + padH)
        let size = CGSize(width: pillW, height: pillH)

        let format = UIGraphicsImageRendererFormat.default()
        format.opaque = false
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        let img = renderer.image { _ in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: strokeW / 2, dy: strokeW / 2)
            let path = UIBezierPath(roundedRect: rect, cornerRadius: rect.height / 2.0)
            fillColor.setFill()
            path.fill()
            borderColor.setStroke()
            path.lineWidth = strokeW
            path.stroke()

            var drawX = padH
            if let iconImg {
                let ih: CGFloat = 11.0
                iconImg.draw(in: CGRect(x: drawX, y: (pillH - ih) / 2.0 + 0.3, width: iconW, height: ih))
                drawX += iconW + gap
            }
            (text as NSString).draw(
                at: CGPoint(x: drawX, y: (pillH - textSize.height) / 2.0),
                withAttributes: [.font: labelFont, .foregroundColor: fgColor]
            )
        }
        pillImageCache.setObject(img, forKey: cacheKey)
        return img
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
