import AppKit
import Carbon
import ScreenCaptureKit
import ServiceManagement

enum CaptureOutput {
    case copy, save, pin
}

final class CaptureWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class SnipLite: NSObject, NSApplicationDelegate {
    private var status: NSStatusItem!
    private var overlays: [NSWindow] = []
    private var pins: [NSWindow] = []
    private var busy = false
    private var scrolling: ScrollingCapture?
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let defaults = UserDefaults.standard
    private let shortcuts: [(String, UInt32, UInt32)] = [
        ("⌃⇧A", UInt32(kVK_ANSI_A), UInt32(controlKey | shiftKey)),
        ("⌘⇧Z", UInt32(kVK_ANSI_Z), UInt32(cmdKey | shiftKey)),
        ("⌥⇧A", UInt32(kVK_ANSI_A), UInt32(optionKey | shiftKey))
    ]

    func applicationDidFinishLaunching(_ notification: Notification) {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "SnipLite")
        status.button?.toolTip = "SnipLite"
        var event = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let target = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, _, pointer in
            guard let pointer else { return OSStatus(eventNotHandledErr) }
            let app = Unmanaged<SnipLite>.fromOpaque(pointer).takeUnretainedValue()
            DispatchQueue.main.async { app.startCapture() }
            return noErr
        }, 1, &event, target, &handler)
        if installed == noErr, shortcuts.indices.contains(defaults.integer(forKey: "shortcut")) {
            _ = registerShortcut(defaults.integer(forKey: "shortcut"))
        }
        refreshMenu()
    }

    private func registerShortcut(_ index: Int) -> Bool {
        guard handler != nil else { return false }
        let (_, key, modifiers) = shortcuts[index]
        var registered: EventHotKeyRef?
        let result = RegisterEventHotKey(key, modifiers, EventHotKeyID(signature: 0x534E4950, id: UInt32(index + 1)),
                                         GetApplicationEventTarget(), 0, &registered)
        guard result == noErr, let registered else { return false }
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = registered
        return true
    }

    private func refreshMenu() {
        let menu = NSMenu()
        func add(_ to: NSMenu, _ title: String, _ action: Selector) -> NSMenuItem {
            let item = to.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            return item
        }
        let index = defaults.integer(forKey: "shortcut")
        let shortcut = hotKey != nil && shortcuts.indices.contains(index) ? shortcuts[index].0 : ""
        _ = add(menu, shortcut.isEmpty ? "开始截图" : "开始截图   \(shortcut)", #selector(startCapture))
        menu.addItem(.separator())
        let options = add(menu, "截图快捷键", #selector(noAction))
        let choices = NSMenu()
        for (index, choice) in shortcuts.enumerated() {
            let item = add(choices, choice.0, #selector(changeShortcut(_:)))
            item.tag = index
            item.state = index == defaults.integer(forKey: "shortcut") && hotKey != nil ? .on : .off
        }
        options.submenu = choices
        _ = add(menu, "默认保存位置…", #selector(changeFolder))
        let login = add(menu, "登录时启动", #selector(toggleLogin))
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        menu.addItem(.separator())
        _ = add(menu, "退出 SnipLite", #selector(quit))
        status.menu = menu
    }

    @objc private func noAction() {}
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func changeShortcut(_ sender: NSMenuItem) {
        if hotKey != nil, sender.tag == defaults.integer(forKey: "shortcut") { return }
        if registerShortcut(sender.tag) {
            defaults.set(sender.tag, forKey: "shortcut")
            refreshMenu()
        } else {
            alert("无法注册快捷键", "此快捷键可能已被其他应用占用。")
        }
    }

    @objc private func changeFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = saveFolder
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            defaults.set(url.path, forKey: "saveFolder")
        }
    }

    private var saveFolder: URL? {
        if let folder = defaults.string(forKey: "saveFolder") { return URL(fileURLWithPath: folder) }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
    }

    @objc private func toggleLogin() {
        do {
            let service = SMAppService.mainApp
            if service.status == .enabled { try service.unregister() }
            else { try service.register() }
            if service.status == .requiresApproval {
                alert("请允许登录时启动", "在系统设置的「通用 → 登录项与扩展」中启用 SnipLite。")
            }
            refreshMenu()
        } catch {
            alert("无法更改登录项", error.localizedDescription)
        }
    }

    @objc func startCapture() {
        guard !busy, scrolling == nil, overlays.isEmpty, NSApp.modalWindow == nil else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
                alert("需要录屏权限", "在「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」中允许 SnipLite，然后重新启动应用。")
                return
            }
            do {
                try await captureScreens()
            } catch {
                alert("无法开始截图", error.localizedDescription)
            }
        }
    }

    @MainActor private func captureScreens() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let candidates = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                          as? [[String: Any]] ?? []).compactMap { entry -> CGRect? in
            guard (entry[kCGWindowLayer as String] as? Int) == 0,
                  (entry[kCGWindowOwnerPID as String] as? Int32) != ownPID,
                  let values = entry[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: values),
                  frame.width > 20, frame.height > 20 else { return nil }
            return frame
        }
        let installations = try await withThrowingTaskGroup(of: (CGDirectDisplayID, CGImage, SCContentFilter, SCStreamConfiguration).self) { group in
            for display in content.displays {
                guard let screen = NSScreen.screens.first(where: { displayID($0) == display.displayID }) else { continue }
                let filter = SCContentFilter(display: display, excludingWindows: [])
                let config = SCStreamConfiguration()
                config.width = Int(screen.frame.width * screen.backingScaleFactor)
                config.height = Int(screen.frame.height * screen.backingScaleFactor)
                config.showsCursor = false
                group.addTask {
                    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    return (display.displayID, image, filter, config)
                }
            }
            var images: [CGDirectDisplayID: (CGImage, SCContentFilter, SCStreamConfiguration)] = [:]
            for try await (id, image, filter, config) in group { images[id] = (image, filter, config) }
            return images
        }
        guard !installations.isEmpty else {
            alert("无法开始截图", "没有找到可截图的屏幕。")
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        for screen in NSScreen.screens {
            guard let id = displayID(screen), let (image, filter, config) = installations[id] else { continue }
            let displayFrame = CGDisplayBounds(id)
            let localWindows = candidates.map {
                $0.offsetBy(dx: -displayFrame.minX, dy: -displayFrame.minY)
            }
            let overlay = CaptureWindow(contentRect: screen.frame, styleMask: .borderless,
                                        backing: .buffered, defer: false)
            overlay.isReleasedWhenClosed = false
            overlay.level = .screenSaver
            overlay.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            overlay.hasShadow = false
            overlay.acceptsMouseMovedEvents = true
            overlay.contentView = CaptureView(size: screen.frame.size, image: image,
                                              windowFrames: localWindows, owner: self) {
                try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            }
            overlays.append(overlay)
            overlay.orderFrontRegardless()
            if screen.frame.contains(NSEvent.mouseLocation) { overlay.makeKey() }
        }
        if NSApp.keyWindow == nil { overlays.first?.makeKey() }
    }

    private func displayID(_ screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    func focusSelection(in view: CaptureView) {
        for window in overlays {
            if let other = window.contentView as? CaptureView, other !== view { other.resetSelection() }
        }
    }

    func cancel() {
        for overlay in overlays { overlay.close() }
        overlays.removeAll()
    }

    @MainActor func beginScrolling(first: CGImage, position: CGRect, capture: @escaping () async throws -> CGImage?) {
        cancel()
        scrolling = ScrollingCapture(first: first, position: position, owner: self, capture: capture)
    }

    func scrollingDidClose() { scrolling = nil }

    @discardableResult func finish(_ output: CaptureOutput, image: NSBitmapImageRep, position: CGRect) -> Bool {
        switch output {
        case .copy:
            guard let data = image.representation(using: .png, properties: [:]) else { return false }
            NSPasteboard.general.clearContents()
            guard NSPasteboard.general.setData(data, forType: .png) else { return false }
            cancel()
            return true
        case .save:
            for overlay in overlays { overlay.orderOut(nil) }
            let saved = save(image)
            if saved { cancel() }
            else {
                for overlay in overlays { overlay.orderFrontRegardless() }
                (overlays.first { $0.frame.contains(NSEvent.mouseLocation) } ?? overlays.first)?.makeKey()
            }
            return saved
        case .pin:
            cancel()
            let pin = PinWindow(bitmap: image, position: position, owner: self)
            pins.append(pin)
            pin.makeKeyAndOrderFront(nil)
            return true
        }
    }

    @discardableResult func save(_ image: NSBitmapImageRep) -> Bool {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.directoryURL = saveFolder
        let date = DateFormatter()
        date.dateFormat = "yyyy-MM-dd HH-mm-ss"
        panel.nameFieldStringValue = "SnipLite " + date.string(from: Date()) + ".png"
        guard panel.runModal() == .OK, let url = panel.url,
              let png = image.representation(using: .png, properties: [:]) else { return false }
        do {
            try png.write(to: url, options: .atomic)
            return true
        } catch {
            alert("保存失败", error.localizedDescription)
            return false
        }
    }

    func removePin(_ window: NSWindow) { pins.removeAll { $0 === window } }

    private func alert(_ title: String, _ description: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = description
        alert.runModal()
    }
}

let app = NSApplication.shared
let controller = SnipLite()
app.delegate = controller
app.setActivationPolicy(.accessory)
app.run()
