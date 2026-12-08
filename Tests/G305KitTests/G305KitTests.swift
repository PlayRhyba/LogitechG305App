import Foundation
import Testing

@testable import G305Kit

/// Parses "11 01 00 1a ..." into bytes.
func hex(_ s: String) -> [UInt8] { s.split(separator: " ").map { UInt8($0, radix: 16)! } }

/// Parses "11010...", hex without separators, as stored in the backup JSON.
func compactHex(_ s: String) -> [UInt8] {
    var out: [UInt8] = []
    var i = s.startIndex
    while i < s.endIndex {
        let j = s.index(i, offsetBy: 2)
        out.append(UInt8(s[i..<j], radix: 16)!)
        i = j
    }
    return out
}

@Suite struct MessageTests {
    @Test func encodesPingLikeThePythonProbe() {
        let ping = HIDPPMessage.request(device: 1, featureIndex: 0, function: 1, softwareID: 0xA, params: [0, 0, 0x5A])
        #expect(ping.bytes == hex("11 01 00 1a 00 00 5a 00 00 00 00 00 00 00 00 00 00 00 00 00"))
    }

    @Test func encodesShortRegisterRead() {
        let read = HIDPPMessage.registerRequest(device: 0xFF, subID: 0x81, register: 0x00)
        #expect(read.bytes == hex("10 ff 81 00 00 00 00"))
    }

    @Test func matchesReplyAndReturnsPayload() throws {
        let ping = HIDPPMessage.request(device: 1, featureIndex: 0, function: 1, softwareID: 0xA, params: [0, 0, 0x5A])
        let reply = try #require(HIDPPMessage(bytes: hex("11 01 00 1a 04 02 5a 00 00 00 00 00 00 00 00 00 00 00 00 00")))
        guard case .success(let payload) = ping.match(reply) else { Issue.record("no match"); return }
        #expect(Array(payload.prefix(3)) == [4, 2, 0x5A])
    }

    @Test func ignoresRepliesToOtherRequests() throws {
        let ping = HIDPPMessage.request(device: 1, featureIndex: 0, function: 1, softwareID: 0xA)
        let otherSoftwareID = try #require(HIDPPMessage(bytes: hex("11 01 00 1b 04 02 5a")))
        let otherDevice = try #require(HIDPPMessage(bytes: hex("11 02 00 1a 04 02 5a")))
        #expect(ping.match(otherSoftwareID) == nil)
        #expect(ping.match(otherDevice) == nil)
    }

    @Test func decodesHIDPP20Error() throws {
        // Seen in milestone 3: setting the report rate in onboard mode.
        let request = HIDPPMessage.request(device: 1, featureIndex: 9, function: 2, softwareID: 0xA, params: [2])
        let reply = try #require(HIDPPMessage(bytes: hex("11 01 ff 09 2a 02 00 00 00 00 00 00 00 00 00 00 00 00 00 00")))
        #expect(request.match(reply) == .failure(.hidpp20(code: 2)))
    }

    @Test func decodesHIDPP10ErrorForSleepingMouse() throws {
        let ping = HIDPPMessage.request(device: 1, featureIndex: 0, function: 1, softwareID: 0xA)
        let reply = try #require(HIDPPMessage(bytes: hex("10 01 8f 00 1a 09 00")))
        let result = ping.match(reply)
        #expect(result == .failure(.hidpp10(code: 9)))
        if case .failure(let error) = result { #expect(error.isDeviceUnreachable) }
    }

    @Test func rejectsNonHIDPPReports() {
        #expect(HIDPPMessage(bytes: hex("02 00 01 00")) == nil)
        #expect(HIDPPMessage(bytes: hex("11 01")) == nil)
    }

    @Test func parsesConnectionNotifications() throws {
        let down = try #require(HIDPPMessage(bytes: hex("10 01 41 04 61 7d 40")))
        let up = try #require(HIDPPMessage(bytes: hex("10 01 41 04 21 7d 40")))
        #expect(ConnectionNotification(down) == ConnectionNotification(down))
        #expect(ConnectionNotification(down)?.linkEstablished == false)
        #expect(ConnectionNotification(up)?.linkEstablished == true)
        #expect(ConnectionNotification(up)?.deviceIndex == 1)
    }
}

@Suite struct ParserTests {
    @Test func parsesG305DPIRange() {
        // getSensorDpiList reply from the test mouse, after the sensor index.
        let caps = DPICapabilities.parse(hex("00 c8 e0 32 2e e0 00 00 00 00 00 00 00 00 00"))
        #expect(caps == .range(min: 200, max: 12000, step: 50))
        #expect(caps.allows(800))
        #expect(caps.allows(12000))
        #expect(!caps.allows(825))
        #expect(!caps.allows(100))
    }

    @Test func parsesDPIList() {
        #expect(DPICapabilities.parse(hex("01 90 03 20 06 40 00 00")) == .list([400, 800, 1600]))
    }

    @Test func parsesReportRateMask() {
        #expect(ReportRate.supportedRates(mask: 0x8B) == [1000, 500, 250, 125])
    }

    @Test func parsesBatteryStatus() {
        #expect(BatteryState.parseStatus(hex("5a 32 00")) == .level(percent: 90, nextLevel: 50, status: .discharging))
        #expect(BatteryState.parseVoltage(hex("0f a0 80")) == .voltage(millivolts: 4000, charging: true))
    }

    @Test func parsesProfilesDescription() {
        let d = ProfilesDescription(hex("01 03 01 01 01 06 06 00 ff 0a 02 00 00 00 00 00"))
        #expect(d.profileCount == 1)
        #expect(d.buttonCount == 6)
        #expect(d.sectorCount == 6)
        #expect(d.sectorSize == 255)
    }

    @Test func crcMatchesBackedUpUserSectors() throws {
        let backups = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../backups")
        let file = try #require(
            try FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }.first)
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        let sectors = json["sectors"] as! [String: [String: Any]]
        for name in ["0x0000", "0x0001"] {
            let data = compactHex(sectors[name]!["data"] as! String)
            #expect(data.count == 255)
            let stored = UInt16(data[253]) << 8 | UInt16(data[254])
            #expect(CRC16.ccitt(data.prefix(253)) == stored, "sector \(name)")
        }
    }
}

/// A sink that answers each request through a closure, the way a device would.
final class FakeDevice: HIDPPReportSink, @unchecked Sendable {
    let respond: @Sendable ([UInt8]) -> [UInt8]?
    weak var channel: HIDPPChannel?
    private let lock = NSLock()
    private var _sent: [[UInt8]] = []
    var sent: [[UInt8]] { lock.withLock { _sent } }

    init(respond: @escaping @Sendable ([UInt8]) -> [UInt8]?) { self.respond = respond }

    func send(_ report: [UInt8]) async throws {
        lock.withLock { _sent.append(report) }
        if let reply = respond(report), let channel {
            Task { await channel.receive(reply) }
        }
    }
}

@Suite struct ChannelTests {
    @Test func requestGetsReplyAndNotificationsPassThrough() async throws {
        let device = FakeDevice { request in
            // Echo back with params [4, 2, marker], preceded by an unrelated notification.
            var reply = Array(request.prefix(4)) + [4, 2, request[6]]
            reply += Array(repeating: 0, count: 20 - reply.count)
            return reply
        }
        let channel = HIDPPChannel(sink: device)
        device.channel = channel
        await channel.receive(hex("10 01 41 04 61 7d 40"))  // arrives before any request
        let mouse = G305(channel: channel)
        let version = try await mouse.ping()
        #expect(version.major == 4 && version.minor == 2)

        var iterator = channel.notifications.makeAsyncIterator()
        let note = await iterator.next()
        #expect(note.flatMap(ConnectionNotification.init)?.linkEstablished == false)
    }

    @Test func softwareIDsRotateAndRequestsAreSerialised() async throws {
        let device = FakeDevice { request in Array(request.prefix(4)) + [1, 0, 0] + Array(repeating: 0, count: 13) }
        let channel = HIDPPChannel(sink: device)
        device.channel = channel
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<20 {
                group.addTask { _ = try await channel.request(device: 1, featureIndex: 3, function: 1) }
            }
            try await group.waitForAll()
        }
        let ids = device.sent.map { $0[3] & 0x0F }
        #expect(ids.count == 20)
        #expect(!ids.contains(0))
        #expect(Array(ids.prefix(15)).sorted() == Array(1...15))
    }

    @Test func timesOutWhenNothingAnswers() async {
        let channel = HIDPPChannel(sink: FakeDevice { _ in nil }, timeout: .milliseconds(50))
        await #expect(throws: HIDPPError.timeout) {
            _ = try await channel.request(device: 1, featureIndex: 0, function: 1)
        }
    }

    @Test func closeFailsPendingRequest() async {
        let channel = HIDPPChannel(sink: FakeDevice { _ in nil }, timeout: .seconds(5))
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            await channel.close()
        }
        await #expect(throws: HIDPPError.disconnected) {
            _ = try await channel.request(device: 1, featureIndex: 0, function: 1)
        }
    }

    @Test func featureLookupIsCachedAndMissingFeatureThrows() async throws {
        let device = FakeDevice { request in
            // Root.getFeature: answer index 0 (absent) for 0x1001, index 26 for anything else.
            let id = UInt16(request[4]) << 8 | UInt16(request[5])
            let index: UInt8 = id == 0x1001 ? 0 : 26
            return Array(request.prefix(4)) + [index, 0, 1] + Array(repeating: 0, count: 13)
        }
        let channel = HIDPPChannel(sink: device)
        device.channel = channel
        let mouse = G305(channel: channel)
        #expect(try await mouse.featureIndex(0x2201) == 26)
        #expect(try await mouse.featureIndex(0x2201) == 26)
        #expect(device.sent.count == 1)
        await #expect(throws: HIDPPError.featureNotSupported(0x1001)) {
            _ = try await mouse.call(0x1001, 0)
        }
    }
}

/// Sector bytes from the newest backup file.
func backedUpSector(_ name: String) throws -> [UInt8] {
    let backups = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../backups")
    let file = try #require(
        try FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path }.first)
    let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
    let sectors = json["sectors"] as! [String: [String: Any]]
    return compactHex(sectors[name]!["data"] as! String)
}

@Suite struct ProfileTests {
    func factoryProfile() throws -> OnboardProfile {
        OnboardProfile(sector: 1, bytes: try backedUpSector("0x0001"), buttonCount: 6)
    }

    @Test func decodesFactoryProfile() throws {
        let p = try factoryProfile()
        #expect(p.isCRCValid)
        #expect(p.reportRateHz == 1000)
        #expect(p.dpiLevels == [400, 800, 1600, 3200])
        #expect(p.defaultDPIIndex == 1)
        #expect(p.shiftDPIIndex == 0)
        #expect(p.name == nil)
        #expect(p.buttons == [
            .mouseButton(1), .mouseButton(2), .mouseButton(3), .mouseButton(4), .mouseButton(5),
            .special(ButtonBinding.SpecialAction.dpiCycle.rawValue),
        ])
        #expect(p.problems(dpi: .range(min: 200, max: 12000, step: 50), reportRates: [1000, 500, 250, 125]).isEmpty)
    }

    @Test func unchangedProfileSealsToTheSameBytes() throws {
        let p = try factoryProfile()
        #expect(p.sealed() == p.bytes)
    }

    @Test func editsTouchOnlyTheirOwnBytes() throws {
        var p = try factoryProfile()
        let original = p.bytes
        p.dpiLevels = [800, 1600, 2400]
        p.reportRateHz = 500
        p.setButton(at: 5, to: .mouseButton(3))
        let sealed = p.sealed()
        let changed = Set(zip(original, sealed).enumerated().filter { $0.element.0 != $0.element.1 }.map(\.offset))
        let allowed = Set([0] + Array(3...12) + Array(52...55) + [253, 254])
        #expect(changed.isSubset(of: allowed))
        #expect(sealed[0] == 2)
        #expect(Array(sealed[3...12]) == [0x20, 0x03, 0x40, 0x06, 0x60, 0x09, 0, 0, 0, 0])
        #expect(Array(sealed[52...55]) == [0x80, 0x01, 0x00, 0x04])
        let reread = OnboardProfile(sector: 1, bytes: sealed, buttonCount: 6)
        #expect(reread.isCRCValid)
        #expect(reread.dpiLevels == [800, 1600, 2400])
    }

    @Test func refusesBadValues() throws {
        var p = try factoryProfile()
        p.dpiLevels = [400, 825]
        p.defaultDPIIndex = 3
        p.reportRateHz = 333
        let problems = p.problems(dpi: .range(min: 200, max: 12000, step: 50), reportRates: [1000, 500, 250, 125])
        #expect(problems.count == 3)
    }

    @Test func buttonBindingsRoundTrip() {
        let bindings: [ButtonBinding] = [
            .mouseButton(1), .mouseButton(16), .key(usage: 0x04, modifiers: 0x02), .consumer(0x00E9),
            .special(0x05), .macro(page: 3, offset: 0), .disabled,
        ]
        for b in bindings { #expect(ButtonBinding(bytes: b.bytes) == b) }
        #expect(ButtonBinding(name: "dpi-cycle") == .special(0x05))
        #expect(ButtonBinding(name: "back") == .mouseButton(4))
        #expect(ButtonBinding(name: "nonsense") == nil)
    }

    @Test func parsesFactoryDirectory() throws {
        let dir = G305.parseDirectory(try backedUpSector("0x0000"))
        #expect(dir == [ProfileDirectoryEntry(sector: 1, enabled: true)])
    }
}

@Suite struct DraftTests {
    func factoryProfile() throws -> OnboardProfile {
        OnboardProfile(sector: 1, bytes: try backedUpSector("0x0001"), buttonCount: 6)
    }
    let caps = DPICapabilities.range(min: 200, max: 12000, step: 50)

    @Test func unchangedDraftLeavesBytesAlone() throws {
        let p = try factoryProfile()
        #expect(ProfileDraft(p).applied(to: p) == p)
    }

    @Test func draftAppliesItsFields() throws {
        let p = try factoryProfile()
        var d = ProfileDraft(p)
        d.dpiLevels = [800, 1600]
        d.defaultLevel = 1
        d.reportRateHz = 500
        d.buttons[5] = .mouseButton(2)
        let q = d.applied(to: p)
        #expect(q.dpiLevels == [800, 1600])
        #expect(q.defaultDPIIndex == 1)
        #expect(q.reportRateHz == 500)
        #expect(q.button(at: 5) == .mouseButton(2))
        #expect(q.problems(dpi: caps, reportRates: [1000, 500, 250, 125]).isEmpty)
    }

    @Test func removingLevelsKeepsDefaultAndShiftValid() throws {
        let p = try factoryProfile()  // 400, 800*, 1600, 3200; shift on 400
        var d = ProfileDraft(p)
        d.removeLevel(at: 0)
        #expect(d.dpiLevels == [800, 1600, 3200])
        #expect(d.defaultLevel == 0)  // still 800
        d.defaultLevel = 2
        d.removeLevel(at: 2)
        #expect(d.defaultLevel == 1)
        let q = d.applied(to: p)
        #expect(q.shiftDPIIndex == 0)
        #expect(q.problems(dpi: caps, reportRates: [1000]).isEmpty)
    }

    @Test func addLevelDoublesWithinRange() throws {
        var d = ProfileDraft(try factoryProfile())
        d.addLevel(caps)
        #expect(d.dpiLevels.last == 6400)
        #expect(!d.canAddLevel)
        d.addLevel(caps)
        #expect(d.dpiLevels.count == 5)
    }

    @Test func nearestAllowedSnapsToSteps() {
        #expect(caps.nearestAllowed(825) == 850)
        #expect(caps.nearestAllowed(820) == 800)
        #expect(caps.nearestAllowed(50) == 200)
        #expect(caps.nearestAllowed(20000) == 12000)
        #expect(DPICapabilities.list([400, 800]).nearestAllowed(700) == 800)
    }
}

@Suite struct EventTests {
    @Test func recognisesDPILevelChangeEvent() async throws {
        // Onboard profiles at index 7, as on the test mouse.
        let device = FakeDevice { request in
            Array(request.prefix(4)) + [7, 0, 0] + Array(repeating: 0, count: 13)
        }
        let channel = HIDPPChannel(sink: device)
        device.channel = channel
        let mouse = G305(channel: channel)
        _ = try await mouse.featureIndex(FeatureID.onboardProfiles)
        // Captured when pressing the DPI button: level 3, then 0.
        let event = try #require(HIDPPMessage(bytes: hex("11 01 07 10 03 00 00 00 00 00 00 00 00 00 00 00 00 00 00 00")))
        #expect(await mouse.dpiLevelChange(event) == 3)
        // A reply to our own request (non-zero software ID) is not an event.
        let reply = try #require(HIDPPMessage(bytes: hex("11 01 07 1a 03 00 00")))
        #expect(await mouse.dpiLevelChange(reply) == nil)
        let otherFeature = try #require(HIDPPMessage(bytes: hex("11 01 04 10 01 01 01")))
        #expect(await mouse.dpiLevelChange(otherFeature) == nil)
    }
}

@Suite struct ButtonRuleTests {
    let safari = "com.apple.Safari"

    @Test func appRuleBeatsAllAppsRule() {
        let all = ButtonRule(button: 4, steps: [.back])
        let inSafari = ButtonRule(button: 4, appBundleID: safari, steps: [.text("hi")])
        let rules = ButtonRules(rules: [all, inSafari])
        #expect(rules.rule(forButton: 4, inApp: safari) == inSafari)
        #expect(rules.rule(forButton: 4, inApp: "com.apple.finder") == all)
        #expect(rules.rule(forButton: 4, inApp: nil) == all)
        #expect(rules.rule(forButton: 5, inApp: safari) == nil)
    }

    @Test func leftAndRightAreNeverTakenOver() {
        let rules = ButtonRules(rules: [ButtonRule(button: 1, steps: [.back]), ButtonRule(button: 2)])
        #expect(rules.rule(forButton: 1, inApp: nil) == nil)
        #expect(rules.rule(forButton: 2, inApp: nil) == nil)
        #expect(!rules.isActive)
    }

    @Test func disabledRulesAreSkipped() {
        let rules = ButtonRules(rules: [ButtonRule(button: 6, steps: [.back], enabled: false)])
        #expect(rules.rule(forButton: 6, inApp: nil) == nil)
        #expect(!rules.isActive)
    }

    @Test func rulesSurviveJSON() throws {
        let rules = ButtonRules(rules: [
            ButtonRule(button: 6, appBundleID: safari, appName: "Safari", steps: [
                .shortcut(keyCode: 0x11, modifiers: [.command, .shift], keyName: "T"), .delay(milliseconds: 200),
                .text("hello ✓"),
            ])
        ])
        let decoded = try JSONDecoder().decode(ButtonRules.self, from: try JSONEncoder().encode(rules))
        #expect(decoded == rules)
        #expect(decoded.rules[0].summary == "⇧⌘T, then wait 200 ms, then type “hello ✓”")
    }
}
