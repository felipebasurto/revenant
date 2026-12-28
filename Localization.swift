import Foundation

/// Bundle resolves the user's preferred supported language independently on each Mac.
func L(_ key: String, _ argument: String? = nil) -> String {
    let text = Bundle.main.localizedString(forKey: key, value: nil, table: nil)
    guard let argument = argument else { return text }
    return String(format: text, argument)
}
