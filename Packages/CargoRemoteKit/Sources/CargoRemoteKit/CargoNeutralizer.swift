import Foundation

/// The title neutralizer (cargo#240): a per-device switch for screenshots. It turns each title into blocks and
/// each poster into a neutral blob, so a picture of the app shows no real title. The switch lives in the
/// defaults of the device and changes nothing on the resident. Each app reads it where it draws a title or an
/// image. The rules (which characters turn into blocks) live here once.
public enum CargoNeutralizer {
    public static let defaultsKey = "cargo.neutralizer"
    public static let block: Character = "█"

    public static var isOn: Bool { UserDefaults.standard.bool(forKey: defaultsKey) }

    /// The text to draw: the text itself while the switch is off, else its blocks.
    public static func shown(_ text: String) -> String {
        isOn ? blocks(text) : text
    }

    public static func shown(_ text: String?) -> String? {
        text.map(shown)
    }

    /// Each letter and digit becomes one block. Spaces and punctuation stay, so the shape of the line stays.
    public static func blocks(_ text: String) -> String {
        String(text.map { $0.isLetter || $0.isNumber ? block : $0 })
    }
}
