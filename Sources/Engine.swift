import Foundation
import AppKit
import Carbon

// MARK: - Preferences

enum AppearanceMode: String, CaseIterable, Identifiable {
    case system = "跟随系统"
    case light = "浅色"
    case dark = "深色"
    var id: String { rawValue }
}

/// Arbitrary global hotkey: Carbon modifier mask + virtual key code.
struct HotkeyBinding: Codable, Equatable {
    var modifiers: UInt32
    var keyCode: UInt32

    static let defaultSearch = HotkeyBinding(modifiers: 2048, keyCode: 49)      // ⌥ Space
    static let defaultNew    = HotkeyBinding(modifiers: 2048 | 512, keyCode: 49) // ⌥⇧ Space

    var label: String {
        var s = ""
        if modifiers & 4096 != 0 { s += "⌃" }
        if modifiers & 2048 != 0 { s += "⌥" }
        if modifiers & 512  != 0 { s += "⇧" }
        if modifiers & 256  != 0 { s += "⌘" }
        return s + HotkeyBinding.keyName(keyCode)
    }

    var nsModifierMask: NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        if modifiers & 4096 != 0 { f.insert(.control) }
        if modifiers & 2048 != 0 { f.insert(.option) }
        if modifiers & 512  != 0 { f.insert(.shift) }
        if modifiers & 256  != 0 { f.insert(.command) }
        return f
    }

    static func from(event: NSEvent) -> HotkeyBinding {
        let f = event.modifierFlags
        var m: UInt32 = 0
        if f.contains(.control) { m |= 4096 }
        if f.contains(.option) { m |= 2048 }
        if f.contains(.shift)  { m |= 512 }
        if f.contains(.command) { m |= 256 }
        return HotkeyBinding(modifiers: m, keyCode: UInt32(event.keyCode))
    }

    static func liveLabel(_ flags: NSEvent.ModifierFlags) -> String {
        var s = ""
        if flags.contains(.control) { s += "⌃" }
        if flags.contains(.option) { s += "⌥" }
        if flags.contains(.shift)  { s += "⇧" }
        if flags.contains(.command) { s += "⌘" }
        return s.isEmpty ? "按下快捷键…" : s + "…"
    }

    static func keyName(_ code: UInt32) -> String {
        let table: [UInt32: String] = [
            0:"A", 1:"S", 2:"D", 3:"F", 4:"H", 5:"G", 6:"Z", 7:"X", 8:"C", 9:"V",
            11:"B", 12:"Q", 13:"W", 14:"E", 15:"R", 16:"Y", 17:"T",
            18:"1", 19:"2", 20:"3", 21:"4", 22:"6", 23:"5", 24:"=", 25:"9", 26:"7",
            27:"-", 28:"8", 29:"0", 30:"]", 31:"O", 32:"U", 33:"[", 34:"I", 35:"P",
            36:"Return", 37:"L", 38:"J", 39:"'", 40:";", 41:"\\", 42:",", 43:"/",
            44:"N", 45:"M", 46:".", 47:"Tab", 48:"Tab", 49:"Space", 50:"`", 51:"Delete",
            53:"Esc", 65:"NumPad -", 67:"NumPad *", 69:"NumPad +", 71:"Clear",
            75:"NumPad /", 76:"NumPad Enter", 82:"NumPad 0", 83:"NumPad 1",
            84:"NumPad 2", 85:"NumPad 3", 86:"NumPad 4", 87:"NumPad 5",
            88:"NumPad 6", 89:"NumPad 7", 90:"NumPad 8", 91:"NumPad 9",
            96:"F5", 97:"F6", 98:"F7", 99:"F3", 100:"F8", 101:"F9",
            103:"F11", 105:"F13", 106:"F14", 107:"F10", 108:"F15", 109:"F12",
            111:"F16", 113:"F17", 114:"F18", 115:"F19", 116:"F20",
            123:"←", 124:"→", 125:"↓", 126:"↑"
        ]
        return table[code] ?? "Key \(code)"
    }

    /// Single character for NSMenuItem.keyEquivalent, derived from the ASCII layout.
    static func keyEquivalentCharacter(_ code: UInt32) -> String {
        if code == 49 { return " " }
        let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource().takeRetainedValue()
        guard let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "" }
        let cfData = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue()
        let layout = UnsafeRawPointer(CFDataGetBytePtr(cfData)!).assumingMemoryBound(to: UCKeyboardLayout.self)
        var deadKeyState: UInt32 = 0
        var chars = [UniChar](repeating: 0, count: 4)
        var length = 0
        let status = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), 0,
                                    UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                    &deadKeyState, chars.count, &length, &chars)
        guard status == noErr, length > 0 else { return "" }
        return String(utf16CodeUnits: chars, count: length).lowercased()
    }
}

struct PrivacyRule: Codable, Identifiable, Hashable {
    var id: UUID = UUID()
    var pattern: String
}

final class Prefs: ObservableObject {
    static let shared = Prefs()

    static let defaultDir = "~/Library/Application Support/Shiori Bookmarks"
    static let usageFile = "~/Library/Application Support/Jianji/usage.json"
    private static let legacyUsageFile = "~/Library/Application Support/Shiori MD/usage.json"
    private let key = "jianji.prefs.v1"
    private let legacyKey = "shiori.md.prefs.v2"

    @Published var dirs: [String] = [Prefs.defaultDir] {
        didSet { save() }
    }
    @Published var defaultDir: String = Prefs.defaultDir {
        didSet { save() }
    }
    @Published var resultLimit: Int = 7 {
        didSet { save() }
    }
    @Published var appearance: AppearanceMode = .system {
        didSet { save(); applyAppearance() }
    }
    @Published var privateByDefault: Bool = false {
        didSet { save() }
    }
    @Published var privacyRules: [PrivacyRule] = [] {
        didSet { save() }
    }
    @Published var showDockIcon: Bool = false {
        didSet { save(); applyDockIcon() }
    }
    @Published var searchBinding: HotkeyBinding = .defaultSearch {
        didSet { save(); NotificationCenter.default.post(name: .shioriHotkeysChanged, object: nil) }
    }
    @Published var newBinding: HotkeyBinding = .defaultNew {
        didSet { save(); NotificationCenter.default.post(name: .shioriHotkeysChanged, object: nil) }
    }
    @Published var hotkeyWarning: String = ""

    init() {
        load()
        migrateUsage()
    }

    private func migrateUsage() {
        let fm = FileManager.default
        let dst = NSString(string: Prefs.usageFile).expandingTildeInPath
        let src = NSString(string: Prefs.legacyUsageFile).expandingTildeInPath
        guard !fm.fileExists(atPath: dst), fm.fileExists(atPath: src) else { return }
        try? fm.createDirectory(atPath: (dst as NSString).deletingLastPathComponent,
                                withIntermediateDirectories: true)
        try? fm.copyItem(atPath: src, toPath: dst)
    }

    private struct Stored: Codable {
        var dirs: [String] = [Prefs.defaultDir]
        var defaultDir: String = Prefs.defaultDir
        var resultLimit: Int = 7
        var appearance: String = "跟随系统"
        var privateByDefault: Bool = false
        var privacyRules: [PrivacyRule] = []
        var showDockIcon: Bool = false
        var searchHotkey: Int = Int(HotkeyBinding.defaultSearch.modifiers) // legacy v2
        var newHotkey: Int = Int(HotkeyBinding.defaultNew.modifiers)       // legacy v2
        var searchBinding: HotkeyBinding? = nil
        var newBinding: HotkeyBinding? = nil
    }

    func load() {
        var data = UserDefaults.standard.data(forKey: key)
        if data == nil {
            let legacyPath = NSString(string: "~/Library/Preferences/local.shiori.md.app.plist").expandingTildeInPath
            if let dict = NSDictionary(contentsOfFile: legacyPath) {
                data = dict[legacyKey] as? Data
            }
        }
        guard let data = data, let s = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        dirs = s.dirs.isEmpty ? [Prefs.defaultDir] : s.dirs
        defaultDir = s.defaultDir
        resultLimit = max(1, min(50, s.resultLimit))
        appearance = AppearanceMode(rawValue: s.appearance) ?? .system
        privateByDefault = s.privateByDefault
        privacyRules = s.privacyRules
        showDockIcon = s.showDockIcon
        searchBinding = s.searchBinding ?? HotkeyBinding(modifiers: UInt32(s.searchHotkey), keyCode: 49)
        newBinding = s.newBinding ?? HotkeyBinding(modifiers: UInt32(s.newHotkey), keyCode: 49)
    }

    func save() {
        let s = Stored(dirs: dirs, defaultDir: defaultDir, resultLimit: resultLimit,
                       appearance: appearance.rawValue, privateByDefault: privateByDefault,
                       privacyRules: privacyRules, showDockIcon: showDockIcon,
                       searchHotkey: Int(searchBinding.modifiers), newHotkey: Int(newBinding.modifiers),
                       searchBinding: searchBinding, newBinding: newBinding)
        if let data = try? JSONEncoder().encode(s) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    func setHotkey(_ binding: HotkeyBinding, for slot: String) {
        guard binding.modifiers != 0 else {
            hotkeyWarning = "请至少按下一个修饰键（⌘ / ⌥ / ⇧ / ⌃）"
            return
        }
        if (slot == "search" && binding == newBinding) || (slot == "new" && binding == searchBinding) {
            hotkeyWarning = "与另一个快捷键冲突，请换一个组合"
            return
        }
        hotkeyWarning = ""
        if slot == "search" { searchBinding = binding } else { newBinding = binding }
    }

    func applyAppearance() {
        DispatchQueue.main.async {
            switch Prefs.shared.appearance {
            case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
            case .light: NSApp.appearance = NSAppearance(named: .aqua)
            case .system: NSApp.appearance = nil
            }
        }
    }

    func applyDockIcon() {
        DispatchQueue.main.async {
            NSApp.setActivationPolicy(Prefs.shared.showDockIcon ? .regular : .accessory)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func addDir(_ path: String) {
        let p = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !p.isEmpty, !dirs.contains(p) else { return }
        dirs.append(p)
        if defaultDir.isEmpty { defaultDir = p }
    }

    func isPrivateURL(_ url: String) -> Bool {
        if privateByDefault { return true }
        for rule in privacyRules {
            let pat = rule.pattern.trimmingCharacters(in: .whitespacesAndNewlines)
            if !pat.isEmpty && wildcardMatch(pattern: pat, text: url) { return true }
        }
        return false
    }
}

func wildcardMatch(pattern: String, text: String) -> Bool {
    let escaped = NSRegularExpression.escapedPattern(for: pattern)
    let regex = "^" + escaped.replacingOccurrences(of: "\\*", with: ".*") + "$"
    return text.range(of: regex, options: .regularExpression) != nil
}

// MARK: - Engine bridge to shiori_md.py

struct EngineResult {
    let stdout: String
    let stderr: String
    let status: Int32
}

struct Engine {
    static let scriptPath: String = {
        if let res = Bundle.main.resourceURL {
            let p = res.appendingPathComponent("shiori_md.py").path
            if FileManager.default.fileExists(atPath: p) { return p }
        }
        return "/usr/bin/env python3"
    }()

    static var environment: [String: String] {
        var e = ProcessInfo.processInfo.environment
        e["SHIORI_MD_DIR"] = Prefs.shared.defaultDir
        e["SHIORI_MD_DIRS"] = Prefs.shared.dirs.joined(separator: "|")
        e["SHIORI_USAGE_FILE"] = Prefs.usageFile
        return e
    }

    @discardableResult
    static func run(_ args: [String], stdin: String? = nil, timeout: TimeInterval = 10) -> EngineResult {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        var full = ["python3", scriptPath]
        full.append(contentsOf: args)
        proc.arguments = full
        proc.environment = environment
        let out = Pipe(), err = Pipe(), inp = Pipe()
        proc.standardOutput = out
        proc.standardError = err
        if stdin != nil { proc.standardInput = inp }
        do {
            try proc.run()
            if let s = stdin {
                inp.fileHandleForWriting.write(s.data(using: .utf8) ?? Data())
                try? inp.fileHandleForWriting.close()
            }
        } catch {
            return EngineResult(stdout: "", stderr: error.localizedDescription, status: -1)
        }
        let killer = DispatchWorkItem {
            if proc.isRunning {
                proc.terminate()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) {
                    if proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
                }
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: killer)
        let outStr = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let errStr = String(data: err.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        proc.waitUntilExit()
        killer.cancel()
        return EngineResult(stdout: outStr, stderr: errStr, status: proc.terminationStatus)
    }

    static func json(_ args: [String], stdin: String? = nil) -> [String: Any] {
        let r = run(args, stdin: stdin)
        guard r.status == 0, let data = r.stdout.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }

    static func actionArg(op: String, url: String, file: String = "", line: Int = 1) -> String {
        var obj: [String: Any] = ["op": op, "url": url]
        if !file.isEmpty { obj["file"] = file; obj["line"] = line }
        guard let d = try? JSONSerialization.data(withJSONObject: obj),
              let s = String(data: d, encoding: .utf8) else { return "{}" }
        return s
    }

    // MARK: Browser current tab

    private static let browserScripts: [String: String] = [
        "com.apple.Safari": "tell application \"Safari\" to get {URL, name} of current tab of front window",
        "com.google.Chrome": "tell application \"Google Chrome\" to get {URL, title} of active tab of front window",
        "com.arc.net": "tell application \"Arc\" to get {URL, title} of active tab of front window",
        "com.brave.Browser": "tell application \"Brave Browser\" to get {URL, title} of active tab of front window",
        "com.microsoft.edgemac": "tell application \"Microsoft Edge\" to get {URL, title} of active tab of front window",
        "com.vivaldi.Vivaldi": "tell application \"Vivaldi\" to get {URL, title} of active tab of front window",
    ]

    /// Reads the active tab of the frontmost browser.
    /// `bundleID` must be captured *before* activating our own window, otherwise
    /// NSWorkspace.frontmostApplication is Shiori MD itself.
    static func currentBrowserPage(bundleID: String? = nil) -> (url: String, title: String, error: String) {
        let bid = bundleID ?? NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        if let bid = bid, let script = browserScripts[bid] {
            return runBrowserScript(script)
        }
        // When triggered from our own menu bar or Search window ("＋ New"),
        // the frontmost app is Shiori MD itself; try Chrome's active tab as a
        // convenience fallback so prefill still works.
        if bid == Bundle.main.bundleIdentifier || bid == nil,
           let script = browserScripts["com.google.Chrome"] {
            let chrome = runBrowserScript(script)
            if chrome.error.isEmpty { return chrome }
        }
        return ("", "", "")
    }

    private static func runBrowserScript(_ script: String) -> (url: String, title: String, error: String) {
        // 1) Try /usr/bin/osascript first: macOS may already have an Automation
        //    grant for "osascript" from earlier workflows.
        let viaProcess = viaOsascript(script)
        if viaProcess.error.isEmpty { return viaProcess }

        // 2) Fall back to a direct AppleEvent from the main thread so TCC can
        //    present the "Shiori MD wants to control Google Chrome" prompt.
        let viaDirect = viaNSAppleScript(script)
        return viaDirect.error.isEmpty ? viaDirect : viaProcess
    }

    private static func viaOsascript(_ script: String) -> (url: String, title: String, error: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", script]
        let out = Pipe(), errPipe = Pipe()
        proc.standardOutput = out
        proc.standardError = errPipe
        do { try proc.run() } catch { return ("", "", "无法启动 osascript：\(error.localizedDescription)") }
        let killer = DispatchWorkItem { if proc.isRunning { proc.terminate() } }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 5, execute: killer)
        let outStr = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let errStr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        proc.waitUntilExit()
        killer.cancel()
        let trimmed = outStr.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ", ", maxSplits: 1).map(String.init)
        let url = (parts.first ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "{}\""))
        let title = (parts.count > 1 ? parts[1] : "").trimmingCharacters(in: CharacterSet(charactersIn: "}\""))
        if url.hasPrefix("http://") || url.hasPrefix("https://") {
            return (url, title, "")
        }
        let detail = errStr.trimmingCharacters(in: .whitespacesAndNewlines)
        return ("", "", detail.isEmpty ? "无法解析网址：\(trimmed)" : detail)
    }

    private static func viaNSAppleScript(_ script: String) -> (url: String, title: String, error: String) {
        var result: (url: String, title: String, error: String) = ("", "", "")
        let work = {
            var err: NSDictionary?
            let res = NSAppleScript(source: script)?.executeAndReturnError(&err)
            if let err = err {
                result.error = err[NSAppleScript.errorMessage] as? String ?? "AppleScript 执行失败"
                return
            }
            let url = res?.atIndex(1)?.stringValue ?? ""
            let title = res?.atIndex(2)?.stringValue ?? ""
            if url.hasPrefix("http://") || url.hasPrefix("https://") {
                result = (url, title, "")
            } else {
                result.error = "无法识别网址：\(url)"
            }
        }
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.sync(execute: work)
        }
        return result
    }
}
