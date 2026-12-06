import Foundation

/// X11 keysyms are what RFB carries. Printable ASCII is its own keycode;
/// everything else uses the Unicode keysym range, which is how a client sends
/// a character that is not on a US keyboard.
enum RemoteKeysym {
    static let backspace: UInt32 = 0xFF08
    static let tab: UInt32 = 0xFF09
    static let lineFeed: UInt32 = 0xFF0A
    static let escape: UInt32 = 0xFF1B
    static let insert: UInt32 = 0xFF63
    static let delete: UInt32 = 0xFFFF
    static let home: UInt32 = 0xFF50
    static let end: UInt32 = 0xFF57
    static let pageUp: UInt32 = 0xFF55
    static let pageDown: UInt32 = 0xFF56
    static let left: UInt32 = 0xFF51
    static let up: UInt32 = 0xFF52
    static let right: UInt32 = 0xFF53
    static let down: UInt32 = 0xFF54
    static let `return`: UInt32 = 0xFF0D

    /// One Unicode scalar as a keysym, or nil for control codes with no
    /// meaning as typing input.
    static func keysym(for scalar: Unicode.Scalar) -> UInt32? {
        switch scalar.value {
        case 0x08, 0x7F: return backspace
        case 0x09: return tab
        case 0x0A: return lineFeed
        case 0x0D: return `return`
        case 0x1B: return escape
        case 0x20...0x7E: return scalar.value
        default:
            // Unicode keysyms: 0x01000000 plus the code point.
            return scalar.value > 0x7F ? 0x0100_0000 | scalar.value : nil
        }
    }

    static func keysyms(for text: String) -> [UInt32] {
        text.unicodeScalars.compactMap(keysym(for:))
    }
}

/// Modifier keys, held for one keystroke rather than toggled on the server.
/// The remote desktop view keeps them latched so every keystroke carries them,
/// which is what a phone keyboard with no physical modifiers needs.
enum RemoteModifier: String, CaseIterable, Identifiable, Hashable {
    case control
    case alt
    case command
    case shift

    var id: String { rawValue }

    var keysym: UInt32 {
        switch self {
        case .control: return 0xFFE3 // Control_L
        case .alt: return 0xFFE9     // Alt_L — Option on macOS
        case .command: return 0xFFE7 // Meta_L — Command on macOS
        case .shift: return 0xFFE1   // Shift_L
        }
    }

    var label: String {
        switch self {
        case .control: return "⌃"
        case .alt: return "⌥"
        case .command: return "⌘"
        case .shift: return "⇧"
        }
    }

    var name: String {
        switch self {
        case .control: return "Control"
        case .alt: return "Alt or Option"
        case .command: return "Command"
        case .shift: return "Shift"
        }
    }

    /// Key-down order. Release happens in reverse.
    static let ordered: [RemoteModifier] = [.control, .alt, .command, .shift]
}
