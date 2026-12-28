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
    var updateLabel: String { checking ? "Buscando actualizaciones…" : "Buscar actualizaciones…" }
    var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }

    func checkUpdates() {
        guard !checking else { return }
        checking = true
        Task { @MainActor in
            let alert = NSAlert()
            var offerDownload = true
            do {
                if let latest = try await Updates.check(current: version) {
                    alert.messageText = "Revenant \(latest) está disponible"
                    alert.informativeText = "Tienes la versión \(version). Descarga el ZIP de GitHub y actualiza las dos apps. Tus Macs seguirán enlazados."
                } else {
                    alert.messageText = "Revenant está al día"
                    alert.informativeText = "Tienes la versión \(version)."
                    offerDownload = false
                }
            } catch {
                alert.messageText = "No se pudo consultar GitHub"
                alert.informativeText = "Comprueba la conexión a internet o abre la página de descargas para consultar la versión. Tienes Revenant \(version)."
            }
            checking = false
            if offerDownload { alert.addButton(withTitle: "Ver descarga en GitHub") }
            alert.addButton(withTitle: offerDownload ? "Cerrar" : "Aceptar")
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
            panel.message = "Elige una memoria USB privada. La invitación permite conectarse a tu Mac. No la guardes en una carpeta compartida."
            panel.prompt = "Guardar invitación"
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
            invitationNote = "No se pudo crear Enlazar.revenant. Elige otra carpeta vacía en tu memoria USB."
        }
    }

    private func invitationReady() {
        invitationNote = "Abre Revenant Receptor en el otro Mac y elige Enlazar.revenant. Después, borra la invitación de Descargas o del USB."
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
        else { invitationNote = "No se envió la invitación. Vuelve a probar o usa una memoria USB." }
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) { endShare(success: true) }
    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: Error) { endShare(success: false) }

    // A Mac can remember a layout from System Settings. Only suggest an edge
    // that actually touches this desktop, even with a third display attached.
    private var automaticEdge: String? {
        guard let main = NSScreen.screens.first?.frame,
              let extra = NSScreen.screens.first(where: { $0.localizedName == "Revenant" })?.frame else { return nil }
        if extra.minY < main.maxY && extra.maxY > main.minY {
            if extra.minX == main.maxX { return "derecho" }
            if extra.maxX == main.minX { return "izquierdo" }
        }
        if extra.minX < main.maxX && extra.maxX > main.minX {
            if extra.minY == main.maxY { return "superior" }
            if extra.maxY == main.minY { return "inferior" }
        }
        return nil
    }

    var guidance: String {
        switch state {
        case .connected:
            if mirror { return "Lo que abras aquí se verá también en el otro Mac." }
            let edge: String
            switch side {
            case .left: edge = "izquierdo"
            case .right: edge = "derecho"
            case .above: edge = "superior"
            case .asIs:
                guard let actual = automaticEdge else { return "Elige dónde está el otro Mac para mover ventanas hacia él." }
                edge = actual
            }
            return "Arrastra una ventana por el borde \(edge) de esta pantalla."
        case .paused: return "El otro Mac vuelve a funcionar por su cuenta."
        case .permission: return "Activa Revenant en Grabación de pantalla. Si macOS lo solicita, cierra y vuelve a abrir la app."
        case .problem: return "Vuelve a intentarlo. Si continúa, prueba a duplicar la pantalla."
        case .searching:
            if !Preferences.host.isEmpty { return "Has indicado una dirección. Prueba a buscar el Mac automáticamente." }
            return "Abre Revenant Receptor en el otro Mac. Conecta los dos con un cable de red o usa la misma Wi-Fi."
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
    @Published var atLogin = SMAppService.mainApp.status == .enabled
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
        if needsInvitation { return "Enlaza tus dos Macs" }
        switch state {
        case .searching: return "Buscando tu otro Mac…"
        case .connected: return cable ? "Conectado por cable" : "Conectado por Wi-Fi"
        case .permission: return "Permite mostrar la pantalla"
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

/// The two screens show different desktops when extending, the same desktop when mirroring.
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
                Text(mirror ? "La misma imagen" : "Pantalla extra")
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
        .accessibilityHint(mirror ? "Muestra lo mismo en las dos pantallas." : "Amplía el escritorio al otro Mac.")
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

struct SettingsView: View {
    @ObservedObject var model: Model
    @FocusState private var hostFocused: Bool

    @Environment(\.colorScheme) private var scheme
    @State private var advanced = false

    private var invitation: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Solo tu otro Mac debe recibir este archivo. Quien lo tenga podrá conectarse.").fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Enviar por AirDrop…") { model.invite(airDrop: true) }
                    .buttonStyle(.borderedProminent)
                Button("Guardar en USB…") { model.invite(airDrop: false) }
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
                    Button("Abrir Ajustes") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                            NSWorkspace.shared.open(url)
                        }
                    }.buttonStyle(.borderedProminent).controlSize(.large)
                } else if case .problem = model.state {
                    Button("Reintentar") { model.engine.targetChanged() }.controlSize(.large)
                } else if model.enabled {
                    Button { model.enabled = false } label: {
                        Label("Pausar", systemImage: "pause.fill").labelStyle(.titleAndIcon)
                    }.controlSize(.large).accessibilityLabel("Pausar pantalla")
                } else {
                    Button("Reanudar") { model.enabled = true }.buttonStyle(.borderedProminent).controlSize(.large)
                }
            }.padding(.vertical, 4)
            if model.state == .searching && (!Preferences.host.isEmpty || !model.receiver.isEmpty) {
                Button("Buscar automáticamente") {
                    model.host = ""
                    model.saveHost()
                    model.receiver = ""
                }
            }
            if model.state == .searching {
                DisclosureGroup("¿Es la primera vez que conectas estos Macs?") { invitation }
            }
        }
    }

    private func latency(_ label: String, _ ms: Double) -> some View {
        LabeledContent("Retraso de \(label.lowercased())", value: String(format: "%.0f ms", ms))
    }

    private var options: some View {
        Section {
            DisclosureGroup("Más opciones", isExpanded: $advanced) {
                LabeledContent("Revenant \(model.version)") {
                    Button(model.updateLabel, action: model.checkUpdates).disabled(model.checking)
                }
                Picker("Tamaño del texto", selection: $model.size) {
                    Text("Normal").tag(PictureSize.sharp)
                    Text("Grande").tag(PictureSize.medium)
                    Text("Muy grande").tag(PictureSize.large)
                }
                Toggle("Abrir al iniciar sesión", isOn: Binding(get: { model.atLogin }, set: model.setAtLogin))
                if let error = model.loginError { Text(error).foregroundStyle(.red) }
                Picker("Conectar con", selection: $model.receiver) {
                    Text("Automático").tag("")
                    ForEach(model.found, id: \.self) { Text($0).tag($0) }
                    if !model.receiver.isEmpty, !model.found.contains(model.receiver) {
                        Text("\(model.receiver) (sin conexión)").tag(model.receiver)
                    }
                }.disabled(!Preferences.host.isEmpty)
                if model.typingHost {
                    TextField("Dirección del otro Mac", text: $model.host)
                        .focused($hostFocused).onAppear { hostFocused = true }.onSubmit(model.saveHost)
                    Button("Guardar dirección") { model.saveHost() }
                } else {
                    LabeledContent("Dirección") {
                        Button(model.host.isEmpty ? "Automática" : model.host) { model.typingHost = true }
                    }
                }
                if !Preferences.host.isEmpty {
                    Button("Volver a la conexión automática") { model.host = ""; model.saveHost() }
                }
                if model.state == .connected {
                    if let image = model.stats.picture { latency("Imagen", image) }
                    if let pointer = model.stats.pointer { latency("Ratón", pointer) }
                    if let sound = model.stats.sound { latency("Sonido", sound) }
                }
                DisclosureGroup("Enlazar otro Mac") { invitation }
            }
        }
    }

    var body: some View {
        Form {
            if model.needsInvitation {
                Section {
                    HStack(spacing: 12) {
                        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52).accessibilityHidden(true)
                        Text("Enlaza tus dos Macs").font(.title.weight(.semibold))
                    }
                    Text("1. Abre Revenant Receptor en el Mac que usarás como pantalla.")
                    VStack(alignment: .leading, spacing: 8) {
                        Text("2. Envía la invitación al otro Mac.")
                        invitation
                    }
                    Text("3. En el otro Mac, elige Enlazar.revenant. Después, borra la invitación.")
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
                                Picker("El otro Mac está", selection: $model.side) {
                                    ForEach(Side.allCases, id: \.self) { Text($0.name).tag($0) }
                                }.pickerStyle(.segmented).controlSize(.large)
                            }
                            if model.state == .connected {
                                Text(model.guidance).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
                            }
                        }.padding(.vertical, 4)
                    }
                    Toggle(isOn: $model.sound) {
                        Text("Sonido en el otro Mac")
                        Text(SoundCapture.supported ? "Durante las llamadas o con auriculares, el sonido se queda aquí." : "Necesitas macOS 14.2.")
                    }.disabled(!SoundCapture.supported)
                } footer: {
                    if model.state == .connected {
                        Text("Pulsa **Esc** en el otro Mac para usarlo por separado.").font(.system(size: 14))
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
        menu.addItem(item(model.needsInvitation ? "Enlazar los Macs…" : "Abrir Revenant…", #selector(showSettings), ","))
        let updates = item(model.updateLabel, #selector(checkUpdates))
        if model.checking { updates.action = nil }
        menu.addItem(updates)
        if model.needsInvitation {
            menu.addItem(NSMenuItem(title: "Salir", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
            return
        }
        menu.addItem(.separator())
        let use = item(model.enabled ? "Pausar pantalla" : "Reanudar pantalla", #selector(toggle))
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
        let copy = item("Duplicar pantalla", #selector(toggleMirror))
        copy.state = model.mirror ? .on : .off
        menu.addItem(copy)
        if SoundCapture.supported {
            let sound = item("Sonido en el otro Mac", #selector(toggleSound))
            sound.state = model.sound ? .on : .off
            menu.addItem(sound)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Salir", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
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
