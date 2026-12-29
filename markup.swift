// Quick markup: arrow, box, text, black out. Done saves a new copy next to the original.
import AppKit

enum Tool: Int { case arrow, box, text, blackout }

struct Mark {
    let tool: Tool
    var from: NSPoint, to: NSPoint   // in image pixels, from the bottom left
    let line: CGFloat
    var text = ""
    /// Text height goes with the line width, so both look the same size on any screenshot.
    static func font(_ line: CGFloat) -> NSFont { .systemFont(ofSize: line * 5.5, weight: .bold) }
    var words: NSAttributedString {
        NSAttributedString(string: text, attributes: [.font: Self.font(line), .foregroundColor: NSColor.systemRed])
    }
    var rect: NSRect { NSRect(x: min(from.x, to.x), y: min(from.y, to.y), width: abs(to.x - from.x), height: abs(to.y - from.y)) }

    func draw(_ c: CGContext) {
        c.saveGState()
        defer { c.restoreGState() }
        switch tool {
        case .blackout:
            // Whole pixels and no soft edges, so nothing shows through.
            c.setShouldAntialias(false)
            c.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            c.fill(rect.integral)
        case .text:
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
            words.draw(at: from)
            NSGraphicsContext.restoreGraphicsState()
        case .box:
            c.setStrokeColor(NSColor.systemRed.cgColor)
            c.setLineWidth(line)
            c.setLineJoin(.round)
            c.stroke(rect)
        case .arrow:
            let angle = atan2(to.y - from.y, to.x - from.x), length = hypot(to.x - from.x, to.y - from.y)
            let head = min(line * 5, length)
            c.setFillColor(NSColor.systemRed.cgColor)
            c.setStrokeColor(NSColor.systemRed.cgColor)
            c.setLineWidth(line)
            c.setLineCap(.round)
            c.move(to: from)
            c.addLine(to: NSPoint(x: to.x - cos(angle) * head * 0.8, y: to.y - sin(angle) * head * 0.8))
            c.strokePath()
            c.move(to: to)
            for side in [0.45, -0.45] {
                c.addLine(to: NSPoint(x: to.x - cos(angle + side) * head, y: to.y - sin(angle + side) * head))
            }
            c.closePath()
            c.fillPath()
        }
    }
}

final class Canvas: NSView, NSTextFieldDelegate {
    let image: CGImage
    var tool = Tool.arrow { didSet { finishText() } }
    private(set) var typing: NSTextField?
    private(set) var marks: [Mark] = []
    private var current: Mark?

    init(image: CGImage) { self.image = image; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private var scale: CGFloat { min(bounds.width / CGFloat(image.width), bounds.height / CGFloat(image.height)) }
    private var frameOfImage: NSRect {
        let w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
        return NSRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
    }
    private func pixel(_ event: NSEvent) -> NSPoint {
        let p = convert(event.locationInWindow, from: nil), f = frameOfImage
        return NSPoint(x: min(max((p.x - f.minX) / scale, 0), CGFloat(image.width)),
                       y: min(max((p.y - f.minY) / scale, 0), CGFloat(image.height)))
    }

    override func draw(_ dirty: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        let f = frameOfImage
        c.interpolationQuality = .high
        c.draw(image, in: f)
        c.clip(to: f)
        c.translateBy(x: f.minX, y: f.minY)
        c.scaleBy(x: scale, y: scale)
        (marks + [current].compactMap { $0 }).forEach { $0.draw(c) }
    }

    override func mouseDown(with event: NSEvent) {
        if typing != nil { return finishText() }   // a click elsewhere finishes the words being typed
        if tool == .text { return startText(convert(event.locationInWindow, from: nil)) }
        let p = pixel(event)
        current = Mark(tool: tool, from: p, to: p, line: 4 / max(scale, 0.01))
    }
    override func mouseDragged(with event: NSEvent) { current?.to = pixel(event); needsDisplay = true }
    override func mouseUp(with event: NSEvent) {
        if let mark = current, hypot(mark.to.x - mark.from.x, mark.to.y - mark.from.y) * scale > 4 { marks.append(mark) }
        current = nil
        needsDisplay = true
    }
    private func startText(_ p: NSPoint) {
        let field = NSTextField(string: "")
        field.font = Mark.font(4)
        field.textColor = .systemRed
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.placeholderString = "Type here"
        field.delegate = self
        field.sizeToFit()
        let f = frameOfImage
        let y = min(max(p.y - field.frame.height / 2, f.minY), max(f.maxY - field.frame.height, f.minY))
        field.setFrameOrigin(NSPoint(x: min(max(p.x, f.minX), f.maxX - 20), y: y))
        addSubview(field)
        typing = field
        fitText()
        window?.makeFirstResponder(field)
    }
    /// Grows the field with the words, sliding left at the right edge so they stay on the screenshot.
    private func fitText() {
        guard let field = typing else { return }
        let text = field.stringValue.isEmpty ? field.placeholderString! : field.stringValue
        let width = ceil((text as NSString).size(withAttributes: [.font: field.font!]).width) + 12
        let f = frameOfImage
        field.frame = NSRect(x: max(min(field.frame.minX, f.maxX - width), f.minX), y: field.frame.minY,
                             width: width, height: field.frame.height)
    }
    func finishText(keep: Bool = true) {
        guard let field = typing else { return }
        typing = nil
        let text = field.stringValue.trimmingCharacters(in: .whitespaces), f = frameOfImage
        if keep, !text.isEmpty {
            // 2 points is the field's own inset.
            let at = NSPoint(x: (field.frame.minX + 2 - f.minX) / scale, y: (field.frame.minY - f.minY) / scale)
            marks.append(Mark(tool: .text, from: at, to: at, line: 4 / max(scale, 0.01), text: text))
        }
        field.removeFromSuperview()
        window?.makeFirstResponder(self)
        needsDisplay = true
    }
    func controlTextDidChange(_ note: Notification) { fitText() }
    func control(_ c: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
        switch command {
        case #selector(NSResponder.insertNewline): finishText()
        case #selector(NSResponder.cancelOperation): finishText(keep: false)
        default: return false
        }
        return true
    }
    override func setFrameSize(_ size: NSSize) {
        if size != frame.size { finishText() }
        super.setFrameSize(size)
        needsDisplay = true
    }

    func undo() {
        if typing != nil { return finishText(keep: false) }
        _ = marks.popLast()
        needsDisplay = true
    }

    /// A new flat picture at full size, with the marks painted in. `points` keeps a Retina screenshot's size.
    func png(points: NSSize) -> Data? {
        let own = image.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil }
        guard let c = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: own ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        marks.forEach { $0.draw(c) }
        guard let flat = c.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: flat)
        rep.size = points
        return rep.representation(using: .png, properties: [:])
    }
}

final class MarkupWindow: NSWindow, NSWindowDelegate {
    private static var open: Set<MarkupWindow> = []
    let canvas: Canvas
    private let source: URL, points: NSSize
    private let onSaved: () -> Void

    static func canOpen(_ url: URL) -> Bool { ["png", "jpg", "jpeg", "heic", "tiff"].contains(url.pathExtension.lowercased()) }

    init?(_ url: URL, onSaved: @escaping () -> Void) {
        guard let picture = NSImage(contentsOf: url),
              let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        canvas = Canvas(image: image)
        source = url
        points = picture.size
        self.onSaved = onSaved
        let area = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1200, height: 800)
        let fit = min(1, area.width * 0.8 / points.width, (area.height * 0.85 - 52) / points.height)
        super.init(contentRect: NSRect(x: 0, y: 0, width: max(points.width * fit, 480), height: max(points.height * fit, 200) + 52),
                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        title = "Mark up"
        isReleasedWhenClosed = false
        delegate = self
        minSize = NSSize(width: 480, height: 280)

        let tools = NSSegmentedControl(labels: ["Arrow", "Box", "Text", "Black out"], trackingMode: .selectOne,
                                       target: self, action: #selector(pick))
        tools.selectedSegment = 0
        let undo = NSButton(title: "Undo", target: self, action: #selector(undoMark))
        undo.keyEquivalent = "z"
        undo.keyEquivalentModifierMask = .command
        let done = NSButton(title: "Done", target: self, action: #selector(save))
        done.keyEquivalent = "\r"
        let bar = NSStackView(views: [tools, undo, NSView(), done])
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        let root = NSView()
        for v in [bar, canvas] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: root.topAnchor), bar.heightAnchor.constraint(equalToConstant: 52),
            bar.leadingAnchor.constraint(equalTo: root.leadingAnchor), bar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            canvas.topAnchor.constraint(equalTo: bar.bottomAnchor), canvas.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            canvas.leadingAnchor.constraint(equalTo: root.leadingAnchor), canvas.trailingAnchor.constraint(equalTo: root.trailingAnchor)
        ])
        contentView = root
        center()
        Self.open.insert(self)
    }

    override func cancelOperation(_ sender: Any?) { close() }
    func windowWillClose(_ note: Notification) { Self.open.remove(self) }
    @objc private func pick(_ s: NSSegmentedControl) { canvas.tool = Tool(rawValue: s.selectedSegment) ?? .arrow }
    @objc private func undoMark() { canvas.undo() }

    @objc func save() {
        canvas.finishText()
        guard !canvas.marks.isEmpty else { return close() }
        let folder = source.deletingLastPathComponent(), base = source.deletingPathExtension().lastPathComponent
        var target = folder.appendingPathComponent("\(base) marked.png"), n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent("\(base) marked \(n).png"); n += 1
        }
        do {
            guard let data = canvas.png(points: points) else { throw CocoaError(.fileWriteUnknown) }
            try data.write(to: target, options: .withoutOverwriting)
            close()
            onSaved()
        } catch { NSAlert(error: error).beginSheetModal(for: self) }
    }
}
