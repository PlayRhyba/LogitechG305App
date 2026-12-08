import CoreHID

public enum MouseEvent: Sendable {
    case receiverAttached(productID: UInt32)
    case receiverDetached
    /// The mouse answered and can take requests. Sent on start-up and after every wake.
    case mouseOnline(G305)
    /// The mouse went to sleep, was switched off or went out of range.
    case mouseOffline
    /// The onboard DPI level changed, usually from the DPI button. Carries the level index.
    case dpiLevelChanged(Int)
}

/// Follows the receiver being plugged in and out and the mouse sleeping and waking.
///
/// Uses two signals for the mouse: the receiver's connection notifications (which this
/// turns on), and the mouse's own Wireless Device Status broadcast on reconnect.
public enum MouseMonitor {
    public static func events(deviceIndex: UInt8 = 1, trace: Bool = false) -> AsyncThrowingStream<MouseEvent, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                let manager = HIDDeviceManager()
                var receiver: Receiver?
                var watcher: Task<Void, Never>?
                do {
                    for try await note in await manager.monitorNotifications(matchingCriteria: [Receiver.matchingCriteria]) {
                        switch note {
                        case .deviceMatched(let ref):
                            guard receiver == nil, let opened = try? await Receiver.open(ref) else { continue }
                            await opened.channel.setTrace(trace)
                            receiver = opened
                            continuation.yield(.receiverAttached(productID: opened.productID))
                            watcher = Task { await watchMouse(opened, deviceIndex: deviceIndex, continuation) }
                        case .deviceRemoved(let ref):
                            guard let current = receiver, current.reference == ref else { continue }
                            watcher?.cancel()
                            await current.close()
                            receiver = nil
                            watcher = nil
                            continuation.yield(.receiverDetached)
                        @unknown default:
                            continue
                        }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
                watcher?.cancel()
                await receiver?.close()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private static func watchMouse(
        _ receiver: Receiver, deviceIndex: UInt8, _ continuation: AsyncThrowingStream<MouseEvent, any Error>.Continuation
    ) async {
        let mouse = G305(channel: receiver.channel, deviceIndex: deviceIndex)
        var online: Bool?

        func update(_ nowOnline: Bool) {
            guard nowOnline != online else { return }
            online = nowOnline
            continuation.yield(nowOnline ? .mouseOnline(mouse) : .mouseOffline)
        }

        try? await receiver.enableConnectionNotifications()
        update(await isReachable(mouse))

        for await message in receiver.channel.notifications {
            if Task.isCancelled { return }
            if let note = ConnectionNotification(message), note.deviceIndex == deviceIndex {
                update(note.linkEstablished ? await isReachable(mouse) : false)
            } else if await mouse.isReconnectBroadcast(message) {
                update(await isReachable(mouse))
            } else if let level = await mouse.dpiLevelChange(message) {
                continuation.yield(.dpiLevelChanged(level))
            }
        }
    }

    /// Pings the mouse and looks up the feature indexes of the events it sends on its own
    /// (reconnect broadcast, DPI level change), so they can be recognised.
    private static func isReachable(_ mouse: G305) async -> Bool {
        do {
            _ = try await mouse.ping()
            _ = try await mouse.featureIndex(FeatureID.wirelessDeviceStatus)
            _ = try await mouse.featureIndex(FeatureID.onboardProfiles)
            return true
        } catch {
            return false
        }
    }
}
