// The MacBook app around the engine: menu bar icon and the settings window.
import AppKit
import ServiceManagement
import SwiftUI

final class Model: ObservableObject {
    let engine = Engine()
    let jobs = JobQueue()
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
    @Published var atLogin = SMAppService.mainApp.status == .enabled
    @Published var loginError: String?

    init() {
        jobs.endpoint = { [weak self] in self.flatMap { $0.engine.jobEndpoint(found: $0.found) } }
        engine.onFound = { [weak self] in self?.found = $0 }
        engine.onPanel = { [weak self] in self?.panel = $0 }
        engine.onState = { [weak self] state in
            guard let self = self else { return }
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
        switch state {
        case .searching: return "Buscando tu otro Mac…"
        case .connected: return "Conectado"
        case .paused(let why): return why
        case .problem(let what): return what
        }
    }

    var statsText: String? {
        var parts: [String] = []
        if let value = stats.pointer { parts.append(String(format: "ratón %.0f ms", value)) }
        if let value = stats.picture { parts.append(String(format: "imagen %.0f ms", value)) }
        if let value = stats.sound { parts.append(String(format: "sonido %.0f ms", value)) }
        return state == .connected && !parts.isEmpty ? "Retraso: " + parts.joined(separator: " · ") : nil
    }

    func saveHost() {
        typingHost = false
        let name = host.trimmingCharacters(in: .whitespaces)
        guard name != Preferences.host else { return }
        Preferences.host = name
        engine.targetChanged()
    }

    func setAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            log("login item: \(error)")
            loginError = "macOS no lo ha permitido. Míralo en Ajustes del Sistema → General → Ítems de inicio."
        }
        atLogin = SMAppService.mainApp.status == .enabled
    }
}

/// Drop files here, or click to pick them.
private struct DropZone: View {
    let kind: JobKind
    let symbol: String
    let add: ([URL], JobKind) -> Void
    @State private var targeted = false

    var body: some View {
        Button { pickFiles(kind, add) } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.title2)
                Text(kind.name).font(.callout)
            }
            .frame(maxWidth: .infinity, minHeight: 62)
            .contentShape(Rectangle())
            .overlay(RoundedRectangle(cornerRadius: 10)
                .strokeBorder(style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                .foregroundStyle(targeted ? Color.accentColor : Color.secondary.opacity(0.45)))
        }
        .buttonStyle(.plain)
        .dropDestination(for: URL.self) { urls, _ in
            add(urls, kind)
            return true
        } isTargeted: { targeted = $0 }
    }
}

func pickFiles(_ kind: JobKind, _ add: ([URL], JobKind) -> Void) {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    panel.allowedContentTypes = kind == .video ? [.movie] : [.movie, .audio]
    NSApp.activate(ignoringOtherApps: true)
    if panel.runModal() == .OK { add(panel.urls, kind) }
}

private struct JobsSection: View {
    @ObservedObject var jobs: JobQueue

    var body: some View {
        Section {
            HStack(spacing: 10) {
                DropZone(kind: .video, symbol: "film", add: jobs.add)
                DropZone(kind: .transcribe, symbol: "text.bubble", add: jobs.add)
            }
            ForEach(jobs.items.suffix(4)) { item in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Text(item.fraction.map { "\(item.status) · \(Int($0 * 100)) %" } ?? item.status)
                            .font(.caption)
                            .foregroundStyle(item.state == .failed ? Color.red : Color.secondary)
                        if let fraction = item.fraction { ProgressView(value: fraction) }
                    }
                    Spacer()
                    if !item.outputs.isEmpty {
                        Button("Mostrar") { NSWorkspace.shared.activateFileViewerSelecting(item.outputs) }
                    }
                    Button { jobs.remove(item.id) } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .help(item.state == .running ? "Cancelar" : "Quitar de la lista")
                }
            }
        } header: {
            Text("Mándaselo al otro Mac")
        }
    }
}

struct SettingsView: View {
    @ObservedObject var model: Model
    @FocusState private var hostFocused: Bool

    private var dot: Color {
        switch model.state {
        case .connected: return .green
        case .searching: return .orange
        case .paused: return .gray
        case .problem: return .red
        }
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Circle().fill(dot).frame(width: 8, height: 8)
                            Text(model.statusText).font(.headline)
                        }
                        Text(model.statsText ?? (model.state == .searching
                             ? "Enciende el Mac antiguo; se conecta solo." : " "))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("Encender Revenant", isOn: $model.enabled).toggleStyle(.switch).labelsHidden()
                }
            }
            Section {
                Picker("Usar como", selection: $model.mirror) {
                    Text("Pantalla extra").tag(false)
                    Text("Copia de este Mac").tag(true)
                }
                .pickerStyle(.segmented)
                Picker("Imagen", selection: $model.size) {
                    ForEach(PictureSize.allCases, id: \.self) { size in
                        let pixels = size.pixels(for: model.panel)
                        Text("\(size.name) (\(String(pixels.width)) × \(String(pixels.height)))").tag(size)
                    }
                }
                Picker("El otro Mac está", selection: $model.side) {
                    ForEach(Side.allCases, id: \.self) { Text($0.name).tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(model.mirror)
                Toggle(isOn: $model.sound) {
                    Text("Sonido por el otro Mac")
                    Text(SoundCapture.supported ? "Con auriculares o en una llamada, se queda en este." : "Necesita macOS 14.2.")
                }
                .disabled(!SoundCapture.supported)
                Toggle("Abrir al encender el Mac", isOn: Binding(get: { model.atLogin }, set: model.setAtLogin))
                if let error = model.loginError {
                    Text(error).font(.callout).foregroundStyle(.red)
                }
            }
            JobsSection(jobs: model.jobs)
            Section {
                Picker("Mac antiguo", selection: $model.receiver) {
                    Text("El primero que aparezca").tag("")
                    ForEach(model.found, id: \.self) { Text($0).tag($0) }
                    if !model.receiver.isEmpty, !model.found.contains(model.receiver) {
                        Text("\(model.receiver) (apagado)").tag(model.receiver)
                    }
                }
                // A field that is always there gets the cursor when the window opens, along with whatever the user
                // was typing somewhere else.
                if model.typingHost {
                    TextField("Dirección", text: $model.host, prompt: Text("solo si no aparece solo"))
                        .focused($hostFocused)
                        .onAppear { hostFocused = true }
                        .onSubmit(model.saveHost)
                } else {
                    LabeledContent("Dirección") {
                        Button(model.host.isEmpty ? "Automática" : model.host) { model.typingHost = true }
                    }
                }
            } footer: {
                Text("Pulsa Esc en el otro Mac para recuperarlo.").font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .tint(Color(red: 0.48, green: 0.32, blue: 0.98))
        .frame(width: 460)
        .fixedSize()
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
        model.engine.start()

        // `pkill` should leave the iMac as cleanly as the menu does.
        signal(SIGTERM, SIG_IGN)
        quitSignal = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        quitSignal?.setEventHandler { NSApp.terminate(nil) }
        quitSignal?.resume()

        // Opened by hand: show the window. Opened at login: stay in the menu bar.
        let event = NSAppleEventManager.shared().currentAppleEvent
        if event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue != keyAELaunchedAsLogInItem {
            showSettings()
        }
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
        model.engine.stop()
        return .terminateNow
    }

    private func updateIcon() {
        let connected = model.state == .connected
        let image = Bundle.main.url(forResource: "menubar", withExtension: "svg").flatMap(NSImage.init(contentsOf:))
            ?? NSImage(systemSymbolName: "display", accessibilityDescription: "Revenant")
        image?.accessibilityDescription = "Revenant"
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.appearsDisabled = !connected
        statusItem.button?.toolTip = model.statusText
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(NSMenuItem(title: model.statusText, action: nil, keyEquivalent: ""))
        if let stats = model.statsText { menu.addItem(NSMenuItem(title: stats, action: nil, keyEquivalent: "")) }
        menu.addItem(.separator())
        let use = item("Encender Revenant", #selector(toggle))
        use.state = model.enabled ? .on : .off
        menu.addItem(use)
        let sides = NSMenu()
        for side in Side.allCases {
            let choice = item(side.name, #selector(chooseSide))
            choice.representedObject = side.rawValue
            choice.state = model.side == side ? .on : .off
            sides.addItem(choice)
        }
        let parent = NSMenuItem(title: "El otro Mac está", action: nil, keyEquivalent: "")
        parent.submenu = sides
        if !model.mirror { menu.addItem(parent) }
        let copy = item("Copiar este Mac en vez de ampliar", #selector(toggleMirror))
        copy.state = model.mirror ? .on : .off
        menu.addItem(copy)
        if SoundCapture.supported {
            let sound = item("Sonido por el otro Mac", #selector(toggleSound))
            sound.state = model.sound ? .on : .off
            menu.addItem(sound)
        }
        menu.addItem(.separator())
        menu.addItem(item("Comprimir un vídeo en el otro Mac…", #selector(compressVideo)))
        menu.addItem(item("Transcribir en el otro Mac…", #selector(transcribe)))
        menu.addItem(.separator())
        menu.addItem(item("Ajustes…", #selector(showSettings), ","))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Salir", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func item(_ title: String, _ action: Selector, _ key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func toggle() { model.enabled.toggle() }

    @objc private func toggleMirror() { model.mirror.toggle() }
    @objc private func toggleSound() { model.sound.toggle() }

    @objc private func compressVideo() { send(.video) }
    @objc private func transcribe() { send(.transcribe) }

    private func send(_ kind: JobKind) {
        pickFiles(kind) { urls, kind in
            self.model.jobs.add(urls, kind)
            self.showSettings()      // where the progress is
        }
    }

    @objc private func chooseSide(_ sender: NSMenuItem) {
        if let raw = sender.representedObject as? String, let side = Side(rawValue: raw) { model.side = side }
    }

    @objc private func showSettings() {
        if window == nil {
            let created = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(model: model)))
            created.title = "Revenant"
            created.styleMask = [.titled, .closable]
            created.isReleasedWhenClosed = false
            created.delegate = self
            created.center()
            window = created
        }
        model.atLogin = SMAppService.mainApp.status == .enabled
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) { model.saveHost() }

    /// A menu bar app has no menu of its own, and without one ⌘C and ⌘V do nothing in text fields.
    private func installEditMenu() {
        let edit = NSMenu(title: "Edición")
        edit.addItem(withTitle: "Cortar", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copiar", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Pegar", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Seleccionar todo", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(withTitle: "Cerrar", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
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
