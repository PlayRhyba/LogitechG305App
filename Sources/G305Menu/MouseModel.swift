import G305Kit
import Observation
import ServiceManagement

/// Everything the menu shows, kept in step with the mouse.
@MainActor @Observable
final class MouseModel {
    enum Connection: Equatable {
        case noReceiver
        case offline
        case online
    }

    private(set) var connection: Connection = .noReceiver
    private(set) var name = "G305"
    private(set) var battery: BatteryState?
    private(set) var currentDPI: Int?
    private(set) var currentLevel: Int?
    private(set) var profile: OnboardProfile?
    private(set) var dpiCapabilities: DPICapabilities = .range(min: 200, max: 12000, step: 50)
    private(set) var reportRates: [Int] = []
    private(set) var busy = false
    /// The last error or confirmation, shown at the bottom of the menu.
    private(set) var message: Message?
    private(set) var launchAtLogin = SMAppService.mainApp.status == .enabled

    /// Edits not yet saved to the mouse.
    var draft: ProfileDraft?

    struct Message: Equatable {
        var text: String
        var isError: Bool
    }

    private var mouse: G305?
    private var tasks: [Task<Void, Never>] = []

    init() {
        tasks.append(Task { await self.followConnection() })
        tasks.append(Task { await self.refreshPeriodically() })
    }

    // MARK: Derived state

    var hasUnsavedChanges: Bool {
        guard let draft, let profile else { return false }
        return draft != ProfileDraft(profile)
    }

    /// Why the draft can't be saved; empty when it can.
    var draftProblems: [String] {
        guard let draft, let profile else { return [] }
        return draft.applied(to: profile).problems(dpi: dpiCapabilities, reportRates: reportRates)
    }

    var statusLine: String {
        switch connection {
        case .noReceiver: return "Looking for the Lightspeed receiver…"
        case .offline: return "Mouse asleep or switched off"
        case .online:
            guard let currentDPI else { return "Connected" }
            return "\(currentDPI) DPI · \(profile?.reportRateHz ?? 0) Hz"
        }
    }

    // MARK: Following the mouse

    private func followConnection() async {
        while !Task.isCancelled {
            do {
                for try await event in MouseMonitor.events() {
                    await handle(event)
                }
            } catch {
                show(error)
            }
            // The stream only ends on an error; start over after a pause.
            try? await Task.sleep(for: .seconds(3))
        }
    }

    private func handle(_ event: MouseEvent) async {
        switch event {
        case .receiverAttached:
            connection = .offline
        case .receiverDetached:
            mouse = nil
            connection = .noReceiver
        case .mouseOffline:
            mouse = nil
            connection = .offline
        case .mouseOnline(let mouse):
            self.mouse = mouse
            connection = .online
            await load(mouse)
        case .dpiLevelChanged(let level):
            currentLevel = level
            if let levels = profile?.dpiLevels, levels.indices.contains(level) {
                currentDPI = levels[level]
            }
        }
    }

    private func refreshPeriodically() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(300))
            await refresh()
        }
    }

    /// Reads everything after the mouse connects.
    private func load(_ mouse: G305) async {
        await perform {
            self.name = (try? await mouse.name()) ?? "G305"
            self.dpiCapabilities = try await mouse.dpiCapabilities()
            self.reportRates = try await mouse.supportedReportRates()
            let profile = try await mouse.readActiveProfile()
            // Keep unsaved edits across a sleep/wake, unless the profile changed meanwhile.
            if self.profile != profile || self.draft == nil {
                self.draft = ProfileDraft(profile)
            }
            self.profile = profile
            try await self.readLiveState(mouse)
        }
    }

    /// Re-reads what can change behind the app's back: the DPI level (the DPI button),
    /// the battery, and the stored profile (another tool may have written it).
    func refresh() async {
        guard let mouse, !busy else { return }
        await perform {
            try await self.readLiveState(mouse)
            let stored = try await mouse.readActiveProfile()
            guard stored != self.profile else { return }
            // Keep the user's edits only if they had any; otherwise show what's stored now.
            if !self.hasUnsavedChanges { self.draft = ProfileDraft(stored) }
            self.profile = stored
        }
    }

    private func readLiveState(_ mouse: G305) async throws {
        currentLevel = try await mouse.currentDPIIndex()
        currentDPI = try await mouse.dpi()
        battery = try await mouse.battery()
    }

    // MARK: Actions

    /// Switches DPI level, like pressing the DPI button. Doesn't write the profile.
    func selectLevel(_ index: Int) async {
        guard let mouse else { return }
        await perform {
            try await mouse.setCurrentDPIIndex(index)
            try await self.readLiveState(mouse)
        }
    }

    func save() async {
        guard let mouse, let draft, let profile else { return }
        await perform {
            try await mouse.writeProfile(draft.applied(to: profile))
            let saved = try await mouse.readActiveProfile()
            self.profile = saved
            self.draft = ProfileDraft(saved)
            try await self.readLiveState(mouse)
            self.message = Message(text: "Saved to the mouse.", isError: false)
        }
    }

    func revert() {
        guard let profile else { return }
        draft = ProfileDraft(profile)
        message = nil
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            show(error)
        }
        let status = SMAppService.mainApp.status
        launchAtLogin = status == .enabled
        if status == .requiresApproval {
            message = Message(
                text: "Allow G305 under System Settings > General > Login Items.", isError: true)
        }
    }

    // MARK: Helpers

    private func perform(_ work: () async throws -> Void) async {
        busy = true
        defer { busy = false }
        do {
            try await work()
            if message?.isError == true { message = nil }
        } catch {
            show(error)
        }
    }

    private func show(_ error: any Error) {
        message = Message(text: "\(error)", isError: true)
    }
}
