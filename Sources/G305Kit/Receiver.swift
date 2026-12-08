import CoreHID
import Foundation

/// Sends output reports through CoreHID. The report ID byte stays at the front of the
/// data, and CoreHID also wants it passed separately.
struct CoreHIDSink: HIDPPReportSink {
    let client: HIDDeviceClient

    func send(_ report: [UInt8]) async throws {
        guard let id = HIDReportID(rawValue: report[0]) else { throw HIDPPError.invalidValue("bad report ID") }
        try await client.dispatchSetReportRequest(type: .output, id: id, data: Data(report))
    }
}

public enum ReceiverError: Error, CustomStringConvertible {
    case notFound
    case couldNotOpen

    public var description: String {
        switch self {
        case .notFound: return "No Logitech receiver with a HID++ interface found. Is it plugged in?"
        case .couldNotOpen:
            return "Could not open the receiver's HID++ interface. If this is a permissions problem, "
                + "grant Input Monitoring in System Settings > Privacy & Security."
        }
    }
}

/// A connected Logitech receiver: its HID++ interface, opened through CoreHID.
public actor Receiver {
    /// Matches the receiver's vendor-defined interface that carries HID++ long reports.
    public static let matchingCriteria = HIDDeviceManager.DeviceMatchingCriteria(
        deviceUsages: [HIDUsage(page: 0xFF00, usage: 0x0002)], vendorID: 0x046D)

    public nonisolated let reference: HIDDeviceClient.DeviceReference
    public nonisolated let productID: UInt32
    public nonisolated let channel: HIDPPChannel
    private var readTask: Task<Void, Never>?

    private init(client: HIDDeviceClient, productID: UInt32) {
        reference = client.deviceReference
        self.productID = productID
        channel = HIDPPChannel(sink: CoreHIDSink(client: client))
    }

    public static func open(_ reference: HIDDeviceClient.DeviceReference) async throws -> Receiver {
        guard let client = HIDDeviceClient(deviceReference: reference) else { throw ReceiverError.couldNotOpen }
        let receiver = Receiver(client: client, productID: await client.productID)
        await receiver.startReading(client)
        return receiver
    }

    /// Waits for the first receiver to show up, or throws `ReceiverError.notFound`.
    public static func first(timeout: Duration = .seconds(3)) async throws -> Receiver {
        try await withThrowingTaskGroup(of: Receiver?.self) { group in
            group.addTask {
                let manager = HIDDeviceManager()
                for try await note in await manager.monitorNotifications(matchingCriteria: [matchingCriteria]) {
                    if case .deviceMatched(let ref) = note { return try await Receiver.open(ref) }
                }
                return nil
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                return nil
            }
            let result = try await group.next() ?? nil
            group.cancelAll()
            guard let result else { throw ReceiverError.notFound }
            return result
        }
    }

    private func startReading(_ client: HIDDeviceClient) async {
        // Create the stream before any request is sent, so no reply can be missed.
        guard let lo = HIDReportID(rawValue: HIDPP.shortReportID), let hi = HIDReportID(rawValue: HIDPP.longReportID)
        else { return }
        let stream = await client.monitorNotifications(reportIDsToMonitor: [lo...hi], elementsToMonitor: [])
        readTask = Task { [channel] in
            do {
                for try await note in stream {
                    switch note {
                    case .inputReport(_, let data, _): await channel.receive(Array(data))
                    case .deviceRemoved: await channel.close(); return
                    default: break
                    }
                }
            } catch {}
            await channel.close()
        }
    }

    public func close() async {
        readTask?.cancel()
        readTask = nil
        await channel.close()
    }

    // MARK: Receiver registers (HID++ 1.0)

    private static let getShortRegister: UInt8 = 0x81
    private static let setShortRegister: UInt8 = 0x80
    private static let notificationFlagsRegister: UInt8 = 0x00
    /// Bit in the notification flags register that turns on device connect/disconnect (0x41)
    /// notifications. Solaar turns this on every time it starts.
    private static let wirelessNotificationsFlag: UInt8 = 0x01  // middle byte of 0x000100

    public func notificationFlags() async throws -> [UInt8] {
        let r = try await channel.registerRequest(
            device: HIDPP.receiverIndex, subID: Self.getShortRegister, register: Self.notificationFlagsRegister)
        return Array(r.prefix(3))
    }

    /// Turns on the receiver's device connection notifications, keeping any other flags.
    /// This changes a receiver setting, not the mouse; it resets when the receiver is unplugged.
    public func enableConnectionNotifications() async throws {
        var flags = try await notificationFlags()
        guard flags.count == 3, flags[1] & Self.wirelessNotificationsFlag == 0 else { return }
        flags[1] |= Self.wirelessNotificationsFlag
        _ = try await channel.registerRequest(
            device: HIDPP.receiverIndex, subID: Self.setShortRegister, register: Self.notificationFlagsRegister,
            params: flags)
    }
}

/// A HID++ 1.0 device connection notification from the receiver (sub-ID 0x41).
public struct ConnectionNotification: Equatable, Sendable {
    public var deviceIndex: UInt8
    /// False when the device went to sleep, was switched off or went out of range.
    public var linkEstablished: Bool

    public init?(_ message: HIDPPMessage) {
        guard message.reportID == HIDPP.shortReportID, message.subID == 0x41, let flags = message.payload.first
        else { return nil }
        deviceIndex = message.deviceIndex
        linkEstablished = flags & 0x40 == 0
    }
}
