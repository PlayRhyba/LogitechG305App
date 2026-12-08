import G305Kit
import SwiftUI

struct MenuView: View {
    @Bindable var model: MouseModel
    let actions: ActionsModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if model.connection == .online, let profile = model.profile, model.draft != nil {
                Divider()
                levelPicker(profile)
                Divider()
                ProfileEditor(model: model)
            }
            Divider()
            macActions
            if let message = model.message {
                Text(message.text)
                    .font(.callout)
                    .foregroundStyle(message.isError ? .red : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            footer
        }
        .padding(16)
        .frame(width: 340)
        .task { await model.refresh() }  // runs each time the menu opens
    }

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: model.connection == .online ? "computermouse.fill" : "computermouse")
                .font(.title2)
                .foregroundStyle(model.connection == .online ? .primary : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.connection == .noReceiver ? "G305" : model.name).font(.headline).lineLimit(1)
                Text(model.statusLine).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if model.busy { ProgressView().controlSize(.small) }
            if model.connection == .online, let battery = model.battery { BatteryLabel(battery: battery) }
        }
    }

    private func levelPicker(_ profile: OnboardProfile) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("DPI level").font(.subheadline.weight(.semibold))
            Picker(
                "DPI level",
                selection: Binding(
                    get: { model.currentLevel ?? -1 },
                    set: { index in Task { await model.selectLevel(index) } })
            ) {
                ForEach(Array(profile.dpiLevels.enumerated()), id: \.offset) { index, dpi in
                    Text("\(dpi)").tag(index)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(model.busy)
            Text("Same as pressing the DPI button. The mouse remembers it when switched off.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Summary of the Mac-side rules, with a way into the editor window.
    private var macActions: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Mac button actions").font(.subheadline.weight(.semibold))
                Spacer()
                Button("Edit…") {
                    openWindow(id: ActionsEditor.windowID)
                    NSApplication.shared.activate()
                }
            }
            let enabled = actions.rules.rules.filter(\.enabled)
            if enabled.isEmpty {
                Text("Shortcuts, typed text and per-app actions for buttons 3 and up, while this app runs.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(enabled) { rule in
                    Text("Button \(rule.button) · \(rule.appName ?? "All apps"): \(rule.summary)")
                        .font(.caption).lineLimit(1).truncationMode(.tail)
                }
            }
            if actions.needsAccess {
                AccessBanner(actions: actions)
            } else if let lastRun = actions.lastRun {
                Text(lastRun).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
    }

    private var footer: some View {
        HStack {
            Toggle(
                "Launch at login",
                isOn: Binding(get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) })
            )
            .toggleStyle(.checkbox)
            Spacer()
            Button("Quit") { NSApplication.shared.terminate(nil) }
                .keyboardShortcut("q")
        }
    }
}

/// The settings stored in the mouse's profile, edited as a draft and saved in one write.
struct ProfileEditor: View {
    @Bindable var model: MouseModel

    var body: some View {
        if let draft = Binding($model.draft) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Stored on the mouse").font(.subheadline.weight(.semibold))
                dpiLevels(draft)
                reportRate(draft)
                buttons(draft)
                if !model.draftProblems.isEmpty {
                    Text(model.draftProblems.joined(separator: "\n"))
                        .font(.callout).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Spacer()
                    Button("Revert") { model.revert() }
                        .disabled(!model.hasUnsavedChanges || model.busy)
                    Button("Save to Mouse") { Task { await model.save() } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(!model.hasUnsavedChanges || !model.draftProblems.isEmpty || model.busy)
                }
            }
        }
    }

    private func dpiLevels(_ draft: Binding<ProfileDraft>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("DPI levels")
                Spacer()
                Text("Default").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(draft.wrappedValue.dpiLevels.indices, id: \.self) { index in
                HStack(spacing: 8) {
                    Text("\(index + 1)").monospacedDigit().foregroundStyle(.secondary).frame(width: 14)
                    TextField("DPI", value: draft.dpiLevels[index], format: .number.grouping(.never))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 70)
                        .onSubmit {
                            draft.wrappedValue.dpiLevels[index] =
                                model.dpiCapabilities.nearestAllowed(draft.wrappedValue.dpiLevels[index])
                        }
                    Stepper(
                        "", value: draft.dpiLevels[index],
                        in: dpiBounds, step: model.dpiCapabilities.step
                    )
                    .labelsHidden()
                    Button {
                        draft.wrappedValue.removeLevel(at: index)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.borderless)
                    .disabled(!draft.wrappedValue.canRemoveLevel)
                    .help("Remove this level")
                    Spacer()
                    Image(systemName: draft.wrappedValue.defaultLevel == index ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(draft.wrappedValue.defaultLevel == index ? Color.accentColor : .secondary)
                        .onTapGesture { draft.wrappedValue.defaultLevel = index }
                        .help("Make this the default level")
                        .padding(.trailing, 14)
                }
            }
            Button("Add Level") { draft.wrappedValue.addLevel(model.dpiCapabilities) }
                .buttonStyle(.borderless)
                .disabled(!draft.wrappedValue.canAddLevel)
        }
    }

    private var dpiBounds: ClosedRange<Int> {
        switch model.dpiCapabilities {
        case .range(let lo, let hi, _): return lo...hi
        case .list(let values): return (values.min() ?? 100)...(values.max() ?? 12000)
        }
    }

    private func reportRate(_ draft: Binding<ProfileDraft>) -> some View {
        Picker("Report rate", selection: draft.reportRateHz) {
            ForEach(model.reportRates.sorted(), id: \.self) { hz in
                Text("\(hz) Hz").tag(hz)
            }
        }
    }

    private func buttons(_ draft: Binding<ProfileDraft>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Buttons")
            ForEach(draft.wrappedValue.buttons.indices, id: \.self) { index in
                Picker(buttonName(index), selection: draft.buttons[index]) {
                    ForEach(choices(current: model.profile?.button(at: index)), id: \.bytes) { action in
                        Text(actionName(action)).tag(action)
                    }
                }
            }
        }
    }

    private func buttonName(_ index: Int) -> String {
        index < ProfileDraft.g305ButtonNames.count ? ProfileDraft.g305ButtonNames[index] : "Button \(index + 1)"
    }

    /// The standard actions, plus the saved binding if it's something else (a key, a macro).
    private func choices(current: ButtonBinding?) -> [ButtonBinding] {
        var out = ProfileDraft.standardActions
        if let current, !out.contains(current) { out.append(current) }
        return out
    }

    private func actionName(_ action: ButtonBinding) -> String {
        switch action {
        case .mouseButton(1): return "Left click"
        case .mouseButton(2): return "Right click"
        case .mouseButton(3): return "Middle click"
        case .mouseButton(4): return "Back"
        case .mouseButton(5): return "Forward"
        case .mouseButton(let n): return "Button \(n) (for Mac actions)"
        case .special(ButtonBinding.SpecialAction.dpiCycle.rawValue): return "Cycle DPI"
        case .special(ButtonBinding.SpecialAction.dpiUp.rawValue): return "DPI up"
        case .special(ButtonBinding.SpecialAction.dpiDown.rawValue): return "DPI down"
        case .special(ButtonBinding.SpecialAction.dpiDefault.rawValue): return "Default DPI"
        case .special(ButtonBinding.SpecialAction.dpiShift.rawValue): return "DPI shift (hold)"
        case .disabled: return "Disabled"
        default: return action.description
        }
    }
}

struct BatteryLabel: View {
    let battery: BatteryState

    var body: some View {
        switch battery {
        case .level(let percent, _, let status):
            Label("\(percent)%", systemImage: symbol(percent))
                .labelStyle(.titleAndIcon)
                .font(.callout)
                .foregroundStyle(percent <= 10 ? .red : .secondary)
                .help(status.map { "Battery \(percent)%, " + String(describing: $0) } ?? "Battery \(percent)%")
        case .voltage(let mv, _):
            Text("\(mv) mV").font(.callout).foregroundStyle(.secondary)
        }
    }

    private func symbol(_ percent: Int) -> String {
        switch percent {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}
