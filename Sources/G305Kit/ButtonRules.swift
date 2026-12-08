import Foundation

/// Mac-side button actions: what the app does when a mouse button is pressed, run by an
/// event tap while the app is running. These live on the Mac, not in the mouse.

/// Keyboard modifiers for a shortcut step, independent of AppKit and CoreGraphics.
public struct KeyModifiers: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let control = KeyModifiers(rawValue: 1 << 0)
    public static let option = KeyModifiers(rawValue: 1 << 1)
    public static let shift = KeyModifiers(rawValue: 1 << 2)
    public static let command = KeyModifiers(rawValue: 1 << 3)
    public static let function = KeyModifiers(rawValue: 1 << 4)

    /// ⌃⌥⇧⌘ in the order macOS menus show them.
    public var symbols: String {
        var s = ""
        if contains(.control) { s += "⌃" }
        if contains(.option) { s += "⌥" }
        if contains(.shift) { s += "⇧" }
        if contains(.command) { s += "⌘" }
        if contains(.function) { s += "fn " }
        return s
    }
}

public enum MacroStep: Codable, Hashable, Sendable {
    /// A key press with modifiers. `keyCode` is a macOS virtual key code; `keyName` is
    /// what was shown when it was recorded (keyboard layouts differ).
    case shortcut(keyCode: UInt16, modifiers: KeyModifiers, keyName: String)
    /// Text typed as-is, independent of the keyboard layout.
    case text(String)
    case delay(milliseconds: Int)

    public var summary: String {
        switch self {
        case .shortcut(_, let modifiers, let keyName): return modifiers.symbols + keyName
        case .text(let text): return "type “\(text)”"
        case .delay(let ms): return "wait \(ms) ms"
        }
    }

    /// Common shortcuts offered as presets.
    public static let back = MacroStep.shortcut(keyCode: 0x21, modifiers: .command, keyName: "[")
    public static let forward = MacroStep.shortcut(keyCode: 0x1E, modifiers: .command, keyName: "]")
    public static let missionControl = MacroStep.shortcut(keyCode: 0x7E, modifiers: .control, keyName: "↑")
    public static let appExpose = MacroStep.shortcut(keyCode: 0x7D, modifiers: .control, keyName: "↓")
}

public struct ButtonRule: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    /// Mouse button, 1-based as in the profile (3 = middle, 4 = back, 5 = forward, 6+ = extra).
    public var button: Int
    /// nil means every app.
    public var appBundleID: String?
    public var appName: String?
    /// Run in order when the button goes down. Empty means the press is swallowed.
    public var steps: [MacroStep]
    public var enabled: Bool

    public init(
        id: UUID = UUID(), button: Int, appBundleID: String? = nil, appName: String? = nil,
        steps: [MacroStep] = [], enabled: Bool = true
    ) {
        self.id = id
        self.button = button
        self.appBundleID = appBundleID
        self.appName = appName
        self.steps = steps
        self.enabled = enabled
    }

    public var summary: String {
        steps.isEmpty ? "does nothing" : steps.map(\.summary).joined(separator: ", then ")
    }
}

public struct ButtonRules: Codable, Hashable, Sendable {
    /// Left and right click are never taken over, so the mouse can't be made unusable.
    public static let allowedButtons = 3...16

    public var rules: [ButtonRule]

    public init(rules: [ButtonRule] = []) { self.rules = rules }

    /// The rule for a button press in the app with `bundleID`: a rule for that app wins over
    /// an all-apps rule. nil means let the press through unchanged.
    public func rule(forButton button: Int, inApp bundleID: String?) -> ButtonRule? {
        guard Self.allowedButtons.contains(button) else { return nil }
        let candidates = rules.filter { $0.enabled && $0.button == button }
        if let bundleID, let specific = candidates.first(where: { $0.appBundleID == bundleID }) {
            return specific
        }
        return candidates.first(where: { $0.appBundleID == nil })
    }

    /// Whether an event tap is needed at all.
    public var isActive: Bool {
        rules.contains { $0.enabled && Self.allowedButtons.contains($0.button) }
    }
}

