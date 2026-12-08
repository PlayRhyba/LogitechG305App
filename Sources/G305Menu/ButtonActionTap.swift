import AppKit
import CoreGraphics
import G305Kit

/// Catches mouse buttons 3 and up and runs the matching rule instead of passing the click on.
///
/// An active event tap needs the Accessibility permission. CGEvents don't say which mouse
/// they came from, so rules apply to every mouse connected to the Mac.
@MainActor
final class ButtonActionTap {
    var rules = ButtonRules()
    /// Called after a rule runs, for feedback in the UI.
    var onRuleRun: ((ButtonRule) -> Void)?
    private(set) var isRunning = false

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    /// Buttons whose press was taken over, so their drag and release are swallowed too.
    private var held: Set<Int> = []

    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt that leads to Accessibility settings.
    static func requestTrust() {
        // The string value of kAXTrustedCheckOptionPrompt, which Swift 6 flags as shared state.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    /// Returns false if the tap couldn't be created, which means no Accessibility permission.
    @discardableResult
    func start() -> Bool {
        if tap != nil { return true }
        let types: [CGEventType] = [.otherMouseDown, .otherMouseUp, .otherMouseDragged]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard
            let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                eventsOfInterest: mask, callback: tapCallback,
                userInfo: Unmanaged.passUnretained(self).toOpaque())
        else { return false }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        self.source = source
        isRunning = true
        return true
    }

    func stop() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        held = []
        isRunning = false
    }

    /// Returns true to swallow the event. `button` is 1-based.
    fileprivate func handle(_ type: CGEventType, button: Int) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS turns a slow tap off; turn it back on.
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        case .otherMouseDown:
            let app = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            guard let rule = rules.rule(forButton: button, inApp: app) else { return false }
            held.insert(button)
            Task {
                await MacroRunner.run(rule.steps)
                self.onRuleRun?(rule)
            }
            return true
        case .otherMouseDragged:
            return held.contains(button)
        case .otherMouseUp:
            return held.remove(button) != nil
        default:
            return false
        }
    }
}

/// The tap callback runs on the main run loop, where the tap's source was added.
private func tapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, refcon: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let owner = Unmanaged<ButtonActionTap>.fromOpaque(refcon).takeUnretainedValue()
    // CGEvent numbers buttons from 0 (left); rules count from 1 like the profile.
    let button = Int(event.getIntegerValueField(.mouseEventButtonNumber)) + 1
    let swallow = MainActor.assumeIsolated { owner.handle(type, button: button) }
    return swallow ? nil : Unmanaged.passUnretained(event)
}

/// Performs macro steps by posting keyboard events.
@MainActor
enum MacroRunner {
    static func run(_ steps: [MacroStep]) async {
        let source = CGEventSource(stateID: .hidSystemState)
        for step in steps {
            switch step {
            case .shortcut(let keyCode, let modifiers, _):
                press(keyCode, flags: flags(modifiers), source: source)
            case .text(let text):
                type(text, source: source)
            case .delay(let ms):
                try? await Task.sleep(for: .milliseconds(ms))
            }
            // A short gap so apps see separate steps.
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    static func flags(_ m: KeyModifiers) -> CGEventFlags {
        var f: CGEventFlags = []
        if m.contains(.control) { f.insert(.maskControl) }
        if m.contains(.option) { f.insert(.maskAlternate) }
        if m.contains(.shift) { f.insert(.maskShift) }
        if m.contains(.command) { f.insert(.maskCommand) }
        if m.contains(.function) { f.insert(.maskSecondaryFn) }
        return f
    }

    /// Arrow keys, which real keyboards report with the numeric-pad and fn flags.
    private static let arrowKeys: Set<UInt16> = [0x7B, 0x7C, 0x7D, 0x7E]
    /// Other keys real keyboards report with the fn flag: Home, End, Page Up/Down,
    /// Forward Delete, Help and F1–F12.
    private static let functionKeys: Set<UInt16> = [
        0x73, 0x77, 0x74, 0x79, 0x75, 0x72,
        0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D, 0x67, 0x6F,
    ]

    private static func press(_ keyCode: UInt16, flags: CGEventFlags, source: CGEventSource?) {
        // System shortcuts such as ⌃↑ (Mission Control) only match when the synthesized
        // key carries the same flags a physical key press has.
        var flags = flags
        if arrowKeys.contains(keyCode) { flags.formUnion([.maskSecondaryFn, .maskNumericPad]) }
        if functionKeys.contains(keyCode) { flags.insert(.maskSecondaryFn) }
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: down)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
        }
    }

    /// Types text as Unicode, so it doesn't depend on the keyboard layout.
    private static func type(_ text: String, source: CGEventSource?) {
        let units = Array(text.utf16)
        // CGEvent carries at most 20 UTF-16 units per event.
        for start in stride(from: 0, to: units.count, by: 20) {
            var chunk = Array(units[start..<min(start + 20, units.count)])
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                event?.flags = []
                event?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                event?.post(tap: .cghidEventTap)
            }
        }
    }
}
