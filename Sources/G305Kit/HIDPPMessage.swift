/// HID++ wire format: message layout, request/reply matching and errors.
///
/// Every HID++ report starts with the same four bytes:
///
///     [report ID] [device index] [sub-ID / feature index] [address / function+software ID] payload...
///
/// HID++ 1.0 (spoken by the receiver) calls byte 2 the sub-ID and byte 3 the address.
/// HID++ 2.0 (spoken by the mouse) calls byte 2 the feature index and byte 3 the
/// function number (high nibble) plus a software ID (low nibble) that the device echoes.
public enum HIDPP {
    public static let shortReportID: UInt8 = 0x10
    public static let longReportID: UInt8 = 0x11
    public static let shortLength = 7
    public static let longLength = 20

    /// Device index of the receiver itself; paired devices are 1...6.
    public static let receiverIndex: UInt8 = 0xFF

    /// Sub-ID of a HID++ 1.0 error reply.
    static let hidpp10ErrorSubID: UInt8 = 0x8F
    /// Feature index of a HID++ 2.0 error reply.
    static let hidpp20ErrorFeatureIndex: UInt8 = 0xFF
}

public struct HIDPPMessage: Equatable, Sendable, CustomStringConvertible {
    public var reportID: UInt8
    public var deviceIndex: UInt8
    /// HID++ 2.0 feature index, or HID++ 1.0 sub-ID.
    public var subID: UInt8
    /// HID++ 2.0 function (high nibble) and software ID (low nibble), or HID++ 1.0 address.
    public var address: UInt8
    /// Everything after the first four bytes.
    public var payload: [UInt8]

    public init(reportID: UInt8, deviceIndex: UInt8, subID: UInt8, address: UInt8, payload: [UInt8] = []) {
        self.reportID = reportID
        self.deviceIndex = deviceIndex
        self.subID = subID
        self.address = address
        self.payload = payload
    }

    /// Parses a raw input report (including its report ID byte). Returns nil for anything
    /// that isn't a HID++ short or long report.
    public init?<C: Collection>(bytes: C) where C.Element == UInt8 {
        let b = Array(bytes)
        guard b.count >= 4, b[0] == HIDPP.shortReportID || b[0] == HIDPP.longReportID else { return nil }
        self.init(reportID: b[0], deviceIndex: b[1], subID: b[2], address: b[3], payload: Array(b[4...]))
    }

    /// A HID++ 2.0 request, always sent as a long report.
    public static func request(
        device: UInt8, featureIndex: UInt8, function: UInt8, softwareID: UInt8, params: [UInt8] = []
    ) -> HIDPPMessage {
        precondition(function < 16 && softwareID < 16, "function and software ID are 4-bit values")
        precondition(params.count <= HIDPP.longLength - 4, "too many parameters for a long report")
        return HIDPPMessage(
            reportID: HIDPP.longReportID, deviceIndex: device, subID: featureIndex,
            address: function << 4 | softwareID, payload: params)
    }

    /// A HID++ 1.0 register request (sub-ID 0x80/0x81 for short registers), sent as a short report.
    public static func registerRequest(device: UInt8, subID: UInt8, register: UInt8, params: [UInt8] = [])
        -> HIDPPMessage
    {
        precondition(params.count <= HIDPP.shortLength - 4, "too many parameters for a short report")
        return HIDPPMessage(
            reportID: HIDPP.shortReportID, deviceIndex: device, subID: subID, address: register, payload: params)
    }

    public var function: UInt8 { address >> 4 }
    public var softwareID: UInt8 { address & 0x0F }

    /// The report as sent on the wire: report ID first, zero-padded to the report's length.
    public var bytes: [UInt8] {
        let length = reportID == HIDPP.shortReportID ? HIDPP.shortLength : HIDPP.longLength
        var out = [reportID, deviceIndex, subID, address] + payload
        if out.count < length { out += Array(repeating: 0, count: length - out.count) }
        return Array(out.prefix(length))
    }

    public var description: String { bytes.hexString }
}

public enum HIDPPReply: Equatable, Sendable {
    case success([UInt8])
    case failure(HIDPPError)
}

extension HIDPPMessage {
    /// How `reply` answers this request: its payload, an error, or nil if it is
    /// something else (a notification, or the answer to a different request).
    public func match(_ reply: HIDPPMessage) -> HIDPPReply? {
        guard reply.deviceIndex == deviceIndex else { return nil }
        // Error replies: [8F or FF] [our sub-ID] [our address] [error code]
        if reply.subID == HIDPP.hidpp10ErrorSubID || reply.subID == HIDPP.hidpp20ErrorFeatureIndex,
            reply.address == subID, reply.payload.count >= 2, reply.payload[0] == address
        {
            let code = reply.payload[1]
            return .failure(reply.subID == HIDPP.hidpp10ErrorSubID ? .hidpp10(code: code) : .hidpp20(code: code))
        }
        if reply.subID == subID, reply.address == address {
            return .success(reply.payload)
        }
        return nil
    }
}

public enum HIDPPError: Error, Equatable, Sendable, CustomStringConvertible {
    /// Error code from the receiver (HID++ 1.0).
    case hidpp10(code: UInt8)
    /// Error code from the device (HID++ 2.0).
    case hidpp20(code: UInt8)
    case timeout
    case featureNotSupported(UInt16)
    /// The receiver was unplugged or the connection was closed while waiting.
    case disconnected
    case invalidReply(String)
    case invalidValue(String)

    /// HID++ 1.0 0x09 is what the receiver answers when the paired mouse is asleep or off.
    public var isDeviceUnreachable: Bool {
        switch self {
        case .hidpp10(code: 0x09), .hidpp10(code: 0x08), .timeout: return true
        default: return false
        }
    }

    public var description: String {
        switch self {
        case .hidpp10(let code):
            let names: [UInt8: String] = [
                0x01: "invalid sub-ID", 0x02: "invalid address", 0x03: "invalid value", 0x04: "connection failed",
                0x05: "too many devices", 0x06: "already exists", 0x07: "busy",
                0x08: "unknown device (nothing paired in this slot)",
                0x09: "resource error (device asleep or out of range?)", 0x0A: "request unavailable",
                0x0B: "invalid parameter value", 0x0C: "wrong PIN code",
            ]
            return String(format: "HID++ 1.0 error 0x%02X: ", code) + (names[code] ?? "unknown")
        case .hidpp20(let code):
            let names: [UInt8: String] = [
                0x01: "unknown", 0x02: "invalid argument", 0x03: "out of range", 0x04: "hardware error",
                0x05: "Logitech internal", 0x06: "invalid feature index", 0x07: "invalid function", 0x08: "busy",
                0x09: "unsupported",
            ]
            return String(format: "HID++ 2.0 error 0x%02X: ", code) + (names[code] ?? "unknown")
        case .timeout: return "timed out waiting for a reply"
        case .featureNotSupported(let id): return String(format: "device does not support feature 0x%04X", id)
        case .disconnected: return "receiver disconnected"
        case .invalidReply(let why): return "invalid reply: \(why)"
        case .invalidValue(let why): return why
        }
    }
}

extension Sequence where Element == UInt8 {
    public var hexString: String { map { String(format: "%02x", $0) }.joined(separator: " ") }
}
