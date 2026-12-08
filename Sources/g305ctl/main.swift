import Foundation
import G305Kit

let usage = """
    usage: g305ctl [-v] [--device N] <command> [<command> ...]

    commands (several can be chained, e.g. `mode host dpi 800 status`):
      probe               name, protocol, features, DPI, report rate, battery, mode
      status              mode, DPI, report rate, battery
      mode host|onboard   switch mode (onboard reloads the stored profile)
      dpi N               set the live DPI
      rate HZ             set the live report rate (host mode only on the G305)
      watch               follow the receiver and mouse connecting and disconnecting
      profile ...         read or change the stored onboard profile (must come last):
        profile show
        profile set [dpi=400,800,1600,3200] [default=N] [shift=N] [rate=HZ]
                    [buttonN=ACTION ...] [--dry-run]
            N counts from 1. ACTION: left, right, middle, back, forward, button1-16,
            dpi-cycle, dpi-up, dpi-down, dpi-default, dpi-shift, disabled
        profile level N        switch to DPI level N, like pressing the DPI button
        profile restore FILE   write the user sectors from a backups/*.json file

    Only `profile set` and `profile restore` write the mouse's onboard memory. Every write
    is read back and compared.
    """

enum Command {
    case probe, status, watch
    case mode(OnboardMode)
    case dpi(Int)
    case rate(Int)
    case profile([String])
}

struct Options {
    var verbose = false
    var deviceIndex: UInt8 = 1
    var commands: [Command] = []
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func parse(_ args: [String]) -> Options {
    var options = Options()
    var i = 0
    func value(after name: String) -> String {
        guard i + 1 < args.count else { fail("\(name) needs a value\n\n\(usage)") }
        i += 1
        return args[i]
    }
    while i < args.count {
        switch args[i] {
        case "-h", "--help": print(usage); exit(0)
        case "-v", "--verbose": options.verbose = true
        case "--device":
            let raw = value(after: "--device")
            guard let n = raw.hasPrefix("0x") ? UInt8(raw.dropFirst(2), radix: 16) : UInt8(raw) else {
                fail("bad device index \(raw)")
            }
            options.deviceIndex = n
        case "probe": options.commands.append(.probe)
        case "status": options.commands.append(.status)
        case "watch": options.commands.append(.watch)
        case "mode":
            switch value(after: "mode") {
            case "host": options.commands.append(.mode(.host))
            case "onboard": options.commands.append(.mode(.onboard))
            case let other: fail("mode must be host or onboard, not \(other)")
            }
        case "dpi":
            let raw = value(after: "dpi")
            guard let n = Int(raw) else { fail("bad DPI \(raw)") }
            options.commands.append(.dpi(n))
        case "rate":
            let raw = value(after: "rate")
            guard let n = Int(raw) else { fail("bad report rate \(raw)") }
            options.commands.append(.rate(n))
        case "profile":
            // Everything after `profile` belongs to it.
            options.commands.append(.profile(Array(args[(i + 1)...])))
            return options
        case let other: fail("unknown command \(other)\n\n\(usage)")
        }
        i += 1
    }
    if options.commands.isEmpty { options.commands = [.status] }
    return options
}

func line(_ label: String, _ body: () async throws -> String) async {
    do {
        print("\(label): \(try await body())")
    } catch {
        print("\(label): unavailable (\(error))")
    }
}

func status(_ mouse: G305) async {
    await line("mode") { "\(try await mouse.onboardMode())" }
    await line("DPI") { "\(try await mouse.dpi())" }
    await line("report rate") { "\(try await mouse.reportRate()) Hz" }
    await line("battery") { "\(try await mouse.battery())" }
}

func probe(_ mouse: G305) async throws {
    await line("name") { try await mouse.name() }
    print("\nfeatures:")
    for f in try await mouse.features() {
        var flags: [String] = []
        if f.isObsolete { flags.append("obsolete") }
        if f.isHidden { flags.append("hidden") }
        if f.isEngineering { flags.append("engineering") }
        let extra = flags.isEmpty ? "" : " [\(flags.joined(separator: ", "))]"
        print(String(format: "  %2d  0x%04X  v%d  ", f.index, f.id, f.version) + (f.name ?? "?") + extra)
    }
    print("")
    await line("DPI") { "\(try await mouse.dpi()) (default \(try await mouse.defaultDPI()))" }
    await line("DPI range") { try await mouse.dpiCapabilities().summary }
    await line("report rate") {
        let rates = try await mouse.supportedReportRates().map { "\($0)" }.joined(separator: ", ")
        return "\(try await mouse.reportRate()) Hz (supported: \(rates) Hz)"
    }
    await line("battery") { "\(try await mouse.battery())" }
    await line("mode") { "\(try await mouse.onboardMode())" }
}

func watch(deviceIndex: UInt8, verbose: Bool) async throws {
    print("Watching for the receiver and mouse. Press Ctrl-C to stop.")
    for try await event in MouseMonitor.events(deviceIndex: deviceIndex, trace: verbose) {
        let time = Date().formatted(date: .omitted, time: .standard)
        switch event {
        case .receiverAttached(let pid): print("[\(time)] receiver attached (PID \(String(format: "0x%04X", pid)))")
        case .receiverDetached: print("[\(time)] receiver detached")
        case .mouseOffline: print("[\(time)] mouse offline")
        case .dpiLevelChanged(let level): print("[\(time)] DPI level changed to \(level + 1)")
        case .mouseOnline(let mouse):
            let dpi = (try? await mouse.dpi()).map(String.init) ?? "?"
            let mode = (try? await mouse.onboardMode()).map { "\($0)" } ?? "?"
            let battery = (try? await mouse.battery()).map { "\($0)" } ?? "?"
            print("[\(time)] mouse online: mode \(mode), DPI \(dpi), battery \(battery)")
        }
    }
}

// Line-buffer stdout so `watch` output shows up promptly when piped or logged.
setvbuf(stdout, nil, _IOLBF, 0)

let options = parse(Array(CommandLine.arguments.dropFirst()))

if case .watch = options.commands.first {
    do { try await watch(deviceIndex: options.deviceIndex, verbose: options.verbose) } catch { fail("\(error)") }
    exit(0)
}

do {
    let receiver = try await Receiver.first()
    await receiver.channel.setTrace(options.verbose)
    print(String(format: "receiver: PID 0x%04X", receiver.productID))
    let mouse = G305(channel: receiver.channel, deviceIndex: options.deviceIndex)
    do {
        let version = try await mouse.ping()
        print(String(format: "device 0x%02X: HID++ %d.%d", options.deviceIndex, version.major, version.minor))
    } catch let error as HIDPPError where error.isDeviceUnreachable {
        fail("The mouse didn't answer (\(error)). Move it to wake it and try again.")
    }
    for command in options.commands {
        do {
            switch command {
            case .probe: try await probe(mouse)
            case .status: await status(mouse)
            case .watch: fail("watch can't be combined with other commands")
            case .mode(let mode):
                try await mouse.setOnboardMode(mode)
                print("set mode \(mode) -> now \(try await mouse.onboardMode())")
            case .dpi(let dpi):
                try await mouse.setDPI(dpi)
                print("set DPI \(dpi) -> now \(try await mouse.dpi())")
            case .profile(let args):
                try await runProfile(mouse, args)
            case .rate(let hz):
                try await mouse.setReportRate(hz)
                print("set rate \(hz) Hz -> now \(try await mouse.reportRate()) Hz")
            }
        } catch {
            print("\(command): failed: \(error)")
        }
    }
    await receiver.close()
} catch {
    fail("\(error)")
}
