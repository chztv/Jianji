import SwiftUI
import AppKit
import Carbon

final class FormSeed: ObservableObject {
    @Published var url: String = ""
    @Published var title: String = ""
    @Published var fetchError: String = ""
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private func diag(_ msg: String) {
        let path = NSString(string: "~/Library/Logs/Jianji.log").expandingTildeInPath
        let line = "\(Date()) pid=\(ProcessInfo.processInfo.processIdentifier) \(msg)\n"
        guard let data = line.data(using: .utf8) else { return }
        if FileManager.default.fileExists(atPath: path),
           let fh = FileHandle(forWritingAtPath: path) {
            fh.seekToEndOfFile()
            fh.write(data)
            fh.closeFile()
        } else {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }

    private let prefs = Prefs.shared
    private var seed = FormSeed()
    private var statusItem: NSStatusItem?
    private var searchWindow: NSWindow?
    private var formWindow: NSWindow?
    private var prefsWindow: NSWindow?
    private var eventHandler: EventHandlerRef?
    private var hotKeyRefs: [EventHotKeyRef] = []
    private var searchMenuItem: NSMenuItem?
    private var addMenuItem: NSMenuItem?
    private var fetchSeq: UInt64 = 0
    private var escapeMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        diag("launch start; activationPolicy=\(NSApp.activationPolicy().rawValue)")
        prefs.applyAppearance()
        NSApp.setActivationPolicy(prefs.showDockIcon ? .regular : .accessory)
        diag("activationPolicy set to \(NSApp.activationPolicy().rawValue); searchHotkey=\(prefs.searchBinding.label) newHotkey=\(prefs.newBinding.label)")
        setupMenuBar()
        registerHotKeys()
        observeNotifications()
        setupEscapeMonitor()
        diag("launch done")
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }

    // MARK: - Menu bar

    private func menuBarIcon() -> NSImage {
        if let path = Bundle.main.path(forResource: "Jianji", ofType: "icns"),
           let original = NSImage(contentsOfFile: path) {
            let size = NSSize(width: 18, height: 18)
            let img = NSImage(size: size)
            img.lockFocus()
            original.draw(in: NSRect(origin: .zero, size: size),
                          from: NSRect(origin: .zero, size: original.size),
                          operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
            img.unlockFocus()
            img.isTemplate = false
            return img
        }
        let size = NSSize(width: 20, height: 20)
        let img = NSImage(size: size)
        img.lockFocus()
        NSColor(calibratedRed: 0.15, green: 0.72, blue: 0.58, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 1, y: 1, width: 18, height: 18), xRadius: 4.5, yRadius: 4.5).fill()
        NSColor.white.setFill()
        let heart = NSBezierPath()
        heart.move(to: NSPoint(x: 10, y: 15.6))
        heart.curve(to: NSPoint(x: 3.4, y: 11.2), controlPoint1: NSPoint(x: 5.4, y: 15.6), controlPoint2: NSPoint(x: 3.4, y: 13.6))
        heart.curve(to: NSPoint(x: 10, y: 5.6), controlPoint1: NSPoint(x: 3.4, y: 8.0), controlPoint2: NSPoint(x: 7.2, y: 6.0))
        heart.curve(to: NSPoint(x: 16.6, y: 11.2), controlPoint1: NSPoint(x: 12.8, y: 6.0), controlPoint2: NSPoint(x: 16.6, y: 8.0))
        heart.curve(to: NSPoint(x: 10, y: 15.6), controlPoint1: NSPoint(x: 16.6, y: 13.6), controlPoint2: NSPoint(x: 14.6, y: 15.6))
        heart.close()
        heart.fill()
        img.unlockFocus()
        return img
    }

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        diag("statusItem created, button=\(item.button != nil)")
        let icon = menuBarIcon()
        item.button?.image = icon
        item.button?.toolTip = "笺记"
        diag("statusItem image set=\(item.button?.image != nil), size=\(icon.size)")
        let menu = NSMenu()
        let search = NSMenuItem(title: "搜索书签", action: #selector(openSearch),
                                keyEquivalent: HotkeyBinding.keyEquivalentCharacter(prefs.searchBinding.keyCode))
        search.keyEquivalentModifierMask = prefs.searchBinding.nsModifierMask
        search.target = self
        menu.addItem(search)
        let add = NSMenuItem(title: "新增书签", action: #selector(openNew),
                             keyEquivalent: HotkeyBinding.keyEquivalentCharacter(prefs.newBinding.keyCode))
        add.keyEquivalentModifierMask = prefs.newBinding.nsModifierMask
        add.target = self
        menu.addItem(add)
        searchMenuItem = search
        addMenuItem = add
        menu.addItem(NSMenuItem.separator())
        let prefsItem = NSMenuItem(title: "偏好设置…", action: #selector(openPrefs), keyEquivalent: ",")
        prefsItem.keyEquivalentModifierMask = [.command]
        prefsItem.target = self
        menu.addItem(prefsItem)
        let folder = NSMenuItem(title: "打开书签文件夹", action: #selector(openFolder), keyEquivalent: "")
        folder.target = self
        menu.addItem(folder)
        let quit = NSMenuItem(title: "退出笺记", action: #selector(quitApp), keyEquivalent: "q")
        quit.keyEquivalentModifierMask = [.command]
        quit.target = self
        menu.addItem(quit)
        item.menu = menu
        statusItem = item
    }

    // MARK: - Notifications

    private func observeNotifications() {
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(openSearch), name: .shioriOpenSearch, object: nil)
        nc.addObserver(self, selector: #selector(openNew), name: .shioriOpenNew, object: nil)
        nc.addObserver(self, selector: #selector(openPrefs), name: .shioriOpenPrefs, object: nil)
        nc.addObserver(self, selector: #selector(reloadHotKeys), name: .shioriHotkeysChanged, object: nil)
        nc.addObserver(self, selector: #selector(onHotkeyFired(_:)), name: .shioriHotkeyFired, object: nil)
    }

    @objc private func onHotkeyFired(_ n: Notification) {
        diag("hotkey fired id=\(n.userInfo?["id"] ?? "?")")
    }

    private func setupEscapeMonitor() {
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self, event.keyCode == 53,
                  let key = NSApp.keyWindow, key === self.searchWindow else { return event }
            self.searchWindow?.orderOut(nil)
            return nil
        }
    }

    // MARK: - Global hotkeys (Carbon, no Accessibility permission needed)

    private func addHotKey(id: UInt32, modifiers: UInt32, keyCode: UInt32) {
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: OSType(0x53484952), id: id) // 'SHIR'
        let status = RegisterEventHotKey(keyCode, modifiers, hkID, GetApplicationEventTarget(), 0, &ref)
        if status == noErr, let r = ref {
            hotKeyRefs.append(r)
            diag("hotkey \(id) registered, mod=\(modifiers) key=\(keyCode)")
        } else {
            diag("hotkey \(id) FAILED status=\(status) mod=\(modifiers) key=\(keyCode)")
            NSLog("Jianji: RegisterEventHotKey(%u) failed: %d", id, status)
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .shioriHotkeyFailed, object: nil, userInfo: ["id": id])
            }
        }
    }

    private func registerHotKeys() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let handler: EventHandlerUPP = { _, event, _ -> OSStatus in
            var hkID = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hkID)
            let hotID = hkID.id
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .shioriHotkeyFired, object: nil, userInfo: ["id": hotID])
                switch hotID {
                case 1: NotificationCenter.default.post(name: .shioriOpenSearch, object: nil)
                case 2: NotificationCenter.default.post(name: .shioriOpenNew, object: nil)
                default: break
                }
            }
            return noErr
        }
        InstallEventHandler(GetApplicationEventTarget(), handler, 1, &spec, nil, &eventHandler)
        addHotKey(id: 1, modifiers: prefs.searchBinding.modifiers, keyCode: prefs.searchBinding.keyCode)
        addHotKey(id: 2, modifiers: prefs.newBinding.modifiers, keyCode: prefs.newBinding.keyCode)
    }

    @objc private func reloadHotKeys() {
        hotKeyRefs.forEach { UnregisterEventHotKey($0) }
        hotKeyRefs.removeAll()
        addHotKey(id: 1, modifiers: prefs.searchBinding.modifiers, keyCode: prefs.searchBinding.keyCode)
        addHotKey(id: 2, modifiers: prefs.newBinding.modifiers, keyCode: prefs.newBinding.keyCode)
        searchMenuItem?.keyEquivalent = HotkeyBinding.keyEquivalentCharacter(prefs.searchBinding.keyCode)
        searchMenuItem?.keyEquivalentModifierMask = prefs.searchBinding.nsModifierMask
        addMenuItem?.keyEquivalent = HotkeyBinding.keyEquivalentCharacter(prefs.newBinding.keyCode)
        addMenuItem?.keyEquivalentModifierMask = prefs.newBinding.nsModifierMask
    }

    // MARK: - Windows

    private func makeWindow(title: String, view: NSView, width: CGFloat, height: CGFloat, floating: Bool) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                         styleMask: [.titled, .closable, .fullSizeContentView],
                         backing: .buffered, defer: false)
        w.title = title
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.contentView = view
        w.center()
        w.level = floating ? .floating : .normal
        w.isReleasedWhenClosed = false
        return w
    }

    private func show(_ window: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    @objc private func openSearch() {
        // Recreate on each open so the query is cleared and hits are re-read
        // from disk (a reused NSHostingView would keep stale @State results).
        searchWindow?.close()
        searchWindow = nil
        let view = NSHostingView(rootView: SearchView(onClose: { [weak self] in
            self?.searchWindow?.orderOut(nil)
        }, onHeight: { [weak self] h in
            self?.resizeSearchWindow(h)
        }).environmentObject(prefs))
        searchWindow = makeWindow(title: "Search Bookmarks", view: view, width: 600, height: 420, floating: true)
        show(searchWindow!)
    }

    private func resizeSearchWindow(_ height: CGFloat) {
        guard let w = searchWindow else { return }
        let clamped = min(760, max(200, height))
        var f = w.frame
        let top = f.origin.y + f.height
        f.size.height = clamped
        f.origin.y = top - clamped
        w.setFrame(f, display: true)
    }

    @objc private func openNew() {
        // Capture the frontmost app BEFORE activating our own window.
        let frontBid = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        fetchSeq += 1
        let seq = fetchSeq
        diag("openNew frontmost=\(frontBid ?? "nil") seq=\(seq)")

        // Always recreate the form window + seed: reusing an NSHostingView keeps
        // SwiftUI @State alive (URL, title, tags, notes, status), which caused
        // stale data to survive after Cancel and block the new prefill.
        formWindow?.close()
        formWindow = nil
        let currentSeed = FormSeed()
        seed = currentSeed
        let view = NSHostingView(rootView: BookmarkForm(seed: currentSeed, onClose: { [weak self] in
            self?.formWindow?.orderOut(nil)
        }).environmentObject(prefs))
        formWindow = makeWindow(title: "New Bookmark", view: view, width: 560, height: 490, floating: true)
        show(formWindow!)

        DispatchQueue.global(qos: .userInitiated).async {
            let page = Engine.currentBrowserPage(bundleID: frontBid)
            if !page.error.isEmpty {
                self.diag("browser page FAILED: \(page.error)")
            } else {
                self.diag("browser page url=\(page.url) title=\(page.title)")
            }
            DispatchQueue.main.async {
                guard seq == self.fetchSeq else {
                    self.diag("browser page ignored (stale seq=\(seq), current=\(self.fetchSeq))")
                    return
                }
                currentSeed.url = page.url
                currentSeed.title = page.title
                currentSeed.fetchError = page.error.isEmpty ? "" : "未能读取浏览器当前标签页：\(page.error)（可在「系统设置 → 隐私与安全性 → 自动化」中允许笺记控制 Chrome）"
            }
        }
    }

    @objc private func openPrefs() {
        if prefsWindow == nil {
            let view = NSHostingView(rootView: PreferencesView().environmentObject(prefs))
            prefsWindow = makeWindow(title: "笺记 偏好设置", view: view, width: 560, height: 460, floating: false)
        }
        show(prefsWindow!)
    }

    @objc private func openFolder() {
        let path = NSString(string: prefs.defaultDir).expandingTildeInPath
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    @objc private func quitApp() {
        hotKeyRefs.forEach { UnregisterEventHotKey($0) }
        NSApp.terminate(nil)
    }
}
