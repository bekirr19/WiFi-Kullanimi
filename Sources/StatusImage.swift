import AppKit

enum StatusImage {
    /// The app's own menu bar symbol: a gauge, so it isn't mistaken for the system Wi-Fi icon.
    static func symbol() -> NSImage? {
        let image = NSImage(systemSymbolName: "gauge.with.dots.needle.67percent", accessibilityDescription: "Wi-Fi Kullanımı")
        return image?.withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14, weight: .regular))
    }

    /// Draws the chosen parts side by side (icon, upload-over-download speed,
    /// today's total, CPU temperature) as one template image that follows the
    /// menu bar's appearance.
    static func compose(icon: Bool, speed: (down: String, up: String)?, today: String?, temperature: String?) -> NSImage {
        let height = NSStatusBar.system.thickness
        let gap: CGFloat = 5
        var parts: [(width: CGFloat, draw: (CGFloat) -> Void)] = []

        if icon, let symbol = symbol() {
            parts.append((ceil(symbol.size.width), { x in
                symbol.draw(in: NSRect(x: x, y: (height - symbol.size.height) / 2,
                                       width: symbol.size.width, height: symbol.size.height))
            }))
        }

        if let speed {
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold),
                .foregroundColor: NSColor.black,
            ]
            let upLine = NSAttributedString(string: "↑ " + speed.up, attributes: attributes)
            let downLine = NSAttributedString(string: "↓ " + speed.down, attributes: attributes)
            // Fixed minimum width so the menu bar doesn't jiggle as numbers change.
            let widest = NSAttributedString(string: "↓ 888,8 KB", attributes: attributes)
            let width = ceil(max(widest.size().width, upLine.size().width, downLine.size().width))
            let lineHeight = upLine.size().height
            parts.append((width, { x in
                upLine.draw(at: NSPoint(x: x, y: height / 2 + (height / 2 - lineHeight) / 2 - 0.5))
                downLine.draw(at: NSPoint(x: x, y: (height / 2 - lineHeight) / 2 + 0.5))
            }))
        }

        for label in [today, temperature].compactMap({ $0 }) {
            let text = NSAttributedString(string: label, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular),
                .foregroundColor: NSColor.black,
            ])
            let size = text.size()
            parts.append((ceil(size.width), { x in
                text.draw(at: NSPoint(x: x, y: (height - size.height) / 2))
            }))
        }

        let width = parts.reduce(0) { $0 + $1.width } + gap * CGFloat(max(parts.count - 1, 0))
        let image = NSImage(size: NSSize(width: max(width, 1), height: height), flipped: false) { _ in
            var x: CGFloat = 0
            for part in parts {
                part.draw(x)
                x += part.width + gap
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
