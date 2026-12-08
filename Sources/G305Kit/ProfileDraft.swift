/// The parts of a profile a settings UI edits, kept apart from the profile bytes until saved.
public struct ProfileDraft: Equatable, Sendable {
    public var dpiLevels: [Int]
    /// Index into `dpiLevels`.
    public var defaultLevel: Int
    public var reportRateHz: Int
    public var buttons: [ButtonBinding]

    public init(_ profile: OnboardProfile) {
        dpiLevels = profile.dpiLevels
        defaultLevel = profile.defaultDPIIndex
        reportRateHz = profile.reportRateHz
        buttons = profile.buttons
    }

    /// `profile` with this draft's values. The shift level (only used by a `dpi-shift`
    /// button) is pulled back onto the last level if levels were removed below it.
    public func applied(to profile: OnboardProfile) -> OnboardProfile {
        var out = profile
        out.dpiLevels = dpiLevels
        out.defaultDPIIndex = defaultLevel
        out.shiftDPIIndex = min(out.shiftDPIIndex, max(dpiLevels.count - 1, 0))
        out.reportRateHz = reportRateHz
        for (i, binding) in buttons.enumerated() where out.button(at: i) != binding {
            out.setButton(at: i, to: binding)
        }
        return out
    }

    public var canAddLevel: Bool { dpiLevels.count < OnboardProfile.dpiSlots }
    public var canRemoveLevel: Bool { dpiLevels.count > 1 }

    /// Adds a level above the highest one: double it, within what the sensor allows.
    public mutating func addLevel(_ capabilities: DPICapabilities) {
        guard canAddLevel else { return }
        dpiLevels.append(capabilities.nearestAllowed((dpiLevels.last ?? 400) * 2))
    }

    /// Removes a level, keeping the default on the same level where possible.
    public mutating func removeLevel(at index: Int) {
        guard canRemoveLevel, dpiLevels.indices.contains(index) else { return }
        dpiLevels.remove(at: index)
        if defaultLevel > index || defaultLevel >= dpiLevels.count {
            defaultLevel = max(defaultLevel - 1, 0)
        }
    }

    /// Actions offered for every button. A binding outside this list (a key, macro, …)
    /// should be offered too while it is the current one, so it isn't lost by accident.
    public static let standardActions: [ButtonBinding] = [
        .mouseButton(1), .mouseButton(2), .mouseButton(3), .mouseButton(4), .mouseButton(5),
        // Buttons macOS apps ignore, free for Mac-side button actions.
        .mouseButton(6), .mouseButton(7), .mouseButton(8),
        .special(ButtonBinding.SpecialAction.dpiCycle.rawValue),
        .special(ButtonBinding.SpecialAction.dpiUp.rawValue),
        .special(ButtonBinding.SpecialAction.dpiDown.rawValue),
        .special(ButtonBinding.SpecialAction.dpiDefault.rawValue),
        .special(ButtonBinding.SpecialAction.dpiShift.rawValue),
        .disabled,
    ]

    /// Names for the G305's six buttons, in profile order. Buttons 4 and 5 are named after
    /// what the factory profile has them do.
    public static let g305ButtonNames = [
        "Left button", "Right button", "Wheel click", "Back thumb button", "Forward thumb button", "DPI button",
    ]
}

extension DPICapabilities {
    /// The closest DPI the sensor accepts.
    public func nearestAllowed(_ dpi: Int) -> Int {
        switch self {
        case .range(let lo, let hi, let step):
            let clamped = Swift.min(Swift.max(dpi, lo), hi)
            return lo + Int((Double(clamped - lo) / Double(step)).rounded()) * step
        case .list(let values):
            return values.min(by: { abs($0 - dpi) < abs($1 - dpi) }) ?? dpi
        }
    }

    public var step: Int {
        if case .range(_, _, let step) = self { return step }
        return 50
    }
}
