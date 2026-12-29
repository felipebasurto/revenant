// The MacBook app around the engine: menu bar icon and the settings window.
import AppKit
import ServiceManagement
import SwiftUI

final class Model: NSObject, ObservableObject, NSSharingServiceDelegate {
    @Published var connectedName: String?
    @Published var cable = false { didSet { changed?() } }
    @Published var needsInvitation = Pairing.key == nil { didSet { changed?() } }
    @Published var invitationNote: String?
    private var started = false
    private var share: NSSharingService?
    private var temporaryInvitation: URL?

    @Published private(set) var checking = false
    var updateLabel: String { checking ? L("updates.checking") : L("updates.check") }
    var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    func checkUpdates() {
        guard !checking else { return }
        checking = true
        Updates.check(current: version) { [self] result in
            let alert = NSAlert()
            var offerDownload = true
            do {
                if let latest = try result.get() {
                    alert.messageText = L("updates.available", latest)
                    alert.informativeText = L("updates.install", version)
                } else {
                    alert.messageText = L("updates.current")
                    alert.informativeText = L("updates.version", version)
                    offerDownload = false
                }
            } catch {
                alert.messageText = L("updates.failed")
                alert.informativeText = L("updates.retry", version)
            }
            checking = false
            if offerDownload { alert.addButton(withTitle: L("updates.download")) }
            alert.addButton(withTitle: offerDownload ? L("close") : L("ok"))
            NSApp.activate(ignoringOtherApps: true)
            if alert.runModal() == .alertFirstButtonReturn && offerDownload { NSWorkspace.shared.open(Updates.releases) }
        }
    }

    func startIfReady() {
        guard !started, !needsInvitation else { return }
        started = true
        engine.start()
    }

    func invite(airDrop: Bool) {
        guard share == nil else { return }
        invitationNote = nil
        let folder: URL
        if airDrop {
            folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        } else {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.message = L("pair.usbHint")
            panel.prompt = L("pair.save")
            guard panel.runModal() == .OK, let url = panel.url else { return }
            folder = url
        }
        let url = folder.appendingPathComponent("Enlazar.revenant")
        do {
            if airDrop { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]) }
            try Pairing.export(to: url)
            if airDrop {
                temporaryInvitation = url
                guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: [url]) else {
                    return endShare(success: false)
                }
                share = service
                service.delegate = self
                service.perform(withItems: [url])
            } else {
                invitationReady()
            }
        } catch {
            if airDrop { try? FileManager.default.removeItem(at: folder) }
            invitationNote = L("pair.failed")
        }
    }

    private func invitationReady() {
        invitationNote = L("pair.ready")
        needsInvitation = false
        startIfReady()
    }

    func clearInvitation() {
        if let url = temporaryInvitation {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        }
        temporaryInvitation = nil
        share = nil
    }

    private func endShare(success: Bool) {
        clearInvitation()
        if success { invitationReady() }
        else { invitationNote = L("pair.unsent") }
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) { endShare(success: true) }
    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) { endShare(success: false) }

    // A Mac can remember a layout from System Settings. Only suggest an edge
    // that actually touches this desktop, even with a third display attached.
    private var automaticEdge: String? {
        guard let main = NSScreen.screens.first?.frame,
              let extra = NSScreen.screens.first(where: { $0.localizedName == "Revenant" })?.frame else { return nil }
        if extra.minY < main.maxY && extra.maxY > main.minY {
            if extra.minX == main.maxX { return L("edge.right") }
            if extra.maxX == main.minX { return L("edge.left") }
        }
        if extra.minX < main.maxX && extra.maxX > main.minX {
            if extra.minY == main.maxY { return L("edge.top") }
            if extra.maxY == main.minY { return L("edge.bottom") }
        }
        return nil
    }

    var guidance: String {
        switch state {
        case .connected:
            if mirror { return L("guide.mirror") }
            let edge: String
            switch side {
            case .left: edge = L("edge.left")
            case .right: edge = L("edge.right")
            case .above: edge = L("edge.top")
            case .asIs:
                guard let actual = automaticEdge else { return L("guide.choose") }
                edge = actual
            }
            return L("guide.drag", edge)
        case .paused: return L("guide.paused")
        case .permission: return L("guide.permission")
        case .problem: return L("guide.problem")
        case .searching:
            if !Preferences.host.isEmpty { return L("guide.address") }
            return L("guide.search")
        }
    }

    let engine = Engine()
    var changed: (() -> Void)?

    @Published var state = LinkState.searching { didSet { changed?() } }
    @Published var stats = LinkStats()
    @Published var enabled = true { didSet { engine.setEnabled(enabled); changed?() } }
    @Published var size = Preferences.size { didSet { Preferences.size = size; engine.pictureChanged() } }
    @Published var mirror = Preferences.mirror {
        didSet { Preferences.mirror = mirror; engine.pictureChanged(); changed?() }
    }
    @Published var sound = Preferences.sound { didSet { Preferences.sound = sound; engine.soundChanged(); changed?() } }
    @Published var receiver = Preferences.receiver {
        didSet { Preferences.receiver = receiver; engine.targetChanged() }
    }
    @Published var found: [String] = []
    @Published var panel = CGSize(width: 2560, height: 1440)
    @Published var side = Preferences.side { didSet { Preferences.side = side; engine.sideChanged(); changed?() } }
    @Published var host = Preferences.host
    @Published var typingHost = false
    @Published var atLogin = false
    @Published var loginError: String?

    override init() {
        super.init()
        engine.onConnection = { [weak self] cable, name in
            self?.connectedName = name
            self?.cable = cable
        }
        engine.onFound = { [weak self] in self?.found = $0 }
        engine.onPanel = { [weak self] in self?.panel = $0 }
        engine.onState = { [weak self] state in
            guard let self = self else { return }
            if state == .connected { self.invitationNote = nil }
            self.state = state
            self.stats = LinkStats()
            // Esc on the iMac pauses from the other end; reflect it without calling back.
            if case .paused = state, self.enabled { self.enabled = false }
        }
        engine.onStats = { [weak self] stats in
            guard let self = self else { return }
            if stats.picture != nil { self.stats.picture = stats.picture }
            if stats.pointer != nil { self.stats.pointer = stats.pointer }
            self.stats.sound = stats.sound      // only while it plays
        }
    }

    var statusText: String {
        if needsInvitation { return L("pair.title") }
        switch state {
        case .searching: return L("status.search")
        case .connected: return cable ? L("status.ethernet") : L("status.wifi")
        case .permission: return L("status.permission")
        case .paused(let why): return why
        case .problem(let what): return what
        }
    }

    func saveHost() {
        typingHost = false
        let name = host.trimmingCharacters(in: .whitespaces)
        guard name != Preferences.host else { return }
        Preferences.host = name
        engine.targetChanged()
    }

    @available(macOS 13, *)
    func setAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            log("login item: \(error)")
            loginError = L("login.failed")
        }
        atLogin = SMAppService.mainApp.status == .enabled
    }
}

/// The two screens show different desktops when extending, the same desktop when mirroring.
@available(macOS 13, *)
private struct DisplayChoice: View {
    let mirror: Bool
    @Binding var selection: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var selected: Bool { mirror == selection }

    private struct PressStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.opacity(configuration.isPressed ? 0.72 : 1)
        }
    }

    var body: some View {
        Button {
            // Rebuilding an active display would move the user's windows.
            if !selected { selection = mirror }
        } label: {
            VStack(spacing: 8) {
                HStack(alignment: .bottom, spacing: 6) {
                    computer(portable: true, green: false)
                    computer(portable: false, green: !mirror)
                }.accessibilityHidden(true)
                Text(mirror ? L("display.mirror") : L("display.extend"))
                    .font(.system(size: 16, weight: .medium))
            }
            .frame(maxWidth: .infinity, minHeight: 116)
            .background(selected ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.035),
                        in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(selected ? Color.accentColor : .secondary.opacity(0.35), lineWidth: selected ? 2 : 1)
            }
            .overlay(alignment: .topTrailing) {
                if selected {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 18))
                        .foregroundStyle(Color.accentColor).padding(10).accessibilityHidden(true)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(PressStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(mirror ? L("display.mirrorHint") : L("display.extendHint"))
        .animation(reduceMotion || NSApp.currentEvent?.type == .keyDown ? nil : .easeOut(duration: 0.15), value: selected)
    }

    private func computer(portable: Bool, green: Bool) -> some View {
        let metal = Color(nsColor: .systemGray).opacity(0.85)
        return VStack(spacing: 0) {
            ZStack {
                Color(red: 0.08, green: 0.08, blue: 0.12)
                Canvas { context, size in
                    let w = size.width, h = size.height
                    let sky = green ? Color(red: 0.57, green: 0.93, blue: 0.84) : Color(red: 0.78, green: 0.72, blue: 1)
                    context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(sky))
                    context.fill(Path(ellipseIn: CGRect(x: w * (green ? 0.57 : 0.18), y: h * 0.17,
                                                       width: h * 0.38, height: h * 0.38)), with: .color(.white.opacity(0.91)))
                    for front in [false, true] {
                        let reverse = green != front
                        var ridge = Path()
                        ridge.move(to: CGPoint(x: 0, y: h * (reverse ? 0.76 : 0.38)))
                        ridge.addCurve(to: CGPoint(x: w, y: h * (reverse ? 0.32 : 0.85)),
                                       control1: CGPoint(x: w * 0.43, y: h * (reverse ? 0.85 : 0.31)),
                                       control2: CGPoint(x: w * 0.54, y: h * (reverse ? 0.35 : 0.80)))
                        ridge.addLine(to: CGPoint(x: w, y: h))
                        ridge.addLine(to: CGPoint(x: 0, y: h))
                        ridge.closeSubpath()
                        let violet = front ? Color(red: 0.24, green: 0.15, blue: 0.59) : Color(red: 0.55, green: 0.39, blue: 0.96)
                        let teal = front ? Color(red: 0.04, green: 0.31, blue: 0.36) : Color(red: 0.08, green: 0.66, blue: 0.60)
                        context.fill(ridge, with: .color(green ? teal : violet))
                    }
                }.clipShape(RoundedRectangle(cornerRadius: 2)).padding(3)
            }
            .frame(width: portable ? 64 : 84, height: portable ? 42 : 52)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.white.opacity(0.24), lineWidth: 0.5))
            if !portable { Rectangle().fill(metal).frame(width: 14, height: 7) }
            Capsule().fill(metal).frame(width: portable ? 74 : 32, height: 3)
        }
    }
}

@available(macOS 13, *)
struct SettingsView: View {
    @ObservedObject var model: Model
    @FocusState private var hostFocused: Bool

    @Environment(\.colorScheme) private var scheme
    @State private var advanced = false

    private var invitation: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L("pair.private")).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(L("pair.airdrop")) { model.invite(airDrop: true) }
                    .buttonStyle(.borderedProminent)
                Button(L("pair.usb")) { model.invite(airDrop: false) }
            }
            .controlSize(.large)
        }
    }

    private var connection: some View {
        Section {
            HStack(alignment: .center, spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    if model.state == .connected, let name = model.connectedName {
                        Text(name).font(.system(size: 21, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                        Label(model.statusText, systemImage: model.cable ? "cable.connector" : "wifi")
                            .foregroundStyle(.secondary)
                    } else {
                        Text(model.statusText).font(.system(size: 20, weight: .semibold))
                        if model.state != .connected {
                            Text(model.guidance).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                Spacer(minLength: 0)
                if model.state == .permission {
                    Button(L("settings.open")) {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                            NSWorkspace.shared.open(url)
                        }
                    }.buttonStyle(.borderedProminent).controlSize(.large)
                } else if case .problem = model.state {
                    Button(L("retry")) { model.engine.targetChanged() }.controlSize(.large)
                } else if model.enabled {
                    Button { model.enabled = false } label: {
                        Label(L("pause"), systemImage: "pause.fill").labelStyle(.titleAndIcon)
                    }.controlSize(.large).accessibilityLabel(L("display.pause"))
                } else {
                    Button(L("resume")) { model.enabled = true }.buttonStyle(.borderedProminent).controlSize(.large)
                }
            }.padding(.vertical, 4)
            if model.state == .searching && (!Preferences.host.isEmpty || !model.receiver.isEmpty) {
                Button(L("find.auto")) {
                    model.host = ""
                    model.saveHost()
                    model.receiver = ""
                }
            }
            if model.state == .searching {
                DisclosureGroup(L("pair.first")) { invitation }
            }
        }
    }

    private func latency(_ label: String, _ ms: Double) -> some View {
        LabeledContent(label, value: String(format: "%.0f ms", ms))
    }

    private var options: some View {
        Section {
            DisclosureGroup(L("options"), isExpanded: $advanced) {
                LabeledContent("Revenant \(model.version)") {
                    Button(model.updateLabel, action: model.checkUpdates).disabled(model.checking)
                }
                Picker(L("size.title"), selection: $model.size) {
                    Text(L("size.normal")).tag(PictureSize.sharp)
                    Text(L("size.large")).tag(PictureSize.medium)
                    Text(L("size.larger")).tag(PictureSize.large)
                }
                Toggle(L("login"), isOn: Binding(get: { model.atLogin }, set: model.setAtLogin))
                if let error = model.loginError { Text(error).foregroundStyle(.red) }
                Picker(L("target"), selection: $model.receiver) {
                    Text(L("target.auto")).tag("")
                    ForEach(model.found, id: \.self) { Text($0).tag($0) }
                    if !model.receiver.isEmpty, !model.found.contains(model.receiver) {
                        Text(L("target.offline", model.receiver)).tag(model.receiver)
                    }
                }.disabled(!Preferences.host.isEmpty)
                if model.typingHost {
                    TextField(L("address.placeholder"), text: $model.host)
                        .focused($hostFocused).onAppear { hostFocused = true }.onSubmit(model.saveHost)
                    Button(L("address.save")) { model.saveHost() }
                } else {
                    LabeledContent(L("address")) {
                        Button(model.host.isEmpty ? L("address.auto") : model.host) { model.typingHost = true }
                    }
                }
                if !Preferences.host.isEmpty {
                    Button(L("address.reset")) { model.host = ""; model.saveHost() }
                }
                if model.state == .connected {
                    if let image = model.stats.picture { latency(L("delay.picture"), image) }
                    if let pointer = model.stats.pointer { latency(L("delay.pointer"), pointer) }
                    if let sound = model.stats.sound { latency(L("delay.sound"), sound) }
                }
                DisclosureGroup(L("pair.another")) { invitation }
            }
        }
    }

    var body: some View {
        Form {
            if model.needsInvitation {
                Section {
                    HStack(spacing: 12) {
                        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52).accessibilityHidden(true)
                        Text(L("pair.title")).font(.title.weight(.semibold))
                    }
                    Text(L("pair.step1"))
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L("pair.step2"))
                        invitation
                    }
                    Text(L("pair.step3"))
                }
            } else {
                connection
            }
            if let note = model.invitationNote {
                Section { Text(note).fixedSize(horizontal: false, vertical: true) }
            }
            if !model.needsInvitation {
                Section {
                    HStack(spacing: 12) {
                        DisplayChoice(mirror: false, selection: $model.mirror)
                        DisplayChoice(mirror: true, selection: $model.mirror)
                    }.padding(.vertical, 4)
                    if !model.mirror || model.state == .connected {
                        VStack(alignment: .leading, spacing: 8) {
                            if !model.mirror {
                                Picker(L("side.title"), selection: $model.side) {
                                    ForEach(Side.allCases, id: \.self) { Text($0.name).tag($0) }
                                }.pickerStyle(.segmented).controlSize(.large)
                            }
                            if model.state == .connected {
                                Text(model.guidance).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
                            }
                        }.padding(.vertical, 4)
                    }
                    Toggle(isOn: $model.sound) {
                        Text(L("sound"))
                        Text(SoundCapture.supported ? L("sound.hint") : L("sound.requires"))
                    }.disabled(!SoundCapture.supported)
                } footer: {
                    if model.state == .connected {
                        Text("display.escape").font(.system(size: 14))
                    }
                }
                options
            }
        }
        .formStyle(.grouped)
        .font(.system(size: 15))
        .accentColor(scheme == .dark ? Color(red: 0.67, green: 0.56, blue: 1) : Color(red: 0.39, green: 0.24, blue: 0.84))
        .frame(width: 560, height: min(model.needsInvitation ? 360 : 524, (NSScreen.main?.visibleFrame.height ?? 700) - 60))
        .onDisappear(perform: model.saveHost)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let model = Model()
    private var statusItem: NSStatusItem!
    private var window: NSWindow?
    private var quitSignal: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        model.changed = { [weak self] in self?.updateIcon() }
        updateIcon()
        installEditMenu()
        model.startIfReady()

        // `pkill` should leave the iMac as cleanly as the menu does.
        signal(SIGTERM, SIG_IGN)
        quitSignal = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        quitSignal?.setEventHandler { NSApp.terminate(nil) }
        quitSignal?.resume()

        // Opened by hand: show the window. Opened at login: stay in the menu bar.
        let event = NSAppleEventManager.shared().currentAppleEvent
        if model.needsInvitation || event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue != keyAELaunchedAsLogInItem {
            showSettings()
        }
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        if model.side == .asIs { model.objectWillChange.send() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showSettings()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Not .terminateLater: when SIGTERM arrives on the main queue, a delayed reply never runs.
        model.saveHost()
        // The menu bar treats an item that vanishes with its app as interrupted and reopens the app.
        NSStatusBar.system.removeStatusItem(statusItem)
        model.clearInvitation()
        model.engine.stop()
        return .terminateNow
    }

    private func updateIcon() {
        let connected = model.state == .connected
        var image = Bundle.main.url(forResource: "menubar", withExtension: "svg").flatMap(NSImage.init(contentsOf:))
        if image == nil, #available(macOS 11, *) {
            image = NSImage(systemSymbolName: "display", accessibilityDescription: "Revenant")
        }
        image?.accessibilityDescription = "Revenant"
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.title = image == nil ? "Revenant" : ""
        statusItem.button?.appearsDisabled = !connected
        statusItem.button?.toolTip = model.statusText
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(NSMenuItem(title: model.statusText, action: nil, keyEquivalent: ""))
        menu.addItem(item(model.needsInvitation ? L("menu.pair") : L("menu.open"), #selector(showSettings), ","))
        let updates = item(model.updateLabel, #selector(checkUpdates))
        if model.checking { updates.action = nil }
        menu.addItem(updates)
        if model.needsInvitation {
            menu.addItem(NSMenuItem(title: L("quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
            return
        }
        menu.addItem(.separator())
        let use = item(model.enabled ? L("display.pause") : L("display.resume"), #selector(toggle))
        menu.addItem(use)
        let sides = NSMenu()
        for side in Side.allCases {
            let choice = item(side.name, #selector(chooseSide))
            choice.representedObject = side.rawValue
            choice.state = model.side == side ? .on : .off
            sides.addItem(choice)
        }
        let parent = NSMenuItem(title: L("side.title"), action: nil, keyEquivalent: "")
        parent.submenu = sides
        if !model.mirror { menu.addItem(parent) }
        let copy = item(L("menu.mirror"), #selector(toggleMirror))
        copy.state = model.mirror ? .on : .off
        menu.addItem(copy)
        if SoundCapture.supported {
            let sound = item(L("sound"), #selector(toggleSound))
            sound.state = model.sound ? .on : .off
            menu.addItem(sound)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: L("quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func item(_ title: String, _ action: Selector, _ key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func checkUpdates() { model.checkUpdates() }

    @objc private func toggle() { model.enabled.toggle() }

    @objc private func toggleMirror() { model.mirror.toggle() }
    @objc private func toggleSound() { model.sound.toggle() }

    @objc private func chooseSide(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let side = Side(rawValue: raw) { model.side = side }
    }

    @objc private func showSettings() {
        if window == nil {
            let controller: NSViewController
            if #available(macOS 13, *) {
                controller = NSHostingController(rootView: SettingsView(model: model))
            } else {
                controller = NSHostingController(rootView: ClassicSettings(model: model))
            }
            let created = NSWindow(contentViewController: controller)
            created.title = "Revenant"
            created.styleMask = [.titled, .closable]
            created.isReleasedWhenClosed = false
            created.delegate = self
            created.center()
            window = created
        }
        if #available(macOS 13, *) { model.atLogin = SMAppService.mainApp.status == .enabled }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) { model.saveHost() }

    /// A menu bar app has no menu of its own, and without one ⌘C and ⌘V do nothing in text fields.
    private func installEditMenu() {
        let edit = NSMenu(title: L("edit"))
        edit.addItem(withTitle: L("cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: L("copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: L("paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: L("selectAll"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(withTitle: L("close"), action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let holder = NSMenuItem()
        holder.submenu = edit
        NSApp.mainMenu = NSMenu()
        NSApp.mainMenu?.addItem(holder)
    }
}

setvbuf(stderr, nil, _IONBF, 0)
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
