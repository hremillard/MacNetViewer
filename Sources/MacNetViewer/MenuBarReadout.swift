import AppKit

/// One template image keeps the symbol and both rows inside the same clickable
/// status button. macOS supplies the correct tint for the menu bar background.
struct MenuBarReadout: Equatable {
    let symbol: String
    let status: String
    let download: String
    let upload: String
    let showSpeeds: Bool

    var summary: String {
        guard status == "Live" else { return status }
        return "Download \(download), upload \(upload)"
    }

    func image() -> NSImage? {
        let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        guard showSpeeds else { return icon }

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium),
            .foregroundColor: NSColor.black
        ]
        // Reserve the widest normal rate even when idle, so adjacent items stay put.
        let textWidth = ceil(("88.8 MB/s" as NSString).size(withAttributes: attributes).width)
        let size = NSSize(width: 34 + textWidth, height: 20)
        let image = NSImage(size: size, flipped: false) { rect in
            if let icon {
                let scale = min(18 / icon.size.width, 16 / icon.size.height)
                let width = icon.size.width * scale, height = icon.size.height * scale
                icon.draw(in: NSRect(x: (18 - width) / 2, y: (20 - height) / 2, width: width, height: height))
            }
            func draw(_ text: String, right: CGFloat, center: CGFloat) {
                let label = text as NSString
                let bounds = label.size(withAttributes: attributes)
                label.draw(at: NSPoint(x: right - bounds.width, y: center - bounds.height / 2),
                           withAttributes: attributes)
            }
            if status == "Live" {
                draw("↓", right: 31, center: 15)
                draw(download, right: rect.maxX, center: 15)
                draw("↑", right: 31, center: 5)
                draw(upload, right: rect.maxX, center: 5)
            } else {
                draw(status, right: rect.maxX, center: 10)
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
