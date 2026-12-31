import Foundation

/// One key press, such as Shift-Command-S.
public struct MacKeys: Equatable, Sendable {
    public enum Modifier: String, CaseIterable, Sendable { case control, option, shift, command }
    /// A lowercase character like "s", or a name like "return".
    public var key: String
    public var modifiers: Set<Modifier>
    /// Position on a US keyboard.
    public var code: UInt16

    private static let modifierNames: [String: Modifier] = [
        "cmd": .command, "command": .command, "meta": .command, "⌘": .command, "shift": .shift, "⇧": .shift,
        "opt": .option, "option": .option, "alt": .option, "⌥": .option, "ctrl": .control, "control": .control, "^": .control, "⌃": .control,
    ]
    private static let otherNames = [
        "enter": "return", "esc": "escape", "backspace": "delete", "del": "forwarddelete", "arrowup": "up", "arrowdown": "down",
        "arrowleft": "left", "arrowright": "right", "plus": "=", "minus": "-", "comma": ",", "period": ".", "slash": "/", "spacebar": "space",
        "keypadenter": "return", "page_up": "pageup", "page_down": "pagedown",
    ]
    private static let codes: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
        "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29,
        "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "return": 36, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42,
        ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50, "delete": 51, "escape": 53,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
        "home": 115, "pageup": 116, "forwarddelete": 117, "end": 119, "pagedown": 121, "left": 123, "right": 124, "down": 125, "up": 126,
    ]
    private static let shifted: [String: String] = [
        "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "&": "7", "*": "8", "(": "9", ")": "0", "_": "-", "+": "=",
        "{": "[", "}": "]", "|": "\\", ":": ";", "\"": "'", "<": ",", ">": ".", "?": "/", "~": "`",
    ]

    /// Reads "cmd+shift+s". Returns nil if there's a key it doesn't know.
    public init?(_ text: String) {
        var parts = text.lowercased().replacingOccurrences(of: " ", with: "").components(separatedBy: "+")
        // "cmd++" means Command and the plus key.
        if parts.count >= 2, parts.suffix(2) == ["", ""] { parts = parts.dropLast(2) + ["+"] }
        guard var last = parts.popLast(), !last.isEmpty else { return nil }
        var modifiers: Set<Modifier> = []
        for part in parts {
            guard let modifier = Self.modifierNames[part] else { return nil }
            modifiers.insert(modifier)
        }
        last = Self.otherNames[last] ?? last
        if let plain = Self.shifted[last] {
            last = plain
            modifiers.insert(.shift)
        }
        guard let code = Self.codes[last] else { return nil }
        (self.key, self.modifiers, self.code) = (last, modifiers, code)
    }

    func has(_ modifiers: Modifier...) -> Bool { self.modifiers.isSuperset(of: modifiers) }

    /// "Shift Command S", for reading aloud.
    public var spoken: String {
        let name = key == "forwarddelete" ? "Forward Delete" : key.capitalized
        return (Modifier.allCases.filter(modifiers.contains).map(\.rawValue.capitalized) + [name]).joined(separator: " ")
    }

    /// Matches how menus describe their shortcuts: Shift 1, Option 2, Control 4, and 8 for "no Command".
    public func matchesMenu(character: String?, modifiers mask: Int, virtualKey: Int?) -> Bool {
        var wanted: Set<Modifier> = mask & 8 == 0 ? [.command] : []
        if mask & 1 != 0 { wanted.insert(.shift) }
        if mask & 2 != 0 { wanted.insert(.option) }
        if mask & 4 != 0 { wanted.insert(.control) }
        guard var character = character?.lowercased(), !character.isEmpty else {
            return virtualKey.map { $0 == Int(code) } == true && wanted == modifiers
        }
        if let plain = Self.shifted[character] {
            character = plain
            wanted.insert(.shift)
        }
        let special = ["\u{8}": "delete", "\u{7f}": "forwarddelete", "\r": "return", "\u{3}": "return", "\t": "tab", "\u{1b}": "escape", " ": "space"]
        return (special[character] ?? character) == key && wanted == modifiers
    }
}
