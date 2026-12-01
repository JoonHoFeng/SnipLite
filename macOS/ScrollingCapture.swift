import AppKit

final class ScrollImage {
    enum Update { case added, unchanged, unmatched, limit }

    private var parts: [CGImage]
    private var last: [[UInt8]]
    let width: Int
    private(set) var height: Int

    init(_ first: CGImage) {
        parts = [Self.standalone(first) ?? first]
        last = Self.rows(first)
        width = first.width
        height = first.height
    }

    private static func rgbSpace(_ image: CGImage) -> CGColorSpace {
        if let space = image.colorSpace, space.model == .rgb { return space }
        return CGColorSpace(name: CGColorSpace.sRGB)!
    }

    private static func standalone(_ image: CGImage) -> CGImage? {
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: rgbSpace(image),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }

    private static func rows(_ image: CGImage) -> [[UInt8]] {
        let columns = 20
        guard let context = CGContext(data: nil, width: columns, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: columns * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let data = context.data else { return [] }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: columns, height: image.height))
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        return (0..<image.height).map { y in
            Array(UnsafeBufferPointer(start: bytes + y * columns * 4, count: columns * 4))
        }
    }

    func append(_ image: CGImage) -> Update {
        guard image.width == width, image.height == last.count else { return .unmatched }
        let next = Self.rows(image)
        let count = last.count
        guard count >= 24, next.count == count else { return .unmatched }
        func score(_ shift: Int) -> Double {
            let overlap = count - shift
            var difference = 0
            for sample in 1...12 {
                let y = sample * overlap / 13
                let old = last[y + shift]
                let new = next[y]
                for x in stride(from: 0, to: old.count, by: 4) {
                    difference += abs(Int(old[x]) - Int(new[x]))
                    difference += abs(Int(old[x + 1]) - Int(new[x + 1]))
                    difference += abs(Int(old[x + 2]) - Int(new[x + 2]))
                }
            }
            return Double(difference) / 720
        }
        let baseline = score(0)
        if baseline < 0.25 { return .unchanged }
        let scores = (1...(count * 3 / 4)).map { score($0) }
        guard let best = scores.indices.min(by: { scores[$0] < scores[$1] }),
              scores[best] < min(7.5, baseline * 0.72),
              !scores.indices.contains(where: { abs($0 - best) > 3 && scores[$0] <= scores[best] + 0.18 })
        else { return .unmatched }
        let shift = best + 1
        guard height + shift <= min(24_000, 42_000_000 / width), parts.count < 80 else { return .limit }
        guard let tail = image.cropping(to: CGRect(x: 0, y: count - shift, width: width, height: shift)),
              let part = Self.standalone(tail) else { return .unmatched }
        parts.append(part)
        last = next
        height += shift
        return .added
    }

    func makeImage() -> CGImage? {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: Self.rgbSpace(parts[0]),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        var bottom = height
        for part in parts {
            bottom -= part.height
            context.draw(part, in: CGRect(x: 0, y: bottom, width: width, height: part.height))
        }
        return context.makeImage()
    }
}

@MainActor
final class ScrollingCapture: NSObject, NSWindowDelegate {
    private weak var owner: SnipLite?
    private let position: CGRect
    private let capture: () async throws -> CGImage?
    private let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 430, height: 116),
                                styleMask: [.titled, .closable, .utilityWindow], backing: .buffered, defer: false)
    private let status = NSTextField(wrappingLabelWithString: "向下滚动内容，保留至少四分之一重叠，再采集下一屏。")
    private let image: ScrollImage
    private var result: CGImage?
    private var viewport: NSScrollView?
    private var picture: NSImageView?
    private var trim: NSSlider?
    private var pending = false

    init(first: CGImage, position: CGRect, owner: SnipLite, capture: @escaping () async throws -> CGImage?) {
        image = ScrollImage(first)
        self.position = position
        self.owner = owner
        self.capture = capture
        super.init()
        panel.title = "SnipLite 滚动截图"
        panel.delegate = self
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let controls = row(button("采集下一屏", #selector(next)), button("完成并预览", #selector(preview)),
                           button("取消", #selector(close)))
        install([status, controls], size: CGSize(width: 430, height: 116))
        let screen = NSScreen.screens.first { $0.frame.intersects(position) } ?? NSScreen.main
        if let area = screen?.visibleFrame {
            let right = position.maxX + 8
            let left = position.minX - panel.frame.width - 8
            let x = right + panel.frame.width <= area.maxX ? right : (left >= area.minX ? left : area.midX - panel.frame.width / 2)
            panel.setFrameOrigin(CGPoint(x: x, y: area.maxY - panel.frame.height - 8))
        }
        panel.makeKeyAndOrderFront(nil)
    }

    private func button(_ title: String, _ action: Selector) -> NSButton {
        NSButton(title: title, target: self, action: action)
    }

    private func row(_ elements: NSView...) -> NSStackView {
        let view = NSStackView(views: elements)
        view.orientation = .horizontal
        view.spacing = 8
        return view
    }

    private func install(_ views: [NSView], size: CGSize) {
        let content = NSView()
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 9
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -12)
        ])
        for view in views where view is NSTextField || view is NSScrollView {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        panel.contentView = content
        panel.setContentSize(size)
    }

    @objc private func next() {
        guard !pending, result == nil else { return }
        pending = true
        panel.orderOut(nil)
        Task { @MainActor in
            defer {
                pending = false
                NSApp.activate(ignoringOtherApps: true)
                panel.makeKeyAndOrderFront(nil)
            }
            do {
                try await Task.sleep(for: .milliseconds(180))
                guard let frame = try await capture() else {
                    status.stringValue = "未能采集当前区域，请重试。"
                    return
                }
                switch image.append(frame) {
                case .added: status.stringValue = "已拼接至 \(image.height) 像素。可继续滚动或完成预览。"
                case .unchanged: status.stringValue = "画面未变化。请先向下滚动，再采集。"
                case .unmatched: status.stringValue = "无法确认重叠区域。请向上滚回一些，再小幅向下滚动。"
                case .limit: status.stringValue = "已达到长图上限，请完成预览。"
                }
            } catch {
                status.stringValue = "采集失败，请重试。"
            }
        }
    }

    @objc private func preview() {
        guard !pending, let stitched = image.makeImage() else { return }
        result = stitched
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.heightAnchor.constraint(equalToConstant: 365).isActive = true
        let preview = NSImageView()
        preview.imageScaling = .scaleAxesIndependently
        scroll.documentView = preview
        picture = preview
        viewport = scroll
        let slider = NSSlider(value: 0, minValue: 0, maxValue: Double(max(0, image.height - 24)),
                              target: self, action: #selector(updatePreview))
        slider.widthAnchor.constraint(equalToConstant: 155).isActive = true
        slider.setAccessibilityLabel("裁剪底部")
        trim = slider
        install([scroll, row(NSTextField(labelWithString: "裁剪底部"), slider, statusForTrim),
                 row(button("复制", #selector(copyOutput)), button("保存…", #selector(saveOutput)),
                     button("固定", #selector(pinOutput)), button("关闭", #selector(close)))],
                size: CGSize(width: 480, height: 462))
        panel.center()
        panel.contentView?.layoutSubtreeIfNeeded()
        updatePreview()
    }

    private let statusForTrim = NSTextField(labelWithString: "")
    private var trimmedHeight: Int { image.height - (trim?.integerValue ?? 0) }

    @objc private func updatePreview() {
        guard let result, let picture, let viewport else { return }
        let scale = min(1, max(1, viewport.contentSize.width) / CGFloat(result.width))
        let size = CGSize(width: CGFloat(result.width) * scale, height: CGFloat(trimmedHeight) * scale)
        let visible = CGRect(x: 0, y: 0, width: result.width, height: trimmedHeight)
        if let cropped = result.cropping(to: visible) {
            picture.image = NSImage(cgImage: cropped, size: size)
            picture.frame = CGRect(origin: .zero, size: size)
        }
        let bottom = (trim?.integerValue ?? 0) > 0
        viewport.contentView.scroll(to: CGPoint(x: 0, y: bottom ? 0 : max(0, size.height - viewport.contentSize.height)))
        viewport.reflectScrolledClipView(viewport.contentView)
        statusForTrim.stringValue = "\(result.width) × \(trimmedHeight) px"
    }

    private func output(_ action: CaptureOutput) {
        guard let result, let cropped = result.cropping(to: CGRect(x: 0, y: 0, width: result.width, height: trimmedHeight)),
              let owner else { return }
        if owner.finish(action, image: NSBitmapImageRep(cgImage: cropped), position: position) { close() }
    }

    @objc private func copyOutput() { output(.copy) }
    @objc private func saveOutput() { output(.save) }
    @objc private func pinOutput() { output(.pin) }
    @objc private func close() { panel.close() }
    func windowWillClose(_ notification: Notification) { owner?.scrollingDidClose() }
}
