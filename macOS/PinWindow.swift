import AppKit

final class PinWindow: NSPanel, NSWindowDelegate {
    private weak var owner: SnipLite?

    init(bitmap: NSBitmapImageRep, position: CGRect, owner: SnipLite) {
        self.owner = owner
        let area = (NSScreen.screens.first { $0.frame.intersects(position) } ?? NSScreen.main)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 1024, height: 720)
        let width = min(area.width, max(28, position.width))
        let height = width * CGFloat(bitmap.pixelsHigh) / CGFloat(bitmap.pixelsWide)
        let longImage = height > area.height * 0.86
        let visible = CGSize(width: width, height: longImage ? area.height * 0.78 : height)
        let origin = CGPoint(x: max(area.minX, min(position.minX, area.maxX - visible.width)),
                             y: max(area.minY, min(position.maxY - visible.height, area.maxY - visible.height)))
        let frame = CGRect(origin: origin, size: visible)
        super.init(contentRect: frame, styleMask: [.borderless, .resizable], backing: .buffered, defer: false)
        let view = PinView(frame: CGRect(x: 0, y: 0, width: width, height: height), bitmap: bitmap, owner: owner)
        if longImage {
            let scroll = NSScrollView(frame: CGRect(origin: .zero, size: visible))
            scroll.hasVerticalScroller = true
            scroll.verticalScrollElasticity = .none
            scroll.allowsMagnification = true
            scroll.minMagnification = 0.2
            scroll.maxMagnification = 3
            view.autoresizingMask = []
            scroll.documentView = view
            contentView = scroll
            scroll.contentView.scroll(to: CGPoint(x: 0, y: height - scroll.contentSize.height))
            scroll.reflectScrolledClipView(scroll.contentView)
        } else {
            contentView = view
            contentAspectRatio = visible
        }
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        level = .floating
        isMovableByWindowBackground = true
        isExcludedFromWindowsMenu = true
        delegate = self
        makeFirstResponder(view)
    }

    override var canBecomeKey: Bool { true }
    func windowWillClose(_ notification: Notification) { owner?.removePin(self) }
}

private final class PinView: NSImageView {
    private let bitmap: NSBitmapImageRep
    private weak var owner: SnipLite?

    init(frame: CGRect, bitmap: NSBitmapImageRep, owner: SnipLite) {
        self.bitmap = bitmap
        self.owner = owner
        super.init(frame: frame)
        let picture = NSImage(size: frame.size)
        picture.addRepresentation(bitmap)
        image = picture
        imageScaling = .scaleAxesIndependently
        autoresizingMask = [.width, .height]
        setAccessibilityLabel("截图贴图")
        let options = NSMenu()
        for (label, action) in [("复制", #selector(copyImage)), ("保存…", #selector(save)),
                                ("切换置顶", #selector(toggleTop)), ("关闭", #selector(close))] {
            options.addItem(withTitle: label, action: action, keyEquivalent: "").target = self
        }
        menu = options
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { close() }
        else { window?.performDrag(with: event) }
    }

    override func scrollWheel(with event: NSEvent) {
        if let scroll = enclosingScrollView {
            if event.modifierFlags.contains(.option) {
                let scale = exp(max(-2, min(2, event.scrollingDeltaY * 0.045)))
                let point = convert(event.locationInWindow, from: nil)
                let zoom = min(scroll.maxMagnification, max(scroll.minMagnification, scroll.magnification * scale))
                scroll.setMagnification(zoom, centeredAt: point)
            } else { scroll.scrollWheel(with: event) }
            return
        }
        guard let window, let screen = window.screen else { return }
        let frame = window.frame
        let size = screen.visibleFrame.size
        let maxScale = min(size.width / frame.width, size.height / frame.height)
        let minScale = min(1, 28 / min(frame.width, frame.height))
        let scale = max(minScale, min(maxScale, exp(max(-2, min(2, event.scrollingDeltaY * 0.045)))))
        let pointer = NSEvent.mouseLocation
        let origin = CGPoint(x: pointer.x - (pointer.x - frame.minX) * scale,
                             y: pointer.y - (pointer.y - frame.minY) * scale)
        window.setFrame(CGRect(origin: origin, size: CGSize(width: frame.width * scale, height: frame.height * scale)), display: true)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { close(); return }
        if event.modifierFlags.contains(.command) {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c": copyImage()
            case "s": save()
            case "w": close()
            default: super.keyDown(with: event)
            }
        } else { super.keyDown(with: event) }
    }

    @objc private func copyImage() {
        guard let png = bitmap.representation(using: .png, properties: [:]) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(png, forType: .png)
    }

    @objc private func save() { owner?.save(bitmap) }
    @objc private func close() { window?.close() }
    @objc private func toggleTop() {
        guard let window else { return }
        window.level = window.level == .floating ? .normal : .floating
    }
}
