import AppKit

private enum Tool: Int, CaseIterable {
    case selection, rectangle, ellipse, arrow, pen, text, number

    var label: String { ["选区", "矩形", "椭圆", "箭头", "画笔", "文字", "序号"][rawValue] }
    var icon: String { ["cursorarrow", "rectangle", "circle", "arrow.up.right", "pencil", "textformat", "number.circle"][rawValue] }
}

private struct Mark {
    let tool: Tool
    let points: [CGPoint]
    let color: NSColor
    let width: CGFloat
    var text = ""

    func draw() {
        guard let first = points.first, let last = points.last else { return }
        color.setStroke()
        color.setFill()
        let path = NSBezierPath()
        path.lineWidth = width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        let box = rectBetween(first, last)
        switch tool {
        case .rectangle: path.appendRect(box)
        case .ellipse: path.appendOval(in: box)
        case .arrow:
            let angle = atan2(last.y - first.y, last.x - first.x)
            let head = min(max(10, width * 4), hypot(last.x - first.x, last.y - first.y))
            path.move(to: first)
            path.line(to: last)
            for side in [-0.5, 0.5] {
                path.move(to: last)
                path.line(to: CGPoint(x: last.x - head * cos(angle + side), y: last.y - head * sin(angle + side)))
            }
        case .pen:
            path.move(to: first)
            for point in points.dropFirst() { path.line(to: point) }
        case .text:
            (text as NSString).draw(at: first, withAttributes: [
                .font: NSFont.systemFont(ofSize: width), .foregroundColor: color
            ])
        case .number:
            let font = NSFont.boldSystemFont(ofSize: max(13, width * 3))
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
            let label = text as NSString
            let size = label.size(withAttributes: attributes)
            let radius = max(size.width, size.height) / 2 + 4
            NSBezierPath(ovalIn: CGRect(x: first.x - radius, y: first.y - radius,
                                       width: radius * 2, height: radius * 2)).fill()
            if color == .white || color == .systemYellow {
                label.draw(at: CGPoint(x: first.x - size.width / 2, y: first.y - size.height / 2),
                           withAttributes: [.font: font, .foregroundColor: NSColor.black])
            } else {
                label.draw(at: CGPoint(x: first.x - size.width / 2, y: first.y - size.height / 2), withAttributes: attributes)
            }
        case .selection: break
        }
        path.stroke()
    }
}

private func rectBetween(_ a: CGPoint, _ b: CGPoint) -> CGRect {
    CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
}

final class CaptureView: NSView, NSTextFieldDelegate {
    private enum Drag { case new, move, resize(CGPoint), draw }

    private let image: CGImage
    private let background: NSImage
    private let windowFrames: [CGRect]
    private let captureAgain: () async throws -> CGImage
    private weak var owner: SnipLite?
    private let toolbar = NSStackView()
    private let styles = NSStackView()
    private var toolButtons: [NSButton] = []
    private var paletteButtons: [NSButton] = []
    private var sizes: NSSegmentedControl!
    private let palette: [NSColor] = [.systemRed, .systemOrange, .systemYellow, .systemGreen, .systemBlue, .white, .black]
    private var selectedColor = 0
    private var selectedSize = 0
    private var tool = Tool.selection
    private var selection = CGRect.zero
    private var hover = CGRect.zero
    private var original = CGRect.zero
    private var markOffset = CGPoint.zero
    private var originalOffset = CGPoint.zero
    private var start = CGPoint.zero
    private var points: [CGPoint] = []
    private var marks: [Mark] = []
    private var drag: Drag?
    private var field: NSTextField?
    private var tracking: NSTrackingArea?
    private let accent = NSColor(srgbRed: 0.20, green: 0.63, blue: 1, alpha: 1)

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(size: CGSize, image: CGImage, windowFrames: [CGRect], owner: SnipLite,
         captureAgain: @escaping () async throws -> CGImage) {
        self.captureAgain = captureAgain
        self.image = image
        background = NSImage(cgImage: image, size: size)
        self.windowFrames = windowFrames
        self.owner = owner
        super.init(frame: CGRect(origin: .zero, size: size))
        setAccessibilityLabel("截图选区")
        configureToolbar()
    }

    required init?(coder: NSCoder) { nil }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseMoved, .mouseEnteredAndExited, .cursorUpdate],
                                 owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
        super.updateTrackingAreas()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
        if let window {
            let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            if bounds.contains(point) { updateHover(point) }
        }
    }

    private func configureToolbar() {
        for stack in [toolbar, styles] {
            stack.orientation = .horizontal
            stack.alignment = .centerY
            stack.spacing = 2
            stack.edgeInsets = NSEdgeInsets(top: 4, left: 5, bottom: 4, right: 5)
            stack.wantsLayer = true
            stack.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            stack.layer?.cornerRadius = 8
            stack.layer?.shadowOpacity = 0.35
            stack.layer?.shadowRadius = 7
            stack.layer?.shadowOffset = CGSize(width: 0, height: -2)
            stack.isHidden = true
            addSubview(stack)
        }
        for tool in Tool.allCases {
            let button = icon(tool.icon, label: tool.label, action: #selector(selectTool(_:)))
            button.tag = tool.rawValue
            toolbar.addArrangedSubview(button)
            toolButtons.append(button)
        }
        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        separator.widthAnchor.constraint(equalToConstant: 1).isActive = true
        separator.heightAnchor.constraint(equalToConstant: 18).isActive = true
        toolbar.addArrangedSubview(separator)
        for (symbol, label, action) in [
            ("arrow.uturn.backward", "撤销", #selector(undo)),
            ("scroll", "滚动截图", #selector(startScrolling)),
            ("pin", "固定到桌面", #selector(pin)),
            ("square.and.arrow.down", "保存 PNG（⌘S）", #selector(save)),
            ("xmark", "取消（Esc）", #selector(cancel)),
            ("checkmark", "复制（⏎ / ⌘C）", #selector(copyResult))
        ] {
            let button = icon(symbol, label: label, action: action)
            if symbol == "checkmark" { button.contentTintColor = .systemBlue }
            toolbar.addArrangedSubview(button)
        }
        for (index, color) in palette.enumerated() {
            let labels = ["红色", "橙色", "黄色", "绿色", "蓝色", "白色", "黑色"]
            let button = icon("circle.fill", label: labels[index], action: #selector(changeColor(_:)))
            button.tag = index
            button.contentTintColor = color
            styles.addArrangedSubview(button)
            paletteButtons.append(button)
        }
        sizes = NSSegmentedControl(labels: ["细", "中", "粗"], trackingMode: .selectOne, target: self,
                                   action: #selector(changeSize(_:)))
        styles.addArrangedSubview(sizes)
        refreshStyle()
    }

    private func icon(_ symbol: String, label: String, action: Selector) -> NSButton {
        let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage(),
                              target: self, action: action)
        button.bezelStyle = .regularSquare
        button.isBordered = false
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 29).isActive = true
        button.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return button
    }

    private func refreshStyle() {
        for (i, button) in toolButtons.enumerated() {
            button.contentTintColor = i == tool.rawValue ? .systemBlue : .labelColor
        }
        for (i, button) in paletteButtons.enumerated() {
            button.image = NSImage(systemSymbolName: i == selectedColor ? "largecircle.fill.circle" : "circle.fill",
                                   accessibilityDescription: button.toolTip)
        }
        let labels = tool == .text ? ["小", "中", "大"] : ["细", "中", "粗"]
        for (i, label) in labels.enumerated() { sizes.setLabel(label, forSegment: i) }
        sizes.selectedSegment = selectedSize
        placeToolbar()
    }

    @objc private func changeColor(_ sender: NSButton) {
        selectedColor = sender.tag
        UserDefaults.standard.set(selectedColor, forKey: "color-\(tool.rawValue)")
        refreshStyle()
    }

    @objc private func changeSize(_ sender: NSSegmentedControl) {
        selectedSize = sender.selectedSegment
        UserDefaults.standard.set(selectedSize, forKey: "size-\(tool.rawValue)")
    }

    @objc private func selectTool(_ button: NSButton) {
        finishText(commit: true)
        tool = Tool(rawValue: button.tag) ?? .selection
        let defaults = UserDefaults.standard
        selectedColor = min(max(0, defaults.integer(forKey: "color-\(tool.rawValue)")), palette.count - 1)
        selectedSize = min(max(0, defaults.object(forKey: "size-\(tool.rawValue)") as? Int ?? 1), 2)
        window?.makeFirstResponder(self)
        refreshStyle()
    }

    private func placeToolbar() {
        let visible = selection.width >= 3 && selection.height >= 3 && drag == nil
        toolbar.isHidden = !visible
        styles.isHidden = !visible || tool == .selection
        guard visible else { return }
        let size = toolbar.fittingSize
        let styleSize = styles.isHidden ? .zero : styles.fittingSize
        let spacing: CGFloat = styles.isHidden ? 0 : styleSize.height + 4
        let y = selection.maxY + size.height + spacing + 8 < bounds.maxY
            ? selection.maxY + 7 : max(4, selection.minY - size.height - spacing - 7)
        let x = max(4, min(selection.maxX - size.width, bounds.maxX - size.width - 4))
        toolbar.frame = CGRect(origin: CGPoint(x: x, y: y), size: size)
        styles.frame = CGRect(origin: CGPoint(x: x, y: y + size.height + 4), size: styleSize)
    }

    private func updateHover(_ point: CGPoint) {
        guard selection.isEmpty, drag == nil else { return }
        hover = windowFrames.first { $0.contains(point) }?.intersection(bounds) ?? .zero
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        updateHover(convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        hover = .zero
        needsDisplay = true
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    override func draw(_ dirtyRect: NSRect) {
        background.draw(in: bounds, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
        let active = selection.isEmpty && drag == nil ? hover : selection
        NSColor.black.withAlphaComponent(0.43).setFill()
        let shade = NSBezierPath(rect: bounds)
        shade.appendRect(active)
        shade.windingRule = .evenOdd
        shade.fill()
        guard !active.isEmpty else {
            let label = "拖动框选 · 点击选择窗口 · Esc 取消" as NSString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.white
            ]
            let size = label.size(withAttributes: attributes)
            let badge = CGRect(x: (bounds.width - size.width) / 2 - 12, y: 36, width: size.width + 24, height: size.height + 14)
            NSColor.black.withAlphaComponent(0.67).setFill()
            NSBezierPath(roundedRect: badge, xRadius: 7, yRadius: 7).fill()
            label.draw(at: CGPoint(x: badge.minX + 12, y: badge.minY + 7), withAttributes: attributes)
            return
        }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: selection).addClip()
        drawMarks()
        NSGraphicsContext.restoreGraphicsState()
        accent.setStroke()
        NSBezierPath(rect: active.insetBy(dx: 0.5, dy: 0.5)).stroke()
        if !selection.isEmpty, drag == nil {
            for point in handles {
                NSColor.white.setFill()
                let dot = NSBezierPath(ovalIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6))
                dot.fill()
                dot.stroke()
            }
        }
        let pixels = pixelRect(active)
        let label = "\(Int(pixels.width)) × \(Int(pixels.height))" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white
        ]
        let size = label.size(withAttributes: attributes)
        let badge = CGRect(x: max(2, min(active.minX, bounds.maxX - size.width - 13)),
                           y: active.minY >= 24 ? active.minY - 22 : active.minY + 4,
                           width: size.width + 10, height: size.height + 5)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: badge, xRadius: 4, yRadius: 4).fill()
        label.draw(at: CGPoint(x: badge.minX + 5, y: badge.minY + 2), withAttributes: attributes)
    }

    private func drawMarks() {
        NSGraphicsContext.saveGraphicsState()
        let translation = NSAffineTransform()
        translation.translateX(by: markOffset.x, yBy: markOffset.y)
        translation.concat()
        for mark in marks { mark.draw() }
        if case .draw = drag { makeMark(points).draw() }
        NSGraphicsContext.restoreGraphicsState()
    }

    private var handles: [CGPoint] {
        [CGPoint(x: selection.minX, y: selection.minY), CGPoint(x: selection.midX, y: selection.minY),
         CGPoint(x: selection.maxX, y: selection.minY), CGPoint(x: selection.minX, y: selection.midY),
         CGPoint(x: selection.maxX, y: selection.midY), CGPoint(x: selection.minX, y: selection.maxY),
         CGPoint(x: selection.midX, y: selection.maxY), CGPoint(x: selection.maxX, y: selection.maxY)]
    }

    func resetSelection() {
        finishText(commit: false)
        selection = .zero
        marks.removeAll()
        markOffset = .zero
        hover = .zero
        placeToolbar()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        finishText(commit: true)
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        if event.clickCount == 2, tool == .selection, selection.contains(point) {
            copyResult()
            return
        }
        start = point
        original = selection
        originalOffset = markOffset
        if !selection.isEmpty, let handle = handles.first(where: { hypot($0.x - point.x, $0.y - point.y) <= 7 }) {
            drag = .resize(handle)
        } else if selection.contains(point) {
            switch tool {
            case .selection: drag = .move
            case .text: beginText(at: point); return
            case .number:
                var mark = makeMark([point])
                mark.text = String(marks.filter { $0.tool == .number }.count + 1)
                marks.append(mark)
                needsDisplay = true
                return
            default:
                points = [point, point]
                drag = .draw
            }
        } else {
            resetSelection()
            owner?.focusSelection(in: self)
            tool = .selection
            refreshStyle()
            drag = .new
        }
        placeToolbar()
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let drag else { return }
        let raw = convert(event.locationInWindow, from: nil)
        let p = CGPoint(x: min(max(0, raw.x), bounds.maxX), y: min(max(0, raw.y), bounds.maxY))
        switch drag {
        case .new:
            selection = rectBetween(start, p)
        case .move:
            let dx = min(max(p.x - start.x, -original.minX), bounds.maxX - original.maxX)
            let dy = min(max(p.y - start.y, -original.minY), bounds.maxY - original.maxY)
            selection = original.offsetBy(dx: dx, dy: dy)
            markOffset = CGPoint(x: originalOffset.x + dx, y: originalOffset.y + dy)
        case .resize(let handle):
            let left = handle.x == original.minX ? min(p.x, original.maxX - 3) : original.minX
            let right = handle.x == original.maxX ? max(p.x, original.minX + 3) : original.maxX
            let top = handle.y == original.minY ? min(p.y, original.maxY - 3) : original.minY
            let bottom = handle.y == original.maxY ? max(p.y, original.minY + 3) : original.maxY
            selection = CGRect(x: left, y: top, width: right - left, height: bottom - top)
        case .draw:
            if tool == .pen { points.append(p) }
            else { points[1] = p }
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let drag else { return }
        mouseDragged(with: event)
        switch drag {
        case .new:
            if selection.width < 3 || selection.height < 3 {
                let location = convert(event.locationInWindow, from: nil)
                selection = hypot(location.x - start.x, location.y - start.y) < 3
                    ? windowFrames.first { $0.contains(start) }?.intersection(bounds) ?? .zero : .zero
            }
        case .draw:
            if points.dropFirst().contains(where: { $0 != points[0] }) { marks.append(makeMark(points)) }
            points.removeAll()
        default: break
        }
        self.drag = nil
        placeToolbar()
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) { cancel() }

    private func makeMark(_ points: [CGPoint]) -> Mark {
        let width: CGFloat = tool == .text ? [15, 22, 32][selectedSize] : [2, 4, 7][selectedSize]
        return Mark(tool: tool, points: points.map { CGPoint(x: $0.x - markOffset.x, y: $0.y - markOffset.y) },
                    color: palette[selectedColor], width: width)
    }

    private func beginText(at point: CGPoint) {
        let editor = NSTextField(frame: CGRect(x: max(0, min(point.x, bounds.maxX - 152)),
                                               y: max(0, min(point.y, bounds.maxY - 36)), width: 150, height: 34))
        editor.placeholderString = "输入文字"
        let style = makeMark([point])
        editor.font = .systemFont(ofSize: style.width)
        editor.textColor = style.color
        editor.backgroundColor = style.color == .white ? .darkGray : .textBackgroundColor
        editor.setAccessibilityLabel("截图文字")
        editor.delegate = self
        field = editor
        addSubview(editor)
        window?.makeFirstResponder(editor)
        start = point
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) { finishText(commit: true); return true }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) { finishText(commit: false); return true }
        return false
    }

    private func finishText(commit: Bool) {
        guard let field else { return }
        let value = (field.currentEditor()?.string ?? field.stringValue).trimmingCharacters(in: .whitespacesAndNewlines)
        if commit, !value.isEmpty {
            var mark = makeMark([start])
            mark.text = value
            marks.append(mark)
        }
        self.field = nil
        field.removeFromSuperview()
        window?.makeFirstResponder(self)
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53: cancel()
        case 36, 76: copyResult()
        default:
            if event.modifierFlags.contains(.command) {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "c": copyResult()
                case "s": save()
                case "z": undo()
                default: super.keyDown(with: event)
                }
            } else { super.keyDown(with: event) }
        }
    }

    private func pixelRect(_ rect: CGRect) -> CGRect {
        let x = CGFloat(image.width) / bounds.width
        let y = CGFloat(image.height) / bounds.height
        return CGRect(x: rect.minX * x, y: rect.minY * y, width: rect.width * x, height: rect.height * y)
            .integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }

    private func renderSelection() -> NSBitmapImageRep? {
        guard selection.width >= 3, selection.height >= 3 else { return nil }
        let pixels = pixelRect(selection)
        guard let crop = image.cropping(to: pixels) else { return nil }
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: crop.width, pixelsHigh: crop.height,
                                      bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: 0, bitsPerPixel: 0)
        guard let bitmap, let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        let graphics = context.cgContext
        graphics.draw(crop, in: CGRect(origin: .zero, size: pixels.size))
        let sx = CGFloat(image.width) / bounds.width
        let sy = CGFloat(image.height) / bounds.height
        graphics.translateBy(x: -pixels.minX, y: pixels.height + pixels.minY)
        graphics.scaleBy(x: sx, y: -sy)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: graphics, flipped: true)
        drawMarks()
        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }

    private func export(_ output: CaptureOutput) {
        finishText(commit: true)
        guard let window, let bitmap = renderSelection() else { return }
        let position = window.convertToScreen(convert(selection, to: nil))
        owner?.finish(output, image: bitmap, position: position)
    }

    @objc private func undo() {
        finishText(commit: true)
        if !marks.isEmpty { marks.removeLast() }
        needsDisplay = true
    }

    @objc private func startScrolling() {
        guard let window else { return }
        let pixels = pixelRect(selection)
        guard pixels.width >= 24, pixels.height >= 24 else {
            let alert = NSAlert()
            alert.messageText = "请扩大滚动选区"
            alert.informativeText = "选区至少需要 24 × 24 像素。"
            alert.beginSheetModal(for: window)
            return
        }
        guard let first = image.cropping(to: pixels) else { return }
        let position = window.convertToScreen(convert(selection, to: nil))
        let capture = captureAgain
        owner?.beginScrolling(first: first, position: position) {
            try await capture().cropping(to: pixels)
        }
    }

    @objc private func cancel() { owner?.cancel() }
    @objc private func pin() { export(.pin) }
    @objc private func save() { export(.save) }
    @objc private func copyResult() { export(.copy) }
}
