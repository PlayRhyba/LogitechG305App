public enum ProfileError: Error, Equatable, CustomStringConvertible {
    /// Sector 0x0000 can't be read: the G305 answers "invalid argument" until a user
    /// profile has been written once, and runs its ROM profile meanwhile.
    case noUserProfiles
    case badDirectory(String)
    case badCRC(sector: UInt16)
    case notWritable(sector: UInt16)
    case invalid([String])
    /// The bytes read back after a write differ from what was written.
    case verifyFailed(sector: UInt16, firstDifference: Int)

    public var description: String {
        switch self {
        case .noUserProfiles:
            return "The mouse has no user profile directory yet (it is running its factory ROM profile)."
        case .badDirectory(let why): return "Profile directory is not usable: \(why)"
        case .badCRC(let sector): return String(format: "Sector 0x%04X has a bad CRC; not using it.", sector)
        case .notWritable(let sector): return String(format: "Refusing to write sector 0x%04X.", sector)
        case .invalid(let problems): return "Profile not written:\n  " + problems.joined(separator: "\n  ")
        case .verifyFailed(let sector, let offset):
            return String(format: "Sector 0x%04X read back differently at byte %d after writing.", sector, offset)
        }
    }
}

public struct ProfileDirectoryEntry: Equatable, Sendable {
    public var sector: UInt16
    public var enabled: Bool
}

extension G305 {
    /// User sectors are 0x0000 (directory) to 0x00FF; 0x0100 and up are ROM.
    public static let firstROMSector: UInt16 = 0x0100

    // MARK: DPI level (onboard mode)

    /// Index of the DPI level the onboard profile is currently using.
    public func currentDPIIndex() async throws -> Int {
        Int(try await call(FeatureID.onboardProfiles, 0x0B)[0])
    }

    public func setCurrentDPIIndex(_ index: Int) async throws {
        _ = try await call(FeatureID.onboardProfiles, 0x0C, [UInt8(index)])
    }

    // MARK: Reading

    /// Directory entries from sector 0x0000: 4 bytes each (sector u16 BE, enabled, 0),
    /// ending with 0xFFFF.
    public static func parseDirectory(_ data: [UInt8]) -> [ProfileDirectoryEntry] {
        var entries: [ProfileDirectoryEntry] = []
        var i = 0
        while i + 3 < data.count - 2 {
            let sector = UInt16(data[i]) << 8 | UInt16(data[i + 1])
            if sector == 0xFFFF { break }
            entries.append(ProfileDirectoryEntry(sector: sector, enabled: data[i + 2] != 0))
            i += 4
        }
        return entries
    }

    public func readDirectory(sectorSize: Int) async throws -> [ProfileDirectoryEntry] {
        let data: [UInt8]
        do {
            data = try await readSector(0x0000, size: sectorSize)
        } catch HIDPPError.hidpp20(code: 0x02) {
            throw ProfileError.noUserProfiles
        }
        guard CRC16.ccitt(data.dropLast(2)) == UInt16(data[data.count - 2]) << 8 | UInt16(data[data.count - 1]) else {
            throw ProfileError.badCRC(sector: 0x0000)
        }
        return Self.parseDirectory(data)
    }

    /// Reads the first enabled user profile (the only one on a G305) and checks its CRC.
    public func readActiveProfile() async throws -> OnboardProfile {
        let desc = try await profilesDescription()
        let directory = try await readDirectory(sectorSize: desc.sectorSize)
        guard let entry = directory.first(where: \.enabled) else {
            throw ProfileError.badDirectory("no enabled profile")
        }
        guard entry.sector > 0, entry.sector < Self.firstROMSector else {
            throw ProfileError.badDirectory(String(format: "profile points at sector 0x%04X", entry.sector))
        }
        let data = try await readSector(entry.sector, size: desc.sectorSize)
        let profile = OnboardProfile(sector: entry.sector, bytes: data, buttonCount: desc.buttonCount)
        guard profile.isCRCValid else { throw ProfileError.badCRC(sector: entry.sector) }
        return profile
    }

    // MARK: Writing

    /// Writes a whole user sector (memoryAddrWrite, 16-byte memoryWrite chunks,
    /// memoryWriteEnd), then reads it back and compares. `data` must already carry its CRC.
    public func writeSector(_ sector: UInt16, _ data: [UInt8]) async throws {
        let size = try await profilesDescription().sectorSize
        guard sector < Self.firstROMSector else { throw ProfileError.notWritable(sector: sector) }
        guard data.count == size else {
            throw ProfileError.invalid(["sector data is \(data.count) bytes, the mouse uses \(size)"])
        }
        guard CRC16.ccitt(data.dropLast(2)) == UInt16(data[size - 2]) << 8 | UInt16(data[size - 1]) else {
            throw ProfileError.invalid(["sector data has no valid CRC"])
        }

        _ = try await call(
            FeatureID.onboardProfiles, 6,
            [UInt8(sector >> 8), UInt8(sector & 0xFF), 0, 0, UInt8(size >> 8), UInt8(size & 0xFF)])
        for start in stride(from: 0, to: size, by: 16) {
            var chunk = Array(data[start..<min(start + 16, size)])
            chunk += Array(repeating: 0, count: 16 - chunk.count)
            _ = try await call(FeatureID.onboardProfiles, 7, chunk)
        }
        _ = try await call(FeatureID.onboardProfiles, 8)

        let readBack = try await readSector(sector, size: size)
        if let diff = zip(readBack, data).enumerated().first(where: { $0.element.0 != $0.element.1 }) {
            throw ProfileError.verifyFailed(sector: sector, firstDifference: diff.offset)
        }
    }

    /// Validates the profile against what the mouse supports, writes it with a fresh CRC
    /// and verifies it. Returns the bytes written.
    @discardableResult
    public func writeProfile(_ profile: OnboardProfile) async throws -> [UInt8] {
        guard profile.sector > 0x0000 else { throw ProfileError.notWritable(sector: profile.sector) }
        let problems = profile.problems(
            dpi: try await dpiCapabilities(), reportRates: try await supportedReportRates())
        guard problems.isEmpty else { throw ProfileError.invalid(problems) }
        let sealed = profile.sealed()
        try await writeSector(profile.sector, sealed)
        return sealed
    }
}
