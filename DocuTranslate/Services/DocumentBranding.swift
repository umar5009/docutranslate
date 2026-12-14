import UIKit

struct DocumentWatermarkLayout {
    var fontSize: CGFloat
    var banner: CGRect
    var close: CGRect
}

enum DocumentBranding {
    static let tag = "Processed by DocuTranslate"
    static let angleDegrees: CGFloat = -32

    static func apply(_ images: [UIImage], to document: TranslatedDocument) -> [UIImage] {
        guard document.showsBrandingTag, !images.isEmpty else { return images }
        return images.map(stamp)
    }

    static func layout(for size: CGSize) -> DocumentWatermarkLayout {
        let fontSize = max(18, min(size.width, size.height) * 0.055)
        let side: CGFloat = 36
        let close = CGRect(x: max(8, size.width - side - 12), y: 12, width: side, height: side)
        let banner = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        return DocumentWatermarkLayout(fontSize: fontSize, banner: banner, close: close)
    }

    static func fontSize(for canvasSize: CGSize) -> CGFloat {
        layout(for: canvasSize).fontSize
    }

    static func bottomInset(for size: CGSize) -> CGFloat {
        _ = size
        return 0
    }

    static func stamp(_ image: UIImage) -> UIImage {
        let size = image.size
        guard size.width > 1, size.height > 1 else { return image }
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            image.draw(in: CGRect(origin: .zero, size: size))
            drawDiagonalGlass(in: renderer.cgContext, size: size)
        }
    }

    private static func drawDiagonalGlass(in context: CGContext, size: CGSize) {
        let fontSize = max(22, min(size.width, size.height) * 0.058)
        let font = UIFont.systemFont(ofSize: fontSize, weight: .semibold)
        let text = tag as NSString
        let textSize = text.size(withAttributes: [.font: font])
        let stepX = textSize.width + fontSize * 1.4
        let stepY = textSize.height + fontSize * 2.8
        let span = hypot(size.width, size.height)

        let glow = NSShadow()
        glow.shadowColor = UIColor.white.withAlphaComponent(0.95)
        glow.shadowBlurRadius = fontSize * 0.55
        glow.shadowOffset = .zero
        let glass: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: UIColor(white: 0.15, alpha: 0.20),
            .strokeColor: UIColor.white.withAlphaComponent(0.72),
            .strokeWidth: -1.2,
            .shadow: glow
        ]

        context.saveGState()
        context.translateBy(x: size.width / 2, y: size.height / 2)
        context.rotate(by: angleDegrees * .pi / 180)
        var row = 0
        var y = -span
        while y < span {
            var x = -span
            let shift = row.isMultiple(of: 2) ? 0 : stepX / 2
            while x < span {
                text.draw(at: CGPoint(x: x + shift, y: y), withAttributes: glass)
                x += stepX
            }
            y += stepY
            row += 1
        }
        context.restoreGState()
    }

    static func textFooter(for document: TranslatedDocument) -> String? {
        document.showsBrandingTag ? tag : nil
    }
}
