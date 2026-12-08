/// HID++ 2.0 feature IDs used by the G305 tools.
public enum FeatureID {
    public static let root: UInt16 = 0x0000
    public static let featureSet: UInt16 = 0x0001
    public static let deviceName: UInt16 = 0x0005
    public static let batteryStatus: UInt16 = 0x1000
    public static let batteryVoltage: UInt16 = 0x1001
    public static let wirelessDeviceStatus: UInt16 = 0x1D4B
    public static let adjustableDPI: UInt16 = 0x2201
    public static let reportRate: UInt16 = 0x8060
    public static let onboardProfiles: UInt16 = 0x8100

    /// Names for the features a G305 lists. Unknown IDs have no entry.
    public static let names: [UInt16: String] = [
        0x0000: "Root", 0x0001: "Feature set", 0x0002: "Feature info", 0x0003: "Device FW version",
        0x0005: "Device name", 0x0007: "Device friendly name", 0x0020: "Config change",
        0x00C2: "DFU control (signed)", 0x00D0: "DFU", 0x1000: "Battery status", 0x1001: "Battery voltage",
        0x1004: "Unified battery", 0x1300: "LED control", 0x1800: "Generic test", 0x1802: "Device reset",
        0x1803: "GPIO access", 0x1805: "OOB state", 0x1806: "Configurable device properties",
        0x1830: "Power modes", 0x1890: "RF test", 0x1D4B: "Wireless device status",
        0x1E00: "Enable hidden features", 0x1EB0: "TDE access", 0x2200: "Mouse pointer",
        0x2201: "Adjustable DPI", 0x2205: "Pointer motion scaling", 0x8060: "Report rate",
        0x8061: "Extended report rate", 0x8070: "Color LED effects", 0x8090: "Mode status",
        0x8100: "Onboard profiles", 0x8110: "Mouse button spy",
    ]
}

public struct FeatureInfo: Equatable, Sendable {
    public var index: UInt8
    public var id: UInt16
    public var type: UInt8
    public var version: UInt8

    public var name: String? { FeatureID.names[id] }
    public var isObsolete: Bool { type & 0x80 != 0 }
    public var isHidden: Bool { type & 0x40 != 0 }
    public var isEngineering: Bool { type & 0x20 != 0 }
}

public enum DPICapabilities: Equatable, Sendable {
    case range(min: Int, max: Int, step: Int)
    case list([Int])

    /// Parses Adjustable DPI getSensorDpiList, starting after the sensor index byte:
    /// big-endian u16 values ending with 0. A value with its top three bits set is a step
    /// size, meaning "every N DPI between the values on either side".
    public static func parse(_ bytes: [UInt8]) -> DPICapabilities {
        var values: [Int] = []
        var i = 0
        while i + 1 < bytes.count {
            let v = Int(bytes[i]) << 8 | Int(bytes[i + 1])
            if v == 0 { break }
            values.append(v)
            i += 2
        }
        if values.count == 3, values[1] >> 13 == 0b111 {
            return .range(min: values[0], max: values[2], step: values[1] & 0x1FFF)
        }
        return .list(values.filter { $0 >> 13 != 0b111 })
    }

    public func allows(_ dpi: Int) -> Bool {
        switch self {
        case .range(let lo, let hi, let step): return dpi >= lo && dpi <= hi && (dpi - lo) % step == 0
        case .list(let values): return values.contains(dpi)
        }
    }

    public var summary: String {
        switch self {
        case .range(let lo, let hi, let step): return "\(lo)–\(hi) in steps of \(step)"
        case .list(let values): return values.map(String.init).joined(separator: ", ")
        }
    }
}

public enum ReportRate {
    /// Report rate getReportRateList: bit n set means an interval of n+1 ms is supported.
    /// Returns rates in Hz, fastest first.
    public static func supportedRates(mask: UInt8) -> [Int] {
        (0..<8).filter { mask & (1 << $0) != 0 }.map { 1000 / ($0 + 1) }
    }
}

public enum BatteryState: Equatable, Sendable, CustomStringConvertible {
    public enum Status: UInt8, Sendable {
        case discharging = 0, recharging, almostFull, full, slowRecharge, invalidBattery, thermalError
    }
    /// Battery status (0x1000): a coarse percentage that moves in steps.
    case level(percent: Int, nextLevel: Int, status: Status?)
    /// Battery voltage (0x1001): raw millivolts.
    case voltage(millivolts: Int, charging: Bool)

    public static func parseStatus(_ p: [UInt8]) -> BatteryState {
        .level(percent: Int(p[0]), nextLevel: Int(p[1]), status: Status(rawValue: p[2]))
    }

    public static func parseVoltage(_ p: [UInt8]) -> BatteryState {
        .voltage(millivolts: Int(p[0]) << 8 | Int(p[1]), charging: p[2] & 0x80 != 0)
    }

    public var description: String {
        switch self {
        case .level(let percent, _, let status):
            return "\(percent)%" + (status.map { ", \($0)" } ?? "")
        case .voltage(let mv, let charging):
            return "\(mv) mV" + (charging ? ", charging" : "")
        }
    }
}

public enum OnboardMode: UInt8, Sendable {
    /// The mouse runs the profile stored in its memory.
    case onboard = 1
    /// The mouse takes live settings from the host and ignores its stored profile.
    case host = 2
}

/// Onboard Profiles getProfilesDescription.
public struct ProfilesDescription: Equatable, Sendable {
    public var memoryModel: UInt8
    public var profileFormat: UInt8
    public var macroFormat: UInt8
    public var profileCount: Int
    public var profileCountOutOfBox: Int
    public var buttonCount: Int
    public var sectorCount: Int
    public var sectorSize: Int

    public init(_ p: [UInt8]) {
        memoryModel = p[0]
        profileFormat = p[1]
        macroFormat = p[2]
        profileCount = Int(p[3])
        profileCountOutOfBox = Int(p[4])
        buttonCount = Int(p[5])
        sectorCount = Int(p[6])
        sectorSize = Int(p[7]) << 8 | Int(p[8])
    }
}

public enum CRC16 {
    /// CRC-16/CCITT-FALSE (initial 0xFFFF, polynomial 0x1021). Onboard profile sectors store
    /// it big-endian in their last two bytes, computed over everything before.
    public static func ccitt<C: Collection>(_ data: C) -> UInt16 where C.Element == UInt8 {
        var crc: UInt16 = 0xFFFF
        for byte in data {
            crc ^= UInt16(byte) << 8
            for _ in 0..<8 {
                crc = crc & 0x8000 != 0 ? (crc << 1) ^ 0x1021 : crc << 1
            }
        }
        return crc
    }
}

/// A G305 (or another HID++ 2.0 mouse) at one device index behind a receiver.
public actor G305 {
    public nonisolated let channel: HIDPPChannel
    public nonisolated let deviceIndex: UInt8
    /// Feature ID -> index, or nil when the device lacks the feature. Indexes stay the same
    /// for a given firmware, so the cache survives the mouse sleeping and waking.
    private var featureIndexes: [UInt16: UInt8?] = [:]

    public init(channel: HIDPPChannel, deviceIndex: UInt8 = 1) {
        self.channel = channel
        self.deviceIndex = deviceIndex
    }

    // MARK: Root and feature discovery

    /// Root getProtocolVersion. Fails with HID++ 1.0 error 0x09 when the mouse is asleep or off.
    public func ping() async throws -> (major: Int, minor: Int) {
        let marker: UInt8 = 0x5A
        let r = try await channel.request(device: deviceIndex, featureIndex: 0, function: 1, params: [0, 0, marker])
        guard r.count >= 3, r[2] == marker else { throw HIDPPError.invalidReply("ping marker mismatch") }
        return (Int(r[0]), Int(r[1]))
    }

    /// The index of a feature, or nil if the device doesn't have it.
    public func featureIndex(_ id: UInt16) async throws -> UInt8? {
        if let cached = featureIndexes[id] { return cached }
        let r = try await channel.request(
            device: deviceIndex, featureIndex: 0, function: 0, params: [UInt8(id >> 8), UInt8(id & 0xFF)])
        let index: UInt8? = r[0] == 0 && id != FeatureID.root ? nil : r[0]
        featureIndexes[id] = index
        return index
    }

    public func hasFeature(_ id: UInt16) async throws -> Bool {
        try await featureIndex(id) != nil
    }

    /// Calls a function of a feature by its ID and returns the reply's parameter bytes.
    public func call(_ feature: UInt16, _ function: UInt8, _ params: [UInt8] = []) async throws -> [UInt8] {
        guard let index = try await featureIndex(feature) else { throw HIDPPError.featureNotSupported(feature) }
        return try await channel.request(device: deviceIndex, featureIndex: index, function: function, params: params)
    }

    public func features() async throws -> [FeatureInfo] {
        let count = try await call(FeatureID.featureSet, 0)[0]
        var out: [FeatureInfo] = []
        for i in 1...count {
            let r = try await call(FeatureID.featureSet, 1, [i])
            let info = FeatureInfo(index: i, id: UInt16(r[0]) << 8 | UInt16(r[1]), type: r[2], version: r[3])
            if featureIndexes[info.id] == nil { featureIndexes[info.id] = i }
            out.append(info)
        }
        return out
    }

    /// True if `message` is this mouse's Wireless Device Status broadcast, which it sends
    /// when it powers on or reconnects. Only knows the feature's index once it has been looked up.
    public func isReconnectBroadcast(_ message: HIDPPMessage) -> Bool {
        guard message.deviceIndex == deviceIndex,
            let cached = featureIndexes[FeatureID.wirelessDeviceStatus], let index = cached
        else { return false }
        return message.subID == index && message.function == 0 && message.softwareID == 0
            && message.payload.first == 1
    }

    /// The new DPI level index if `message` is the Onboard Profiles event the mouse sends
    /// when its DPI level changes (the DPI button), else nil. Only recognised once the
    /// feature's index has been looked up.
    public func dpiLevelChange(_ message: HIDPPMessage) -> Int? {
        guard message.deviceIndex == deviceIndex,
            let cached = featureIndexes[FeatureID.onboardProfiles], let index = cached,
            message.subID == index, message.function == 1, message.softwareID == 0,
            let level = message.payload.first
        else { return nil }
        return Int(level)
    }

    // MARK: Device info

    public func name() async throws -> String {
        let length = Int(try await call(FeatureID.deviceName, 0)[0])
        var bytes: [UInt8] = []
        while bytes.count < length {
            let chunk = try await call(FeatureID.deviceName, 1, [UInt8(bytes.count)])
            bytes += chunk.prefix(length - bytes.count)
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    public func battery() async throws -> BatteryState {
        if try await hasFeature(FeatureID.batteryStatus) {
            return BatteryState.parseStatus(try await call(FeatureID.batteryStatus, 0))
        }
        return BatteryState.parseVoltage(try await call(FeatureID.batteryVoltage, 0))
    }

    // MARK: DPI (0x2201)

    public func dpi(sensor: UInt8 = 0) async throws -> Int {
        let r = try await call(FeatureID.adjustableDPI, 2, [sensor])
        return Int(r[1]) << 8 | Int(r[2])
    }

    public func defaultDPI(sensor: UInt8 = 0) async throws -> Int {
        let r = try await call(FeatureID.adjustableDPI, 2, [sensor])
        return Int(r[3]) << 8 | Int(r[4])
    }

    public func dpiCapabilities(sensor: UInt8 = 0) async throws -> DPICapabilities {
        DPICapabilities.parse(Array(try await call(FeatureID.adjustableDPI, 1, [sensor]).dropFirst()))
    }

    /// Sets the live DPI. Works in both modes, but in onboard mode it only lasts until the
    /// mouse powers off.
    public func setDPI(_ dpi: Int, sensor: UInt8 = 0) async throws {
        let caps = try await dpiCapabilities(sensor: sensor)
        guard caps.allows(dpi) else { throw HIDPPError.invalidValue("DPI \(dpi) not supported: use \(caps.summary)") }
        _ = try await call(FeatureID.adjustableDPI, 3, [sensor, UInt8(dpi >> 8), UInt8(dpi & 0xFF)])
    }

    // MARK: Report rate (0x8060)

    /// Current report rate in Hz.
    public func reportRate() async throws -> Int {
        let ms = Int(try await call(FeatureID.reportRate, 1)[0])
        return ms > 0 ? 1000 / ms : 0
    }

    public func supportedReportRates() async throws -> [Int] {
        ReportRate.supportedRates(mask: try await call(FeatureID.reportRate, 0)[0])
    }

    /// Sets the live report rate. The G305 rejects this in onboard mode (HID++ 2.0 error 0x02).
    public func setReportRate(_ hz: Int) async throws {
        let supported = try await supportedReportRates()
        guard supported.contains(hz) else {
            throw HIDPPError.invalidValue("\(hz) Hz not supported: use one of \(supported.sorted())")
        }
        _ = try await call(FeatureID.reportRate, 2, [UInt8(1000 / hz)])
    }

    // MARK: Onboard profiles (0x8100)

    public func onboardMode() async throws -> OnboardMode {
        let raw = try await call(FeatureID.onboardProfiles, 2)[0]
        guard let mode = OnboardMode(rawValue: raw) else { throw HIDPPError.invalidReply("unknown mode \(raw)") }
        return mode
    }

    /// Switching to onboard reloads the stored profile's DPI and report rate immediately.
    public func setOnboardMode(_ mode: OnboardMode) async throws {
        _ = try await call(FeatureID.onboardProfiles, 1, [mode.rawValue])
    }

    public func profilesDescription() async throws -> ProfilesDescription {
        ProfilesDescription(try await call(FeatureID.onboardProfiles, 0))
    }

    /// Reads a whole onboard-memory sector, 16 bytes at a time. The last read is moved back
    /// so it ends exactly at the sector boundary, since reads past the end fail.
    public func readSector(_ sector: UInt16, size: Int) async throws -> [UInt8] {
        var data = [UInt8](repeating: 0, count: size)
        var offset = 0
        while offset < size {
            let start = min(offset, size - 16)
            let chunk = try await call(
                FeatureID.onboardProfiles, 5,
                [UInt8(sector >> 8), UInt8(sector & 0xFF), UInt8(start >> 8), UInt8(start & 0xFF)])
            data.replaceSubrange(start..<start + 16, with: chunk.prefix(16))
            offset = start + 16
        }
        return data
    }
}
