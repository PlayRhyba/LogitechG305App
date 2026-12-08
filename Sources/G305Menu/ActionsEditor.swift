import AppKit
import G305Kit
import SwiftUI

/// Window for editing the Mac-side button rules.
struct ActionsEditor: View {
    static let windowID = "button-actions"

    @Bindable var actions: ActionsModel
    /// The stored profile, to show which physical button sends each button number.
    let profile: OnboardProfile?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(
                "These run on this Mac while the G305 app is open, and apply to any mouse. A rule for a specific app wins over an “All apps” rule. Left and right click can't be changed here."
            )
            .font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            if actions.needsAccess {
                AccessBanner(actions: actions)
            }

            ScrollView {
                VStack(spacing: 10) {
                    ForEach($actions.rules.rules) { $rule in
                        RuleEditor(rule: $rule, profile: profile) { actions.removeRule(rule.id) }
                    }
                    if actions.rules.rules.isEmpty {
                        Text("No rules yet. Every button does what the mouse's profile says.")
                            .foregroundStyle(.secondary).padding(.vertical, 20)
                    }
                }
            }

            HStack {
                Button("Add Rule") { actions.addRule() }
                Spacer()
                Text("Tip: set the DPI button to “Button 6” in the menu's profile settings to give it a Mac action.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(16)
        .frame(minWidth: 560, minHeight: 420)
    }
}

struct AccessBanner: View {
    let actions: ActionsModel

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("Button rules need Accessibility access").font(.callout.weight(.semibold))
                Text("Turn on G305 under Privacy & Security > Accessibility. Rules start working as soon as it's on.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Button("Open Settings…") { actions.requestAccess() }
        }
        .padding(10)
        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct RuleEditor: View {
    @Binding var rule: ButtonRule
    let profile: OnboardProfile?
    let onDelete: () -> Void

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Toggle("", isOn: $rule.enabled).labelsHidden().help("Turn this rule on or off")
                    Picker("Button", selection: $rule.button) {
                        ForEach(Array(ButtonRules.allowedButtons.prefix(6)), id: \.self) { n in
                            Text(buttonLabel(n)).tag(n)
                        }
                    }
                    .frame(maxWidth: 260)
                    AppPicker(bundleID: $rule.appBundleID, name: $rule.appName)
                    Spacer()
                    Button(role: .destructive, action: onDelete) { Image(systemName: "trash") }
                        .buttonStyle(.borderless).help("Delete this rule")
                }
                ForEach(rule.steps.indices, id: \.self) { index in
                    StepEditor(step: $rule.steps[index]) { rule.steps.remove(at: index) }
                }
                if rule.steps.isEmpty {
                    Text("No steps: the button press is ignored.").font(.caption).foregroundStyle(.secondary)
                }
                AddStepMenu(steps: $rule.steps)
            }
            .padding(4)
            .opacity(rule.enabled ? 1 : 0.5)
        }
    }

    private func buttonLabel(_ n: Int) -> String {
        let base: String
        switch n {
        case 3: base = "Button 3 (middle)"
        case 4: base = "Button 4 (back)"
        case 5: base = "Button 5 (forward)"
        default: base = "Button \(n)"
        }
        // Which physical buttons send this button number, according to the stored profile.
        let physical = (profile?.buttons ?? []).enumerated()
            .filter { $0.element == .mouseButton(n) }
            .map { $0.offset < ProfileDraft.g305ButtonNames.count ? ProfileDraft.g305ButtonNames[$0.offset] : "Button \($0.offset + 1)" }
        return physical.isEmpty ? base : "\(base) – \(physical.joined(separator: ", "))"
    }
}

struct AppPicker: View {
    @Binding var bundleID: String?
    @Binding var name: String?

    var body: some View {
        Menu(name ?? "All apps") {
            Button("All apps") {
                bundleID = nil
                name = nil
            }
            Divider()
            ForEach(runningApps, id: \.bundleIdentifier) { app in
                Button(app.localizedName ?? app.bundleIdentifier ?? "?") {
                    bundleID = app.bundleIdentifier
                    name = app.localizedName
                }
            }
        }
        .frame(maxWidth: 180)
        .help("Which app this rule applies to. Apps listed are the ones running now.")
    }

    private var runningApps: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil }
            .sorted { ($0.localizedName ?? "") .localizedCaseInsensitiveCompare($1.localizedName ?? "") == .orderedAscending }
    }
}

struct AddStepMenu: View {
    @Binding var steps: [MacroStep]

    var body: some View {
        Menu("Add Step") {
            Button("Keyboard Shortcut") { steps.append(.shortcut(keyCode: 0x31, modifiers: [], keyName: "Space")) }
            Button("Type Text") { steps.append(.text("")) }
            Button("Wait") { steps.append(.delay(milliseconds: 200)) }
            Divider()
            Button("Back (⌘[)") { steps.append(.back) }
            Button("Forward (⌘])") { steps.append(.forward) }
            Button("Mission Control (⌃↑)") { steps.append(.missionControl) }
            Button("App Windows (⌃↓)") { steps.append(.appExpose) }
        }
        .fixedSize()
    }
}

struct StepEditor: View {
    @Binding var step: MacroStep
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.turn.down.right").foregroundStyle(.secondary)
            switch step {
            case .shortcut:
                Text("Press")
                ShortcutRecorder(step: $step).frame(width: 150, height: 22)
            case .text(let text):
                Text("Type")
                TextField("text", text: Binding(get: { text }, set: { step = .text($0) }))
                    .textFieldStyle(.roundedBorder)
            case .delay(let ms):
                Text("Wait")
                TextField("ms", value: Binding(get: { ms }, set: { step = .delay(milliseconds: max(0, min($0, 10_000))) }), format: .number)
                    .textFieldStyle(.roundedBorder).frame(width: 70)
                Text("ms")
            }
            Spacer()
            Button(action: onDelete) { Image(systemName: "minus.circle") }
                .buttonStyle(.borderless).help("Remove this step")
        }
    }
}

/// Click, then press a key combination to record it. Escape cancels.
struct ShortcutRecorder: NSViewRepresentable {
    @Binding var step: MacroStep

    func makeNSView(context: Context) -> RecorderView {
        let view = RecorderView()
        view.onRecord = { keyCode, modifiers, name in
            step = .shortcut(keyCode: keyCode, modifiers: modifiers, keyName: name)
        }
        return view
    }

    func updateNSView(_ view: RecorderView, context: Context) {
        view.onRecord = { keyCode, modifiers, name in
            step = .shortcut(keyCode: keyCode, modifiers: modifiers, keyName: name)
        }
        view.current = step.summary
        view.needsDisplay = true
    }

    final class RecorderView: NSView {
        var onRecord: ((UInt16, KeyModifiers, String) -> Void)?
        var current = ""
        private var recording = false {
            didSet { needsDisplay = true }
        }

        override var acceptsFirstResponder: Bool { true }

        override func mouseDown(with event: NSEvent) {
            recording = true
            window?.makeFirstResponder(self)
        }

        override func resignFirstResponder() -> Bool {
            recording = false
            return true
        }

        // Catch ⌘ combinations before menus do.
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            guard recording else { return false }
            record(event)
            return true
        }

        override func keyDown(with event: NSEvent) {
            guard recording else { return super.keyDown(with: event) }
            record(event)
        }

        private func record(_ event: NSEvent) {
            if event.keyCode == 0x35, event.modifierFlags.intersection(.deviceIndependentFlagsMask).isEmpty {
                recording = false  // Escape alone cancels
                return
            }
            var mods: KeyModifiers = []
            let flags = event.modifierFlags
            if flags.contains(.control) { mods.insert(.control) }
            if flags.contains(.option) { mods.insert(.option) }
            if flags.contains(.shift) { mods.insert(.shift) }
            if flags.contains(.command) { mods.insert(.command) }
            onRecord?(event.keyCode, mods, Self.name(for: event))
            recording = false
        }

        static func name(for event: NSEvent) -> String {
            let special: [UInt16: String] = [
                0x24: "↩", 0x30: "⇥", 0x31: "Space", 0x33: "⌫", 0x35: "⎋", 0x75: "⌦",
                0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑", 0x73: "Home", 0x77: "End",
                0x74: "Page Up", 0x79: "Page Down",
                0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4", 0x60: "F5", 0x61: "F6",
                0x62: "F7", 0x64: "F8", 0x65: "F9", 0x6D: "F10", 0x67: "F11", 0x6F: "F12",
            ]
            if let name = special[event.keyCode] { return name }
            return (event.charactersIgnoringModifiers ?? "?").uppercased()
        }

        override func draw(_ dirtyRect: NSRect) {
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
            (recording ? NSColor.controlAccentColor.withAlphaComponent(0.15) : NSColor.controlBackgroundColor).setFill()
            path.fill()
            (recording ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
            path.stroke()
            let text = recording ? "Type shortcut…" : current
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
                .foregroundColor: recording ? NSColor.secondaryLabelColor : NSColor.labelColor,
            ]
            let size = text.size(withAttributes: attrs)
            text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attrs)
        }
    }
}
