/// One onboard-profile sector, decoded in place.
///
/// Layout (libratbag's `hidpp20_internal_profile`, profile format 3 on the G305):
///
///     0       report interval in ms
///     1       default DPI level (index into the DPI table)
///     2       shift DPI level (used while a "shift DPI" button is held)
///     3...12  five DPI levels, little-endian u16, 0 = unused
///     13...31 colour, power mode, angle snapping, reserved, power timeouts
///     32...   button bindings, 4 bytes each
///     96...   alternate (G-shift) bindings
///     160...  name, 48 bytes, all 0xFF = no name
///     208...  LED effects
///     last 2  CRC-16/CCITT, big-endian
///
/// Edits change only the bytes they own, so fields this type doesn't model (LEDs,
/// timeouts, alternate bindings) are written back exactly as they were read.
public struct OnboardProfile: Equatable, Sendable {
    public static let dpiSlots = 5
    static let dpiOffset = 3
    static let buttonsOffset = 32
    static let nameOffset = 160
    static let nameLength = 48

    /// Sector the profile was read from.
    public var sector: UInt16
    /// The sector's bytes. The CRC is recomputed by `sealed()`.
    public private(set) var bytes: [UInt8]
    public let buttonCount: Int

    public init(sector: UInt16, bytes: [UInt8], buttonCount: Int) {
        precondition(bytes.count >= Self.nameOffset + Self.nameLength + 2, "sector too small for a profile")
        self.sector = sector
        self.bytes = bytes
        self.buttonCount = buttonCount
    }

    // MARK: CRC

    public var storedCRC: UInt16 { UInt16(bytes[bytes.count - 2]) << 8 | UInt16(bytes[bytes.count - 1]) }
    public var computedCRC: UInt16 { CRC16.ccitt(bytes.dropLast(2)) }
    public var isCRCValid: Bool { storedCRC == computedCRC }

    /// The bytes with a freshly computed CRC, ready to write.
    public func sealed() -> [UInt8] {
        var out = bytes
        let crc = CRC16.ccitt(out.dropLast(2))
        out[out.count - 2] = UInt8(crc >> 8)
        out[out.count - 1] = UInt8(crc & 0xFF)
        return out
    }

    // MARK: Fields

    public var reportRateHz: Int {
        get { bytes[0] > 0 ? 1000 / Int(bytes[0]) : 0 }
        set { bytes[0] = UInt8(clamping: 1000 / max(newValue, 1)) }
    }

    public var defaultDPIIndex: Int {
        get { Int(bytes[1]) }
        set { bytes[1] = UInt8(clamping: newValue) }
    }

    public var shiftDPIIndex: Int {
        get { Int(bytes[2]) }
        set { bytes[2] = UInt8(clamping: newValue) }
    }

    /// The DPI levels in use (leading non-zero slots).
    public var dpiLevels: [Int] {
        get {
            var levels: [Int] = []
            for slot in 0..<Self.dpiSlots {
                let i = Self.dpiOffset + slot * 2
                let value = Int(bytes[i]) | Int(bytes[i + 1]) << 8
                if value == 0 { break }
                levels.append(value)
            }
            return levels
        }
        set {
            for slot in 0..<Self.dpiSlots {
                let value = slot < newValue.count ? newValue[slot] : 0
                let i = Self.dpiOffset + slot * 2
                bytes[i] = UInt8(value & 0xFF)
                bytes[i + 1] = UInt8(value >> 8)
            }
        }
    }

    public var buttons: [ButtonBinding] {
        (0..<buttonCount).map { button(at: $0) }
    }

    public func button(at index: Int) -> ButtonBinding {
        let i = Self.buttonsOffset + index * 4
        return ButtonBinding(bytes: Array(bytes[i..<i + 4]))
    }

    public mutating func setButton(at index: Int, to binding: ButtonBinding) {
        precondition(index >= 0 && index < buttonCount, "no button \(index + 1)")
        let i = Self.buttonsOffset + index * 4
        bytes.replaceSubrange(i..<i + 4, with: binding.bytes)
    }

    /// nil when the name field is unset (all 0xFF).
    public var name: String? {
        let raw = bytes[Self.nameOffset..<Self.nameOffset + Self.nameLength]
        if raw.allSatisfy({ $0 == 0xFF }) { return nil }
        return String(decoding: raw.prefix { $0 != 0 && $0 != 0xFF }, as: UTF8.self)
    }

    // MARK: Validation

    /// Problems that would make the profile unsafe to write; empty when it's fine.
    public func problems(dpi: DPICapabilities, reportRates: [Int]) -> [String] {
        var out: [String] = []
        let levels = dpiLevels
        if levels.isEmpty { out.append("at least one DPI level is needed") }
        for level in levels where !dpi.allows(level) {
            out.append("DPI \(level) not supported: use \(dpi.summary)")
        }
        // Slots after the first unused one must be unused too, or the mouse and this code disagree.
        for slot in levels.count..<Self.dpiSlots {
            let i = Self.dpiOffset + slot * 2
            if bytes[i] != 0 || bytes[i + 1] != 0 { out.append("DPI slot \(slot + 1) is set after an empty slot") }
        }
        if defaultDPIIndex >= levels.count {
            out.append("default DPI level \(defaultDPIIndex + 1) is beyond the \(levels.count) level(s) set")
        }
        if shiftDPIIndex >= levels.count {
            out.append("shift DPI level \(shiftDPIIndex + 1) is beyond the \(levels.count) level(s) set")
        }
        if !reportRates.contains(reportRateHz) || 1000 / reportRateHz != Int(bytes[0]) {
            out.append("report rate \(reportRateHz) Hz not supported: use one of \(reportRates.sorted())")
        }
        return out
    }
}

/// What a button does, from its 4 bytes in the profile.
public enum ButtonBinding: Equatable, Sendable, CustomStringConvertible {
    /// A mouse button, 1-based (1 left, 2 right, 3 middle, 4 back, 5 forward).
    case mouseButton(Int)
    /// A keyboard key: HID usage ID plus modifier bits.
    case key(usage: UInt8, modifiers: UInt8)
    /// A consumer control (media key), HID usage ID.
    case consumer(UInt16)
    /// A firmware function such as DPI cycling; see `SpecialAction`.
    case special(UInt8)
    /// A macro stored elsewhere in onboard memory.
    case macro(page: UInt8, offset: UInt8)
    case disabled
    /// Anything else, kept byte for byte.
    case unknown([UInt8])

    public enum SpecialAction: UInt8, CaseIterable, Sendable {
        case tiltLeft = 0x01, tiltRight, dpiUp, dpiDown, dpiCycle, dpiDefault, dpiShift
        case profileNext, profilePrevious, profileCycle, gShift, batteryIndicator

        public var name: String {
            switch self {
            case .tiltLeft: return "tilt-left"
            case .tiltRight: return "tilt-right"
            case .dpiUp: return "dpi-up"
            case .dpiDown: return "dpi-down"
            case .dpiCycle: return "dpi-cycle"
            case .dpiDefault: return "dpi-default"
            case .dpiShift: return "dpi-shift"
            case .profileNext: return "profile-next"
            case .profilePrevious: return "profile-previous"
            case .profileCycle: return "profile-cycle"
            case .gShift: return "g-shift"
            case .batteryIndicator: return "battery-indicator"
            }
        }
    }

    public init(bytes b: [UInt8]) {
        switch (b[0], b[1]) {
        case (0x80, 0x01):
            let mask = UInt16(b[2]) << 8 | UInt16(b[3])
            if mask != 0, mask & (mask - 1) == 0 {
                self = .mouseButton(mask.trailingZeroBitCount + 1)
            } else {
                self = .unknown(b)
            }
        case (0x80, 0x02): self = .key(usage: b[3], modifiers: b[2])
        case (0x80, 0x03): self = .consumer(UInt16(b[2]) << 8 | UInt16(b[3]))
        case (0x90, _): self = .special(b[1])
        case (0x00, _): self = .macro(page: b[1], offset: b[3])
        case (0xFF, _): self = .disabled
        default: self = .unknown(b)
        }
    }

    public var bytes: [UInt8] {
        switch self {
        case .mouseButton(let n):
            let mask = UInt16(1) << (n - 1)
            return [0x80, 0x01, UInt8(mask >> 8), UInt8(mask & 0xFF)]
        case .key(let usage, let modifiers): return [0x80, 0x02, modifiers, usage]
        case .consumer(let usage): return [0x80, 0x03, UInt8(usage >> 8), UInt8(usage & 0xFF)]
        case .special(let code): return [0x90, code, 0x00, 0x00]
        case .macro(let page, let offset): return [0x00, page, 0x00, offset]
        case .disabled: return [0xFF, 0xFF, 0xFF, 0xFF]
        case .unknown(let raw): return raw
        }
    }

    /// Parses the names `description` prints: left, right, middle, back, forward,
    /// button1...button16, dpi-cycle and the other special names, disabled.
    public init?(name: String) {
        let aliases = ["left": 1, "right": 2, "middle": 3, "back": 4, "forward": 5]
        if let n = aliases[name] {
            self = .mouseButton(n)
        } else if name.hasPrefix("button"), let n = Int(name.dropFirst(6)), (1...16).contains(n) {
            self = .mouseButton(n)
        } else if let special = SpecialAction.allCases.first(where: { $0.name == name }) {
            self = .special(special.rawValue)
        } else if name == "disabled" {
            self = .disabled
        } else {
            return nil
        }
    }

    public var description: String {
        switch self {
        case .mouseButton(let n):
            let names = [1: "left", 2: "right", 3: "middle", 4: "back", 5: "forward"]
            return names[n] ?? "button\(n)"
        case .key(let usage, let modifiers):
            return String(format: "key 0x%02X", usage) + (modifiers != 0 ? String(format: " (modifiers 0x%02X)", modifiers) : "")
        case .consumer(let usage): return String(format: "consumer 0x%04X", usage)
        case .special(let code):
            return SpecialAction(rawValue: code)?.name ?? String(format: "special 0x%02X", code)
        case .macro(let page, let offset): return "macro (page \(page), offset \(offset))"
        case .disabled: return "disabled"
        case .unknown(let raw): return "unknown (\(raw.hexString))"
        }
    }
}
