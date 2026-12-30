import SwiftUI
import AppKit

extension Notification.Name {
    static let shioriOpenSearch = Notification.Name("shiori.open.search")
    static let shioriOpenNew = Notification.Name("shiori.open.new")
    static let shioriOpenPrefs = Notification.Name("shiori.open.prefs")
    static let shioriHotkeysChanged = Notification.Name("shiori.hotkeys.changed")
    static let shioriHotkeyFired = Notification.Name("shiori.hotkey.fired")
    static let shioriHotkeyFailed = Notification.Name("shiori.hotkey.failed")
}

enum ShioriTheme {
    static func accent(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.24, green: 0.80, blue: 0.66) : Color(red: 0.15, green: 0.72, blue: 0.58)
    }
    static func chip(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.16, green: 0.43, blue: 0.37) : Color(red: 0.15, green: 0.72, blue: 0.58)
    }
}

func shortPath(_ p: String) -> String {
    let expanded = NSString(string: p).expandingTildeInPath
    return expanded.replacingOccurrences(of: NSHomeDirectory(), with: "~")
}

// MARK: - Tag token input (Enter / Tab / comma commits, Backspace removes last chip)

struct TagInputField: NSViewRepresentable {
    @Binding var text: String
    var onCommit: (String) -> Void
    var onBackspace: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSTextField {
        let f = NSTextField(frame: .zero)
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.font = .systemFont(ofSize: NSFont.systemFontSize)
        f.placeholderString = "Add tag"
        f.delegate = context.coordinator
        return f
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        context.coordinator.parent = self
        if nsView.stringValue != text {
            nsView.stringValue = text
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: TagInputField
        init(parent: TagInputField) { self.parent = parent }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            let s = field.stringValue
            if let idx = s.lastIndex(where: { $0 == "," || $0 == "，" }) {
                let token = String(s[..<idx])
                let rest = String(s[s.index(after: idx)...])
                parent.onCommit(token)
                field.stringValue = rest
                parent.text = rest
            } else {
                parent.text = s
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            switch commandSelector {
            case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertNewline(_:)):
                parent.onCommit(textView.string)
                textView.string = ""
                parent.text = ""
                return true
            case #selector(NSResponder.deleteBackward(_:)):
                if textView.string.isEmpty {
                    parent.onBackspace()
                    return true
                }
                return false
            default:
                return false
            }
        }
    }
}

// MARK: - Search overlay

struct SearchHit: Identifiable {
    let id: String
    let title: String
    let url: String
    let subtitle: String
    let tags: [String]
    let arg: String
    let file: String
    let line: Int
    let dimmed: Bool
}

struct SearchView: View {
    @EnvironmentObject var prefs: Prefs
    @Environment(\.colorScheme) private var scheme
    @State private var query: String = ""
    @State private var hits: [SearchHit] = []
    @State private var status: String = ""
    @FocusState private var focused: Bool
    var onClose: () -> Void
    var onHeight: (CGFloat) -> Void = { _ in }

    private var contentHeight: CGFloat {
        let header: CGFloat = 48
        let footer: CGFloat = 30
        if hits.isEmpty { return header + 180 + footer }
        let rows = CGFloat(min(hits.count, prefs.resultLimit))
        return header + min(rows * 80 + 20, 620) + footer
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .foregroundColor(.secondary)
                TextField("搜索标题、URL、标签… 可用缩写（如 tyid）", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 17, weight: .regular))
                    .focused($focused)
                    .onSubmit { openFirst() }
                Button("＋ New") {
                    NotificationCenter.default.post(name: .shioriOpenNew, object: nil)
                }
                .keyboardShortcut("n", modifiers: [.command])
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            if hits.isEmpty {
                VStack(spacing: 8) {
                    Text(query.isEmpty ? "还没有书签" : "没有匹配的书签")
                        .font(.headline).foregroundColor(.secondary)
                    Text("按 ⌘N 新增一条，或按 \(prefs.newBinding.label) 收藏当前网页")
                        .font(.caption).foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 180)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(hits) { hit in
                            resultRow(hit)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .frame(maxHeight: 620)
            }

            HStack {
                Text(status).font(.caption).foregroundColor(.secondary)
                Spacer()
                Text("\(prefs.searchBinding.label) 搜索 · \(prefs.newBinding.label) 新增")
                    .font(.caption2).foregroundColor(.secondary)
            }
            .padding(.horizontal, 16).padding(.vertical, 7)
            .background(Color.secondary.opacity(0.06))
        }
        .frame(width: 600)
        .onAppear { focused = true; onHeight(contentHeight); search() }
        .onChange(of: query) { _ in search() }
        .onChange(of: hits.count) { _ in onHeight(contentHeight) }
        .onChange(of: prefs.resultLimit) { _ in onHeight(contentHeight) }
    }

    func resultRow(_ hit: SearchHit) -> some View {
        Button(action: { perform(Engine.actionArg(op: "open_chrome", url: hit.url), closeAfter: true) }) {
            VStack(alignment: .leading, spacing: 4) {
                Text(hit.title)
                    .font(.system(size: 15, weight: .medium))
                    .lineLimit(1)
                    .foregroundColor(hit.dimmed ? .secondary : .primary)
                Text(hit.url)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                if !hit.tags.isEmpty {
                    HStack(spacing: 6) {
                        ForEach(hit.tags.prefix(6), id: \.self) { tag in
                            Text(tag)
                                .font(.caption2.weight(.medium))
                                .foregroundColor(.white)
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(ShioriTheme.chip(scheme))
                                .clipShape(Capsule())
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.top, 1)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("在 Chrome 中打开") { perform(Engine.actionArg(op: "open_chrome", url: hit.url), closeAfter: true) }
            Button("Chrome 无痕窗口") { perform(Engine.actionArg(op: "open_chrome_incognito", url: hit.url), closeAfter: true) }
            Button("在默认浏览器打开") { perform(Engine.actionArg(op: "open", url: hit.url), closeAfter: true) }
            Button("在 Safari 中打开") { perform(Engine.actionArg(op: "open_safari", url: hit.url), closeAfter: true) }
            Divider()
            Button("复制 URL") { copyURL(hit.url) }
            Button("在编辑器打开 MD 文件") { perform(Engine.actionArg(op: "open_file", url: hit.url, file: hit.file, line: hit.line), closeAfter: false) }
            Button("切换稍后读") { perform(Engine.actionArg(op: "toggle_later", url: hit.url), closeAfter: false) }
            Divider()
            Button("删除书签…", role: .destructive) { perform(Engine.actionArg(op: "delete", url: hit.url), closeAfter: false) }
        }
    }

    func openFirst() {
        if let first = hits.first {
            perform(Engine.actionArg(op: "open_chrome", url: first.url), closeAfter: true)
        }
    }

    func search() {
        let q = query
        let limit = prefs.resultLimit
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Engine.run(["search-stdin", "--dir", prefs.defaultDir], stdin: q)
            var found: [SearchHit] = []
            if let data = r.stdout.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let items = obj["items"] as? [[String: Any]] {
                for (idx, it) in items.enumerated() {
                    guard let rawTitle = it["title"] as? String,
                          let argStr = it["arg"] as? String,
                          let valid = it["valid"] as? Bool, valid else { continue }
                    let title = String(rawTitle.drop(while: { !$0.isLetter && !$0.isNumber }))
                    let subtitle = (it["subtitle"] as? String) ?? ""
                    let parts = subtitle.split(separator: "·").map { $0.trimmingCharacters(in: .whitespaces) }
                    let url = parts.first ?? ""
                    let tags = parts.dropFirst().filter { $0.hasPrefix("#") }
                        .flatMap { $0.split(whereSeparator: { $0 == " " || $0 == "\t" }) }
                        .map { String($0.dropFirst()) }
                    let parsed = (try? JSONSerialization.jsonObject(with: argStr.data(using: .utf8) ?? Data()) as? [String: Any]) ?? [:]
                    found.append(SearchHit(
                        id: argStr + "\(idx)",
                        title: title.isEmpty ? rawTitle : title,
                        url: parsed["url"] as? String ?? url,
                        subtitle: subtitle,
                        tags: tags,
                        arg: argStr,
                        file: parsed["file"] as? String ?? "",
                        line: parsed["line"] as? Int ?? 1,
                        dimmed: idx >= 3 && !q.isEmpty
                    ))
                }
            }
            DispatchQueue.main.async {
                hits = Array(found.prefix(limit))
                status = "\(found.count) 条"
            }
        }
    }

    func perform(_ argStr: String, closeAfter: Bool) {
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Engine.run(["act", "--dir", prefs.defaultDir, argStr])
            DispatchQueue.main.async {
                if r.status != 0 {
                    status = r.stderr.isEmpty ? "操作失败" : r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    return
                }
                if closeAfter { onClose() } else { search() }
            }
        }
    }

    func copyURL(_ url: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pbcopy")
        let inp = Pipe()
        p.standardInput = inp
        try? p.run()
        inp.fileHandleForWriting.write(url.data(using: .utf8) ?? Data())
        try? inp.fileHandleForWriting.close()
        p.waitUntilExit()
        status = "已复制 URL"
    }
}

// MARK: - New bookmark form

struct BookmarkForm: View {
    @EnvironmentObject var prefs: Prefs
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var seed: FormSeed
    var onClose: () -> Void

    @State private var url: String = ""
    @State private var title: String = ""
    @State private var tags: [String] = []
    @State private var notes: String = ""
    @State private var isPrivate: Bool = false
    @State private var readLater: Bool = false
    @State private var dir: String = Prefs.shared.defaultDir
    @State private var tagInput: String = ""
    @State private var showSuggestions: Bool = false
    @State private var yours: [String] = []
    @State private var suggested: [String] = []
    @State private var status: String = ""
    @State private var isSaving: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("New Bookmark")
                .font(.headline)
                .padding(.bottom, 2)

            HStack(spacing: 10) {
                Text("Save to").frame(width: 64, alignment: .trailing).foregroundColor(.secondary)
                Picker("", selection: $dir) {
                    ForEach(prefs.dirs, id: \.self) { d in Text(shortPath(d)).tag(d) }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack(spacing: 10) {
                Text("URL").frame(width: 64, alignment: .trailing).foregroundColor(.secondary)
                TextField("https://example.com/article", text: $url)
                    .textFieldStyle(.roundedBorder)
            }

            HStack(spacing: 10) {
                Text("Title").frame(width: 64, alignment: .trailing).foregroundColor(.secondary)
                TextField("Page title", text: $title)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: title) { _ in refreshSuggestions() }
            }

            HStack(alignment: .top, spacing: 10) {
                Text("Tags").frame(width: 64, alignment: .trailing).foregroundColor(.secondary).padding(.top, 6)
                HStack(spacing: 6) {
                    ForEach(tags, id: \.self) { t in
                        HStack(spacing: 4) {
                            Text(t).font(.caption).foregroundColor(.blue)
                            Button(action: { tags.removeAll { $0 == t } }) {
                                Image(systemName: "xmark").font(.system(size: 9))
                            }
                            .buttonStyle(.plain).foregroundColor(.blue.opacity(0.7))
                        }
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color.blue.opacity(0.13))
                        .clipShape(Capsule())
                    }
                    TagInputField(text: $tagInput,
                                  onCommit: { commitTagInput($0) },
                                  onBackspace: { if !tags.isEmpty { tags.removeLast() } })
                        .frame(minWidth: 60)
                    Button(action: { showSuggestions.toggle(); refreshSuggestions() }) {
                        Image(systemName: "plus.circle.fill").foregroundColor(ShioriTheme.accent(scheme))
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showSuggestions, arrowEdge: .trailing) { suggestionsPopover }
                }
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(Color.gray.opacity(0.08))
                .cornerRadius(7)
                .frame(minHeight: 32)
            }

            HStack(alignment: .top, spacing: 10) {
                Text("Notes").frame(width: 64, alignment: .trailing).foregroundColor(.secondary).padding(.top, 6)
                TextEditor(text: $notes)
                    .font(.body)
                    .frame(height: 105)
                    .padding(4)
                    .background(Color.white.opacity(0.02))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.gray.opacity(0.35)))
                    .onChange(of: notes) { _ in refreshSuggestions() }
            }

            if !status.isEmpty {
                Text(status).font(.caption).foregroundColor(.red)
            } else if !seed.fetchError.isEmpty {
                HStack(spacing: 8) {
                    Text(seed.fetchError).font(.caption).foregroundColor(.orange).lineLimit(2)
                    Spacer(minLength: 0)
                    Button("打开授权设置") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")!)
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundColor(.blue)
                    .fixedSize()
                }
            }

            HStack(spacing: 14) {
                Toggle("Private", isOn: $isPrivate)
                Toggle("To Read", isOn: $readLater)
                Spacer()
                Button("Cancel") { onClose() }.keyboardShortcut(.cancelAction)
                Button("Done") { save() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSaving)
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 560)
        .onAppear {
            dir = prefs.defaultDir
            url = seed.url
            title = seed.title
            isPrivate = prefs.isPrivateURL(seed.url)
            refreshSuggestions()
        }
        .onChange(of: seed.url) { new in
            if url.isEmpty {
                url = new
                isPrivate = prefs.isPrivateURL(new)
            }
        }
        .onChange(of: seed.title) { new in
            if title.isEmpty {
                title = new
                refreshSuggestions()
            }
        }
    }

    var suggestionsPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Yours").font(.headline)
            wrapChips(yours, color: .blue) { addTag($0) }
            Divider()
            Text("New").font(.headline)
            wrapChips(suggested, color: ShioriTheme.accent(scheme)) { addTag($0) }
            if yours.isEmpty && suggested.isEmpty {
                Text("保存几条书签后就会出现推荐。").font(.caption).foregroundColor(.secondary)
            }
        }
        .padding(14)
        .frame(width: 280, alignment: .leading)
    }

    func wrapChips(_ items: [String], color: Color, onTap: @escaping (String) -> Void) -> some View {
        Group {
            if items.isEmpty {
                Text("—").font(.caption).foregroundColor(.secondary)
            } else {
                ForEach(items, id: \.self) { item in
                    Button(action: { onTap(item) }) {
                        Text(item).font(.caption).foregroundColor(.white)
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(color.opacity(0.85))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    func commitTagInput(_ raw: String? = nil) {
        let s = raw ?? tagInput
        for t in s.split(whereSeparator: { $0 == "," || $0 == "，" }) {
            addTag(String(t).trimmingCharacters(in: .whitespacesAndNewlines))
        }
        tagInput = ""
    }

    func addTag(_ raw: String) {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty && !tags.contains(t) { tags.append(t) }
    }

    func refreshSuggestions() {
        let d = dir, t = title, n = notes
        DispatchQueue.global(qos: .utility).async {
            let res = Engine.json(["tags", "--dir", d, "--title", t, "--note", n])
            let y = res["yours"] as? [String] ?? []
            let s = res["new"] as? [String] ?? []
            DispatchQueue.main.async {
                yours = Array(y.prefix(10))
                suggested = s
            }
        }
    }

    func save() {
        isSaving = true
        let payload: [String: Any] = [
            "url": url.trimmingCharacters(in: .whitespacesAndNewlines),
            "title": title.trimmingCharacters(in: .whitespacesAndNewlines),
            "tags": tags,
            "note": notes,
            "private": isPrivate,
            "read_later": readLater,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else {
            status = "无法序列化书签数据"
            isSaving = false
            return
        }
        let d = dir
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Engine.run(["add", "--dir", d, json])
            DispatchQueue.main.async {
                if r.status == 0 {
                    onClose()
                } else {
                    var msg = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    if msg.isEmpty, let obj = try? JSONSerialization.jsonObject(with: r.stdout.data(using: .utf8) ?? Data()) as? [String: Any],
                       let items = obj["items"] as? [[String: Any]], let first = items.first, let t = first["title"] as? String {
                        msg = t
                    }
                    status = msg.isEmpty ? "保存失败" : msg
                    isSaving = false
                }
            }
        }
    }
}

// MARK: - Custom hotkey recorder

struct HotkeyRecorder: NSViewRepresentable {
    @Binding var binding: HotkeyBinding
    var onRecord: (HotkeyBinding) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> RecorderButton {
        let b = RecorderButton()
        b.coordinator = context.coordinator
        b.bezelStyle = .rounded
        b.setButtonType(.momentaryChange)
        b.font = .systemFont(ofSize: NSFont.systemFontSize)
        b.title = binding.label
        b.target = b
        b.action = #selector(RecorderButton.beginRecording(_:))
        return b
    }

    func updateNSView(_ b: RecorderButton, context: Context) {
        context.coordinator.parent = self
        if !b.recording { b.title = binding.label }
    }

    final class Coordinator {
        var parent: HotkeyRecorder
        init(parent: HotkeyRecorder) { self.parent = parent }
    }

    final class RecorderButton: NSButton {
        weak var coordinator: Coordinator?
        var recording = false
        private var monitor: Any?

        override var acceptsFirstResponder: Bool { true }

        @objc func beginRecording(_ sender: Any?) {
            stopRecording()
            recording = true
            title = "按下快捷键…"
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
                guard let self = self, self.recording else { return event }
                if event.type == .flagsChanged {
                    self.title = HotkeyBinding.liveLabel(event.modifierFlags)
                    return nil
                }
                if event.keyCode == 53 && event.modifierFlags.isEmpty {
                    self.stopRecording()
                    return nil
                }
                let b = HotkeyBinding.from(event: event)
                self.stopRecording()
                self.coordinator?.parent.onRecord(b)
                return nil
            }
        }

        func stopRecording() {
            recording = false
            if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
            title = coordinator?.parent.binding.label ?? ""
        }

        override func keyDown(with event: NSEvent) {}
        override func flagsChanged(with event: NSEvent) {}
    }
}

// MARK: - Preferences

struct PreferencesView: View {
    @EnvironmentObject var prefs: Prefs
    @State private var selected: Int = 0
    @State private var newDir: String = ""
    @State private var newRule: String = ""
    @State private var status: String = ""

    var body: some View {
        TabView(selection: $selected) {
            generalView.tabItem { Label("General", systemImage: "keyboard") }.tag(0)
            appearanceView.tabItem { Label("Appearance", systemImage: "paintbrush") }.tag(1)
            sourcesView.tabItem { Label("Sources", systemImage: "folder") }.tag(2)
            privacyView.tabItem { Label("Private URLs", systemImage: "lock") }.tag(3)
        }
        .frame(width: 560, height: 420)
        .padding(10)
        .onReceive(NotificationCenter.default.publisher(for: .shioriHotkeyFailed)) { _ in
            prefs.hotkeyWarning = "该组合被系统占用或注册失败，请换一个组合"
        }
    }

    var generalView: some View {
        VStack(alignment: .leading, spacing: 16) {
            GroupBox("Keyboard shortcuts") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("Search bookmarks")
                        Spacer()
                        HotkeyRecorder(binding: $prefs.searchBinding) { prefs.setHotkey($0, for: "search") }
                            .frame(width: 150)
                    }
                    HStack {
                        Text("New bookmark")
                        Spacer()
                        HotkeyRecorder(binding: $prefs.newBinding) { prefs.setHotkey($0, for: "new") }
                            .frame(width: 150)
                    }
                    Text("点击按钮后按下任意组合键（至少含一个修饰键）；按 Esc 取消录制。系统占用的组合会注册失败。")
                        .font(.caption).foregroundColor(.secondary)
                    if !prefs.hotkeyWarning.isEmpty {
                        Text(prefs.hotkeyWarning).font(.caption).foregroundColor(.orange)
                    }
                }
                .padding(6)
            }
            GroupBox("Search") {
                HStack {
                    Text("Visible result items")
                    Spacer()
                    Picker("", selection: $prefs.resultLimit) {
                        ForEach([5, 7, 10, 15, 20], id: \.self) { Text("\($0)").tag($0) }
                    }
                    .pickerStyle(.menu)
                    .frame(width: 70)
                }
                .padding(6)
            }
            GroupBox("Menu bar") {
                Toggle("Show Dock icon", isOn: $prefs.showDockIcon)
                    .padding(6)
            }
            Spacer()
        }
        .padding(12)
    }

    var appearanceView: some View {
        VStack(alignment: .leading, spacing: 16) {
            GroupBox("Appearance") {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Theme", selection: $prefs.appearance) {
                        ForEach(AppearanceMode.allCases) { mode in Text(mode.rawValue).tag(mode) }
                    }
                    .pickerStyle(.radioGroup)
                    Text("选择「跟随系统」时自动匹配 macOS 深色/浅色模式。")
                        .font(.caption).foregroundColor(.secondary)
                }
                .padding(8)
            }
            Spacer()
        }
        .padding(12)
    }

    var sourcesView: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Markdown bookmark folders").font(.headline)
            List {
                ForEach(prefs.dirs, id: \.self) { d in
                    HStack {
                        Image(systemName: "folder.fill").foregroundColor(.blue)
                        VStack(alignment: .leading) {
                            Text(shortPath(d))
                            Text(prefs.defaultDir == d ? "默认" : "").font(.caption2).foregroundColor(.secondary)
                        }
                        Spacer()
                        if prefs.defaultDir != d {
                            Button("设为默认") { prefs.defaultDir = d }.buttonStyle(.link)
                        }
                    }
                }
            }
            .listStyle(.inset)
            HStack {
                TextField("添加文件夹路径（如 ~/Documents/Bookmarks）", text: $newDir)
                Button("+") { prefs.addDir(newDir); newDir = "" }
            }
            HStack {
                Button("打开默认文件夹") {
                    NSWorkspace.shared.open(URL(fileURLWithPath: NSString(string: prefs.defaultDir).expandingTildeInPath))
                }
                Button("从 Pinboard HTML 导入…") { importPinboard() }
                Spacer()
                if !status.isEmpty { Text(status).font(.caption).foregroundColor(.secondary) }
            }
        }
        .padding(12)
    }

    var privacyView: some View {
        VStack(alignment: .leading, spacing: 12) {
            GroupBox {
                Toggle("Mark matching bookmarks as private by default", isOn: $prefs.privateByDefault)
                    .padding(6)
            }
            Text("Wildcard rules").font(.headline)
            List {
                ForEach(prefs.privacyRules) { rule in
                    HStack {
                        Text(rule.pattern).font(.system(.body, design: .monospaced))
                        Spacer()
                        Button(role: .destructive) { prefs.privacyRules.removeAll { $0.id == rule.id } } label: {
                            Image(systemName: "minus.circle")
                        }.buttonStyle(.plain)
                    }
                }
            }
            .listStyle(.inset)
            HStack {
                TextField("例如 https://*.example.com/*", text: $newRule)
                Button("+") {
                    let p = newRule.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !p.isEmpty { prefs.privacyRules.append(PrivacyRule(pattern: p)); newRule = "" }
                }
            }
            Text("支持 * 通配任意字符；新增书签时命中规则会自动勾选 Private。")
                .font(.caption).foregroundColor(.secondary)
        }
        .padding(12)
    }

    func importPinboard() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.html, .plainText]
        panel.allowsMultipleSelection = false
        panel.message = "选择 Pinboard 导出的 HTML 文件"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            let r = Engine.run(["import-pinboard", url.path, "--dir", prefs.defaultDir])
            DispatchQueue.main.async {
                status = r.status == 0 ? "导入完成" : (r.stderr.isEmpty ? "导入失败" : r.stderr)
            }
        }
    }
}
