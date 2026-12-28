// Run tests/localization.sh after building both apps.
import Foundation

@main struct LocalizationTest {
    static func main() throws {
        let expected = CommandLine.arguments[1]
        let app = Bundle.main
        precondition(app.preferredLocalizations.first == expected, "\(app.preferredLocalizations)")
        let spanish = expected == "es"
        precondition(L("pair.title") == (spanish ? "Enlaza tus dos Macs" : "Pair your Macs"))
        precondition(L("receiver.pair") == (spanish ? "Enlazar" : "Pair"))
        precondition(L("guide.drag", L("edge.left")) == (spanish
            ? "Arrastra una ventana por el borde izquierdo de esta pantalla."
            : "Drag a window past the left edge of this screen."))
        precondition(L("updates.available", "1.2").contains("1.2"))
        precondition(L("pair.step3").contains("Enlazar.revenant") && L("receiver.pairHint").contains("Enlazar.revenant"))

        func table(_ lang: String, _ name: String) throws -> [String: String] {
            let url = app.resourceURL!.appendingPathComponent("\(lang).lproj/\(name).strings")
            return try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil) as! [String: String]
        }
        let en = try table("en", "Localizable")
        let es = try table("es", "Localizable")
        precondition(en.keys == es.keys)
        for (key, text) in en {
            precondition(!text.isEmpty && !es[key]!.isEmpty)
            precondition(text.components(separatedBy: "%@").count == es[key]!.components(separatedBy: "%@").count, key)
            precondition(L(key) == (spanish ? es[key]! : text), key)
        }
        let permission = try table(expected, "InfoPlist")
        var keys = ["NSLocalNetworkUsageDescription"]
        if app.bundleIdentifier == "local.imacpantalla.sender" { keys.append("NSAudioCaptureUsageDescription") }
        for key in keys {
            precondition(permission[key] != nil && app.object(forInfoDictionaryKey: key) as? String == permission[key], key)
        }
        print(app.bundleIdentifier!, expected, en.count, "strings OK")
    }
}
