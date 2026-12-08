import AppKit
import G305Kit
import Observation

/// The Mac-side button rules, saved in user defaults, and the event tap that runs them.
@MainActor @Observable
final class ActionsModel {
    private static let defaultsKey = "buttonRules"

    var rules: ButtonRules {
        didSet {
            save()
            apply()
        }
    }
    private(set) var isTrusted = ButtonActionTap.isTrusted
    private(set) var isTapRunning = false
    /// The last rule run, for a moment of feedback in the menu.
    private(set) var lastRun: String?

    private let tap = ButtonActionTap()
    private var trustPolling: Task<Void, Never>?

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
            let saved = try? JSONDecoder().decode(ButtonRules.self, from: data)
        {
            rules = saved
        } else {
            rules = ButtonRules()
        }
        tap.onRuleRun = { [weak self] rule in self?.lastRun = "Ran: button \(rule.button) → \(rule.summary)" }
        apply()
    }

    /// True when rules exist but can't run yet.
    var needsAccess: Bool { rules.isActive && !isTrusted }

    func requestAccess() {
        ButtonActionTap.requestTrust()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        watchForTrust()
    }

    func addRule() {
        let used = Set(rules.rules.map(\.button))
        let button = [4, 5, 6, 3, 7, 8].first { !used.contains($0) } ?? 6
        rules.rules.append(ButtonRule(button: button))
    }

    func removeRule(_ id: UUID) {
        rules.rules.removeAll { $0.id == id }
    }

    // MARK: Private

    /// Starts the tap only when there is something to do, so the permission is asked
    /// for only once rules exist.
    private func apply() {
        tap.rules = rules
        isTrusted = ButtonActionTap.isTrusted
        if rules.isActive && isTrusted {
            isTapRunning = tap.start()
        } else {
            tap.stop()
            isTapRunning = false
            if rules.isActive { watchForTrust() }
        }
    }

    /// macOS doesn't announce the permission being granted, so check every two seconds.
    private func watchForTrust() {
        guard trustPolling == nil else { return }
        trustPolling = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard let self else { return }
                if ButtonActionTap.isTrusted {
                    self.trustPolling = nil
                    self.apply()
                    return
                }
            }
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(rules) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}
