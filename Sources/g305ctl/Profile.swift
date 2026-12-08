import Foundation
import G305Kit

func describe(_ p: OnboardProfile, currentIndex: Int?) {
    print(String(format: "profile in sector 0x%04X, CRC %@", p.sector, p.isCRCValid ? "ok" : "BAD"))
    print("name: \(p.name ?? "(none)")")
    print("report rate: \(p.reportRateHz) Hz")
    print("DPI levels:")
    for (i, dpi) in p.dpiLevels.enumerated() {
        var tags: [String] = []
        if i == p.defaultDPIIndex { tags.append("default") }
        if i == p.shiftDPIIndex { tags.append("shift") }
        if i == currentIndex { tags.append("current") }
        print("  \(i + 1): \(dpi)" + (tags.isEmpty ? "" : "  (\(tags.joined(separator: ", ")))"))
    }
    print("buttons:")
    for (i, binding) in p.buttons.enumerated() {
        print("  \(i + 1): \(binding)")
    }
}

func changes(from a: OnboardProfile, to b: OnboardProfile) -> [String] {
    var out: [String] = []
    if a.reportRateHz != b.reportRateHz { out.append("report rate: \(a.reportRateHz) -> \(b.reportRateHz) Hz") }
    if a.dpiLevels != b.dpiLevels {
        out.append("DPI levels: \(a.dpiLevels.map(String.init).joined(separator: ", ")) -> \(b.dpiLevels.map(String.init).joined(separator: ", "))")
    }
    if a.defaultDPIIndex != b.defaultDPIIndex {
        out.append("default DPI level: \(a.defaultDPIIndex + 1) -> \(b.defaultDPIIndex + 1)")
    }
    if a.shiftDPIIndex != b.shiftDPIIndex { out.append("shift DPI level: \(a.shiftDPIIndex + 1) -> \(b.shiftDPIIndex + 1)") }
    for (i, (x, y)) in zip(a.buttons, b.buttons).enumerated() where x != y {
        out.append("button \(i + 1): \(x) -> \(y)")
    }
    return out
}

func runProfile(_ mouse: G305, _ args: [String]) async throws {
    guard let sub = args.first else { fail("profile needs show, set or restore\n\n\(usage)") }
    switch sub {
    case "show":
        let profile = try await mouse.readActiveProfile()
        describe(profile, currentIndex: try? await mouse.currentDPIIndex())

    case "set":
        try await setProfile(mouse, Array(args.dropFirst()))

    case "level":
        // Switches the active DPI level, like pressing the DPI button; the profile is unchanged.
        guard args.count == 2, let n = Int(args[1]), n >= 1 else { fail("usage: profile level N (from 1)") }
        let levels = try await mouse.readActiveProfile().dpiLevels
        guard n <= levels.count else { fail("the profile has \(levels.count) DPI levels") }
        try await mouse.setCurrentDPIIndex(n - 1)
        print("DPI level \(n) -> now \(try await mouse.dpi()) DPI")

    case "restore":
        guard args.count == 2 else { fail("usage: profile restore FILE") }
        try await restore(mouse, from: URL(filePath: args[1]))

    default:
        fail("unknown profile command \(sub)\n\n\(usage)")
    }
}

func setProfile(_ mouse: G305, _ args: [String]) async throws {
    var dryRun = false
    let before = try await mouse.readActiveProfile()
    var profile = before

    func index(_ raw: String, _ what: String) -> Int {
        guard let n = Int(raw), n >= 1 else { fail("\(what) must be a number from 1") }
        return n - 1
    }

    for arg in args {
        if arg == "--dry-run" {
            dryRun = true
            continue
        }
        let parts = arg.split(separator: "=", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { fail("expected key=value, got \(arg)") }
        let (key, value) = (parts[0], parts[1])
        switch key {
        case "dpi":
            let levels = value.split(separator: ",").map { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard !levels.contains(nil), (1...OnboardProfile.dpiSlots).contains(levels.count) else {
                fail("dpi takes 1 to \(OnboardProfile.dpiSlots) comma-separated numbers")
            }
            profile.dpiLevels = levels.compactMap { $0 }
        case "default": profile.defaultDPIIndex = index(value, "default")
        case "shift": profile.shiftDPIIndex = index(value, "shift")
        case "rate":
            guard let hz = Int(value) else { fail("bad report rate \(value)") }
            profile.reportRateHz = hz
        case _ where key.hasPrefix("button"):
            let n = index(String(key.dropFirst(6)), "button number")
            guard n < profile.buttonCount else { fail("the mouse has \(profile.buttonCount) buttons") }
            guard let binding = ButtonBinding(name: value) else { fail("unknown button action \(value)") }
            profile.setButton(at: n, to: binding)
        default:
            fail("unknown profile setting \(key)")
        }
    }

    let diff = changes(from: before, to: profile)
    if diff.isEmpty {
        print("Nothing to change.")
        return
    }
    print("Changes:")
    diff.forEach { print("  \($0)") }

    if dryRun {
        let problems = profile.problems(
            dpi: try await mouse.dpiCapabilities(), reportRates: try await mouse.supportedReportRates())
        print(problems.isEmpty ? "Dry run: valid, nothing written." : "Dry run: would be refused:\n  " + problems.joined(separator: "\n  "))
        return
    }

    try await mouse.writeProfile(profile)
    print(String(format: "Wrote sector 0x%04X and verified it by reading it back.", profile.sector))
}

func restore(_ mouse: G305, from file: URL) async throws {
    let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
    guard let sectors = json?["sectors"] as? [String: [String: Any]] else { fail("\(file.path) is not a backup file") }
    let size = try await mouse.profilesDescription().sectorSize

    // Only user sectors whose CRC was valid when backed up. ROM sectors can't be written.
    let names = sectors.keys.sorted().filter { name in
        guard let s = UInt16(name.dropFirst(2), radix: 16) else { return false }
        return s < G305.firstROMSector && (sectors[name]?["crc_ok"] as? Bool) == true
    }
    guard !names.isEmpty else { fail("The backup has no user sectors with a valid CRC.") }

    for name in names {
        let sector = UInt16(name.dropFirst(2), radix: 16)!
        guard let hex = sectors[name]?["data"] as? String, hex.count == size * 2 else {
            fail("\(name) in the backup isn't \(size) bytes")
        }
        var data: [UInt8] = []
        var i = hex.startIndex
        while i < hex.endIndex {
            let j = hex.index(i, offsetBy: 2)
            guard let byte = UInt8(hex[i..<j], radix: 16) else { fail("\(name) in the backup isn't hex") }
            data.append(byte)
            i = j
        }
        if try await mouse.readSector(sector, size: size) == data {
            print("\(name): already matches the backup")
            continue
        }
        try await mouse.writeSector(sector, data)
        print("\(name): restored and verified")
    }
}
