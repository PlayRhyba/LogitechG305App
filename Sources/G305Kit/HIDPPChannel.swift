/// Where a channel sends its output reports. `CoreHIDSink` is the real one; tests use a fake.
public protocol HIDPPReportSink: Sendable {
    /// Sends one complete report, report ID byte first.
    func send(_ report: [UInt8]) async throws
}

/// Request/reply plumbing for one HID++ interface (one receiver).
///
/// Requests go out one at a time, because receivers and devices handle a single
/// outstanding request most reliably. Incoming reports are fed in with `receive(_:)`:
/// the reply to the outstanding request completes it, and everything else (connection
/// and device notifications) is published on `notifications`.
public actor HIDPPChannel {
    private let sink: any HIDPPReportSink
    private let timeout: Duration

    private struct Pending {
        let serial: UInt64
        let request: HIDPPMessage
        let continuation: CheckedContinuation<[UInt8], any Error>
    }
    private var pending: Pending?
    private var serial: UInt64 = 0
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var nextSoftwareID: UInt8 = 1
    private var closed = false

    /// Reports that didn't answer a request. Meant for a single consumer.
    public nonisolated let notifications: AsyncStream<HIDPPMessage>
    private let notificationSink: AsyncStream<HIDPPMessage>.Continuation

    /// Set to print every report sent and received.
    public var trace = false

    public init(sink: any HIDPPReportSink, timeout: Duration = .seconds(2)) {
        self.sink = sink
        self.timeout = timeout
        (notifications, notificationSink) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(64))
    }

    public func setTrace(_ on: Bool) { trace = on }

    /// Feed every input report from the device here.
    public func receive(_ report: [UInt8]) {
        if trace { print("  <<", report.hexString) }
        guard let message = HIDPPMessage(bytes: report) else { return }
        if let p = pending, let reply = p.request.match(message) {
            pending = nil
            switch reply {
            case .success(let payload): p.continuation.resume(returning: payload)
            case .failure(let error): p.continuation.resume(throwing: error)
            }
            return
        }
        notificationSink.yield(message)
    }

    /// Fails the outstanding request and ends `notifications`. Later requests fail at once.
    public func close() {
        closed = true
        if let p = pending {
            pending = nil
            p.continuation.resume(throwing: HIDPPError.disconnected)
        }
        notificationSink.finish()
    }

    /// Sends a HID++ 2.0 request and returns the reply's parameter bytes.
    public func request(device: UInt8, featureIndex: UInt8, function: UInt8, params: [UInt8] = []) async throws
        -> [UInt8]
    {
        await acquire()
        defer { release() }
        let softwareID = nextSoftwareID
        nextSoftwareID = nextSoftwareID % 15 + 1  // 1...15; 0 is reserved for notifications
        let message = HIDPPMessage.request(
            device: device, featureIndex: featureIndex, function: function, softwareID: softwareID, params: params)
        return try await exchange(message)
    }

    /// Sends a HID++ 1.0 register request (to the receiver) and returns the reply's payload.
    public func registerRequest(device: UInt8, subID: UInt8, register: UInt8, params: [UInt8] = []) async throws
        -> [UInt8]
    {
        await acquire()
        defer { release() }
        return try await exchange(
            .registerRequest(device: device, subID: subID, register: register, params: params))
    }

    private func exchange(_ message: HIDPPMessage) async throws -> [UInt8] {
        if closed { throw HIDPPError.disconnected }
        serial += 1
        let id = serial
        let bytes = message.bytes
        if trace { print("  >>", bytes.hexString) }
        return try await withCheckedThrowingContinuation { continuation in
            pending = Pending(serial: id, request: message, continuation: continuation)
            Task { [sink, timeout] in
                do {
                    try await sink.send(bytes)
                } catch {
                    self.fail(id, error)
                    return
                }
                try? await Task.sleep(for: timeout)
                self.fail(id, HIDPPError.timeout)
            }
        }
    }

    private func fail(_ serial: UInt64, _ error: any Error) {
        guard let p = pending, p.serial == serial else { return }
        pending = nil
        p.continuation.resume(throwing: error)
    }

    private func acquire() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func release() {
        if waiters.isEmpty {
            busy = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}
