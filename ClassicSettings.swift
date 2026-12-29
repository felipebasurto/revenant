// Catalina, Big Sur and Monterey use the same pairing, preferences and connection model as Ventura.
import SwiftUI

struct ClassicSettings: View {
    @ObservedObject var model: Model
    @State private var advanced = false
    @State private var pairing = false

    private var invitation: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("pair.step1"))
            Text(L("pair.step2"))
            HStack {
                Button(L("pair.airdrop")) { self.model.invite(airDrop: true) }
                Button(L("pair.usb")) { self.model.invite(airDrop: false) }
            }
            Text(L("pair.private")).foregroundColor(.secondary)
            Text(L("pair.step3"))
        }.fixedSize(horizontal: false, vertical: true)
    }

    private var connection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.state == .connected, let name = model.connectedName {
                Text(name).font(.headline).lineLimit(1).truncationMode(.middle)
            }
            Text(model.guidance).fixedSize(horizontal: false, vertical: true)
            HStack {
                if model.state == .permission {
                    Button(L("settings.open")) {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                } else if case .problem = model.state {
                    Button(L("retry"), action: model.engine.targetChanged)
                } else {
                    Button(model.enabled ? L("pause") : L("resume")) { self.model.enabled.toggle() }
                }
                if !Preferences.host.isEmpty || !model.receiver.isEmpty {
                    Button(L("find.auto")) {
                        self.model.host = ""
                        self.model.saveHost()
                        self.model.receiver = ""
                    }
                }
            }
            Divider()
            Picker("", selection: $model.mirror) {
                Text(L("display.extend")).tag(false)
                Text(L("display.mirror")).tag(true)
            }.labelsHidden().pickerStyle(SegmentedPickerStyle())
            if !model.mirror {
                Text(L("side.title")).font(.headline)
                Picker(L("side.title"), selection: $model.side) {
                    ForEach(Side.allCases, id: \.self) { Text($0.name).tag($0) }
                }.labelsHidden().pickerStyle(SegmentedPickerStyle())
            }
            if model.state == .connected {
                Text(L("display.escape").replacingOccurrences(of: "**", with: "")).foregroundColor(.secondary)
            }
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker(L("size.title"), selection: $model.size) {
                Text(L("size.normal")).tag(PictureSize.sharp)
                Text(L("size.large")).tag(PictureSize.medium)
                Text(L("size.larger")).tag(PictureSize.large)
            }
            Picker(L("target"), selection: $model.receiver) {
                Text(L("target.auto")).tag("")
                ForEach(model.found, id: \.self) { Text($0).tag($0) }
                if !model.receiver.isEmpty && !model.found.contains(model.receiver) {
                    Text(L("target.offline", model.receiver)).tag(model.receiver)
                }
            }.disabled(!Preferences.host.isEmpty)
            HStack {
                TextField(L("address.placeholder"), text: $model.host, onCommit: model.saveHost)
                Button(L("address.save"), action: model.saveHost)
            }
            Text(L("login.classic")).fixedSize(horizontal: false, vertical: true)
            Text(L("sound") + " · " + L("sound.requires")).foregroundColor(.secondary)
            if let delay = model.stats.picture {
                Text(L("delay.picture") + String(format: "  %.0f ms", delay))
            }
            if let delay = model.stats.pointer {
                Text(L("delay.pointer") + String(format: "  %.0f ms", delay))
            }
            HStack {
                Text("Revenant " + model.version)
                Button(model.updateLabel, action: model.checkUpdates).disabled(model.checking)
            }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52, height: 52)
                    Text(model.statusText).font(.system(size: 20, weight: .semibold))
                }
                if model.needsInvitation { invitation } else { connection }
                if let note = model.invitationNote {
                    Text(note).fixedSize(horizontal: false, vertical: true)
                }
                if !model.needsInvitation {
                    Divider()
                    HStack {
                        Button(L("options")) { self.advanced.toggle() }
                        Button(L("pair.another")) { self.pairing.toggle() }
                    }
                    if pairing { invitation }
                    if advanced { options }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(24)
        }
        .font(.system(size: 15))
        .frame(width: 540, height: min(490, (NSScreen.main?.visibleFrame.height ?? 700) - 60))
        .onDisappear(perform: model.saveHost)
    }
}
