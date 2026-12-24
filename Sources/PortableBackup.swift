import CryptoKit
import Darwin
import Foundation

enum ShortDockPreferenceKeys {
    static let appearance = "ShortDock.appearance"
    static let selectedProfileName = "ShortDock.selectedProfileName"
}

struct PortableAppPreferences: Codable, Equatable {
    var appearance: String
    var selectedProfileName: String

    init(appearance: String = "dark", selectedProfileName: String) {
        self.appearance = appearance
        self.selectedProfileName = selectedProfileName
    }

    func validate(profileNames: [String]) throws {
        guard ["dark", "light", "system"].contains(appearance) else {
            throw PortableBackupError.invalidArchive("the appearance preference is not supported")
        }
        guard profileNames.contains(selectedProfileName) else {
            throw PortableBackupError.invalidArchive("the selected profile is not present in the archive")
        }
    }
}

struct PortableProfilePreview: Identifiable {
    let id: String
    let pageNames: [String]
    let actionCount: Int
    let displayCount: Int
    let rotaryMappingCount: Int
    let artworkCount: Int
    let shellCommandCount: Int
    let customLiveTileCommandCount: Int
}

struct PortableBackupPreview: Identifiable {
    let id = UUID()
    let formatVersion: Int
    let schemaVersion: Int
    let profiles: [PortableProfilePreview]
    let preferences: PortableAppPreferences
    let agentRadarSessionCount: Int?
    let externalConnectionCount: Int
    let coolifyTrackedDeploymentCount: Int
    let coolifyUnacknowledgedFailureCount: Int

    var artworkCount: Int { profiles.reduce(0) { $0 + $1.artworkCount } }
    var shellCommandCount: Int { profiles.reduce(0) { $0 + $1.shellCommandCount } }
    var customLiveTileCommandCount: Int { profiles.reduce(0) { $0 + $1.customLiveTileCommandCount } }
    var mappingCount: Int { profiles.reduce(0) { $0 + $1.actionCount + $1.displayCount + $1.rotaryMappingCount } }
}

final class PortableBackupInspection {
    let preview: PortableBackupPreview
    let preferences: PortableAppPreferences
    let stagingDirectoryURL: URL

    init(preview: PortableBackupPreview, preferences: PortableAppPreferences, stagingDirectoryURL: URL) {
        self.preview = preview
        self.preferences = preferences
        self.stagingDirectoryURL = stagingDirectoryURL
    }

    deinit {
        try? FileManager.default.removeItem(at: stagingDirectoryURL)
    }
}

enum PortableBackupError: Error, LocalizedError {
    case invalidArchive(String)
    case archiveTool(String)
    case archiveTooLarge
    case unsafeEntry(String)
    case integrityMismatch(String)
    case outputAlreadyExists(String)

    var errorDescription: String? {
        switch self {
        case .invalidArchive(let details): return "This ShortDock backup is invalid: \(details)"
        case .archiveTool(let details): return "ShortDock could not read or write the backup archive: \(details)"
        case .archiveTooLarge: return "The backup archive exceeds ShortDock's safe size limit."
        case .unsafeEntry(let name): return "The backup contains an unsafe archive path: \(name)"
        case .integrityMismatch(let path): return "The backup file ‘\(path)’ failed its integrity check."
        case .outputAlreadyExists(let path): return "A backup already exists at \(path). Choose another filename."
        }
    }
}

enum PortableBackupArchive {
    static let format = "ShortDockBackup"
    static let formatVersion = 1
    static let maximumArchiveBytes: UInt64 = 512 * 1_024 * 1_024
    static let maximumExpandedBytes: UInt64 = 1_024 * 1_024 * 1_024
    static let maximumEntries = 20_000

    private struct IntegrityRecord: Codable, Equatable {
        let sha256: String
        let sizeBytes: UInt64
    }

    private struct Manifest: Codable {
        let format: String
        let formatVersion: Int
        let schemaVersion: Int
        let createdAt: String
        let profileNames: [String]
        let files: [String: IntegrityRecord]
    }

    private struct ArchiveEntry {
        let path: String
        let isDirectory: Bool
        let uncompressedSize: UInt64
    }

    static func export(
        store: ProfileStore,
        preferences: PortableAppPreferences,
        to destination: URL,
        allowReplacingExistingFile: Bool = false
    ) throws {
        guard destination.pathExtension.lowercased() == "shortdock" else {
            throw PortableBackupError.invalidArchive("the filename must end in .shortdock")
        }
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: destination.path), !allowReplacingExistingFile {
            throw PortableBackupError.outputAlreadyExists(destination.path)
        }

        let staging = fileManager.temporaryDirectory.appendingPathComponent("ShortDockExport-\(UUID().uuidString)", isDirectory: true)
        let temporaryArchive = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).pending")
        defer {
            try? fileManager.removeItem(at: staging)
            try? fileManager.removeItem(at: temporaryArchive)
        }
        let copiedConfiguration = try store.copyPortableConfiguration(to: staging)
        let profileNames = copiedConfiguration.profileNames
        try preferences.validate(profileNames: profileNames)
        try AtomicConfigurationFile.replace(try encode(preferences), at: staging.appendingPathComponent("Preferences.json"))

        let integrity = try integrityRecords(in: staging)
        let manifest = Manifest(
            format: format,
            formatVersion: formatVersion,
            schemaVersion: PadProfile.currentSchemaVersion,
            createdAt: ISO8601DateFormatter().string(from: Date()),
            profileNames: profileNames.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending },
            files: integrity
        )
        try AtomicConfigurationFile.replace(try encode(manifest), at: staging.appendingPathComponent("manifest.json"))

        try runTool(
            executable: "/usr/bin/zip",
            arguments: ["-q", "-r", temporaryArchive.path, "."],
            workingDirectory: staging
        )
        let attributes = try fileManager.attributesOfItem(atPath: temporaryArchive.path)
        let archiveSize = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        guard archiveSize > 0, archiveSize <= maximumArchiveBytes else { throw PortableBackupError.archiveTooLarge }

        _ = try inspectArchive(at: temporaryArchive, requireShortDockExtension: false)
        guard allowReplacingExistingFile || !fileManager.fileExists(atPath: destination.path) else {
            throw PortableBackupError.outputAlreadyExists(destination.path)
        }
        guard rename(temporaryArchive.path, destination.path) == 0 else {
            throw PortableBackupError.archiveTool("atomic archive install failed (errno \(errno))")
        }
        let directoryFD = open(destination.deletingLastPathComponent().path, O_RDONLY)
        if directoryFD >= 0 { _ = fsync(directoryFD); close(directoryFD) }
    }

    static func inspect(archiveAt archiveURL: URL) throws -> PortableBackupInspection {
        try inspectArchive(at: archiveURL, requireShortDockExtension: true)
    }

    private static func inspectArchive(
        at archiveURL: URL,
        requireShortDockExtension: Bool
    ) throws -> PortableBackupInspection {
        if requireShortDockExtension && archiveURL.pathExtension.lowercased() != "shortdock" {
            throw PortableBackupError.invalidArchive("choose a .shortdock backup")
        }
        let fileManager = FileManager.default
        let attributes = try fileManager.attributesOfItem(atPath: archiveURL.path)
        let archiveSize = (attributes[.size] as? NSNumber)?.uint64Value ?? 0
        guard archiveSize > 0, archiveSize <= maximumArchiveBytes else { throw PortableBackupError.archiveTooLarge }

        let entries = try readCentralDirectory(from: Data(contentsOf: archiveURL))
        guard entries.count <= maximumEntries else { throw PortableBackupError.archiveTooLarge }
        let expandedSize = entries.reduce(UInt64(0)) { partial, entry in
            let (sum, overflow) = partial.addingReportingOverflow(entry.uncompressedSize)
            return overflow ? UInt64.max : sum
        }
        guard expandedSize <= maximumExpandedBytes else { throw PortableBackupError.archiveTooLarge }
        let payloadPaths = Set(entries.filter { !$0.isDirectory }.map(\.path))
        guard payloadPaths.contains("manifest.json"), payloadPaths.contains("Preferences.json") else {
            throw PortableBackupError.invalidArchive("manifest or preferences are missing")
        }

        let staging = fileManager.temporaryDirectory.appendingPathComponent("ShortDockImport-\(UUID().uuidString)", isDirectory: true)
        do {
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
            try runTool(executable: "/usr/bin/unzip", arguments: ["-q", archiveURL.path, "-d", staging.path])
            try rejectLinksAndUnsupportedFiles(under: staging)
            let manifestData = try Data(contentsOf: staging.appendingPathComponent("manifest.json"))
            let manifest = try JSONDecoder().decode(Manifest.self, from: manifestData)
            guard manifest.format == format,
                  manifest.formatVersion == formatVersion,
                  manifest.schemaVersion >= 1,
                  manifest.schemaVersion <= PadProfile.currentSchemaVersion else {
                throw PortableBackupError.invalidArchive("the format or schema version is not supported")
            }

            let actualFiles = try relativeFilePaths(under: staging)
            let actualPayload = Set(actualFiles.filter { $0 != "manifest.json" })
            guard actualPayload == Set(manifest.files.keys) else {
                throw PortableBackupError.invalidArchive("the manifest does not describe the complete archive")
            }
            for path in actualPayload {
                guard isSafeRelativePath(path), let record = manifest.files[path] else {
                    throw PortableBackupError.unsafeEntry(path)
                }
                let data = try Data(contentsOf: staging.appendingPathComponent(path))
                let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                guard UInt64(data.count) == record.sizeBytes, digest == record.sha256 else {
                    throw PortableBackupError.integrityMismatch(path)
                }
            }

            let preferences = try JSONDecoder().decode(
                PortableAppPreferences.self,
                from: Data(contentsOf: staging.appendingPathComponent("Preferences.json"))
            )
            let agentRadarURL = staging.appendingPathComponent("AgentRadar.json")
            let agentRadarSessionCount: Int?
            if fileManager.fileExists(atPath: agentRadarURL.path) {
                let data = try Data(contentsOf: agentRadarURL)
                try AgentRadarArchiveValidator.validate(data)
                agentRadarSessionCount = try JSONDecoder().decode(AgentRadarArchive.self, from: data).sessions.count
            } else {
                agentRadarSessionCount = nil
            }
            let connectionsURL = staging.appendingPathComponent("Connections.json")
            let externalConnectionCount: Int
            if fileManager.fileExists(atPath: connectionsURL.path) {
                let archive = try JSONDecoder().decode(ExternalConnectionArchive.self, from: Data(contentsOf: connectionsURL))
                try archive.validate()
                externalConnectionCount = archive.connections.count
            } else {
                externalConnectionCount = 0
            }
            let deploymentStateURL = staging.appendingPathComponent("CoolifyDeployments.json")
            let deploymentStates: [String: CoolifyPersistedConnectionState]
            if fileManager.fileExists(atPath: deploymentStateURL.path) {
                deploymentStates = try CoolifyStateStore.decodeArchive(Data(contentsOf: deploymentStateURL))
            } else {
                deploymentStates = [:]
            }
            let trackedDeployments = deploymentStates.values.flatMap { $0.deployments.values }
            let profilesDirectory = staging.appendingPathComponent("Profiles", isDirectory: true)
            guard fileManager.fileExists(atPath: profilesDirectory.path) else {
                throw PortableBackupError.invalidArchive("the Profiles directory is missing")
            }
            let store = ProfileStore(rootURL: staging)
            try store.validateProfileDirectory(profilesDirectory)
            let profileNames = try profileNames(in: profilesDirectory)
            guard profileNames.sorted() == manifest.profileNames.sorted() else {
                throw PortableBackupError.invalidArchive("the profile list does not match the manifest")
            }
            try preferences.validate(profileNames: profileNames)
            let summaries = try profileSummaries(in: profilesDirectory, names: profileNames)
            let preview = PortableBackupPreview(
                formatVersion: manifest.formatVersion,
                schemaVersion: manifest.schemaVersion,
                profiles: summaries,
                preferences: preferences,
                agentRadarSessionCount: agentRadarSessionCount,
                externalConnectionCount: externalConnectionCount,
                coolifyTrackedDeploymentCount: trackedDeployments.count,
                coolifyUnacknowledgedFailureCount: trackedDeployments.filter {
                    $0.lifecycle == .failed && !$0.failureAcknowledged
                }.count
            )
            return PortableBackupInspection(preview: preview, preferences: preferences, stagingDirectoryURL: staging)
        } catch {
            try? fileManager.removeItem(at: staging)
            throw error
        }
    }

    private static func profileNames(in directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey])
            .filter { $0.pathExtension.lowercased() == "json" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    private static func profileSummaries(in directory: URL, names: [String]) throws -> [PortableProfilePreview] {
        try names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }.map { name in
            let url = directory.appendingPathComponent(name).appendingPathExtension("json")
            let profile = try ProfileFileValidator.decode(Data(contentsOf: url), expectedName: name).profile
            let allControls = profile.pages.flatMap { Array($0.controls.values) } + Array(profile.controls.values)
            let actionCount = allControls.filter { $0.action != .none }.count
            let displayCount = profile.pages.flatMap { $0.controls.values }.filter { $0.display != .staticArtwork }.count
            let rotaryCount = profile.controls.values.filter { PadProfile.knobNumber(forControlID: $0.id) != nil && $0.action != .none }.count
            let commands = allControls.filter { $0.action == .shellCommand && !$0.shellCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.count
            let customTileCommands = allControls.filter {
                !$0.customLiveTile.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }.count
            let profileDirectory = directory.appendingPathComponent(name, isDirectory: true)
            let artworkCount = try countFiles(under: profileDirectory)
            return PortableProfilePreview(
                id: name,
                pageNames: profile.pages.map(\.name),
                actionCount: actionCount,
                displayCount: displayCount,
                rotaryMappingCount: rotaryCount,
                artworkCount: artworkCount,
                shellCommandCount: commands,
                customLiveTileCommandCount: customTileCommands
            )
        }
    }

    private static func countFiles(under directory: URL) throws -> Int {
        guard FileManager.default.fileExists(atPath: directory.path) else { return 0 }
        return try relativeFilePaths(under: directory).count
    }

    private static func integrityRecords(in directory: URL) throws -> [String: IntegrityRecord] {
        var result: [String: IntegrityRecord] = [:]
        for path in try relativeFilePaths(under: directory) where path != "manifest.json" {
            guard isSafeRelativePath(path) else { throw PortableBackupError.unsafeEntry(path) }
            let data = try Data(contentsOf: directory.appendingPathComponent(path))
            result[path] = IntegrityRecord(
                sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
                sizeBytes: UInt64(data.count)
            )
        }
        return result
    }

    private static func relativeFilePaths(under directory: URL) throws -> [String] {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey],
            options: []
        ) else { throw PortableBackupError.invalidArchive("the staged files could not be enumerated") }
        var paths: [String] = []
        let rootComponents = directory.resolvingSymlinksInPath().standardizedFileURL.pathComponents
        for case let url as URL in enumerator {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true else { throw PortableBackupError.unsafeEntry(url.lastPathComponent) }
            if values.isDirectory == true { continue }
            guard values.isRegularFile == true else { throw PortableBackupError.unsafeEntry(url.lastPathComponent) }
            let fileComponents = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
            guard fileComponents.starts(with: rootComponents), fileComponents.count > rootComponents.count else {
                throw PortableBackupError.unsafeEntry(url.path)
            }
            let path = fileComponents.dropFirst(rootComponents.count).joined(separator: "/")
            guard isSafeRelativePath(path) else { throw PortableBackupError.unsafeEntry(path) }
            paths.append(path)
            guard paths.count <= maximumEntries else { throw PortableBackupError.archiveTooLarge }
        }
        return paths.sorted()
    }

    private static func rejectLinksAndUnsupportedFiles(under directory: URL) throws {
        _ = try relativeFilePaths(under: directory)
    }

    private static func readCentralDirectory(from data: Data) throws -> [ArchiveEntry] {
        guard data.count >= 22 else { throw PortableBackupError.invalidArchive("the ZIP header is truncated") }
        let lowerBound = max(0, data.count - 65_557)
        var endOffset: Int?
        if data.count >= 22 {
            for offset in stride(from: data.count - 22, through: lowerBound, by: -1) {
                if readUInt32(data, offset) == 0x06054b50 {
                    let commentLength = Int(readUInt16(data, offset + 20))
                    if offset + 22 + commentLength == data.count { endOffset = offset; break }
                }
            }
        }
        guard let endOffset,
              readUInt16(data, endOffset + 4) == 0,
              readUInt16(data, endOffset + 6) == 0 else {
            throw PortableBackupError.invalidArchive("multi-volume or truncated ZIP archives are unsupported")
        }
        let entryCount = Int(readUInt16(data, endOffset + 10))
        let centralSize = UInt64(readUInt32(data, endOffset + 12))
        let centralOffset = UInt64(readUInt32(data, endOffset + 16))
        let entriesOnDisk = Int(readUInt16(data, endOffset + 8))
        guard entryCount <= maximumEntries,
              entriesOnDisk == entryCount,
              centralSize != UInt64(UInt32.max), centralOffset != UInt64(UInt32.max),
              centralOffset + centralSize <= UInt64(data.count) else {
            throw PortableBackupError.archiveTooLarge
        }

        var entries: [ArchiveEntry] = []
        var names = Set<String>()
        var offset = Int(centralOffset)
        let centralEnd = Int(centralOffset + centralSize)
        for _ in 0..<entryCount {
            guard offset + 46 <= centralEnd, readUInt32(data, offset) == 0x02014b50 else {
                throw PortableBackupError.invalidArchive("the ZIP central directory is malformed")
            }
            let madeByOS = readUInt16(data, offset + 4) >> 8
            let flags = readUInt16(data, offset + 8)
            let compressedSize = readUInt32(data, offset + 20)
            let expandedSize = readUInt32(data, offset + 24)
            let nameLength = Int(readUInt16(data, offset + 28))
            let extraLength = Int(readUInt16(data, offset + 30))
            let commentLength = Int(readUInt16(data, offset + 32))
            let externalAttributes = readUInt32(data, offset + 38)
            let end = offset + 46 + nameLength + extraLength + commentLength
            guard end <= centralEnd,
                  compressedSize != UInt32.max,
                  expandedSize != UInt32.max,
                  flags & 0x0001 == 0 else {
                throw PortableBackupError.invalidArchive("encrypted or ZIP64 entries are not supported")
            }
            let nameData = data.subdata(in: (offset + 46)..<(offset + 46 + nameLength))
            guard let rawName = String(data: nameData, encoding: .utf8) else {
                throw PortableBackupError.invalidArchive("an archive filename is not valid UTF-8")
            }
            let path = try normalizedArchivePath(rawName)
            if path.isEmpty { offset = end; continue }
            let isDirectory = rawName.hasSuffix("/") || rawName.hasSuffix("\\")
            if madeByOS == 3 {
                let fileType = (externalAttributes >> 16) & 0o170000
                if fileType == 0o120000 || (fileType != 0 && fileType != 0o100000 && fileType != 0o040000) {
                    throw PortableBackupError.unsafeEntry(path)
                }
            }
            guard names.insert(path).inserted else { throw PortableBackupError.unsafeEntry(path) }
            entries.append(ArchiveEntry(path: path, isDirectory: isDirectory, uncompressedSize: UInt64(expandedSize)))
            offset = end
        }
        return entries
    }

    private static func normalizedArchivePath(_ rawPath: String) throws -> String {
        guard !rawPath.hasPrefix("/"), !rawPath.contains("\\"), !rawPath.contains("\0") else {
            throw PortableBackupError.unsafeEntry(rawPath)
        }
        var path = rawPath
        while path.hasPrefix("./") { path.removeFirst(2) }
        if path.isEmpty || path == "." { return "" }
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            if path.hasSuffix("/"), components.dropLast().allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) {
                return String(path.dropLast())
            }
            throw PortableBackupError.unsafeEntry(rawPath)
        }
        return path
    }

    private static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.contains("\0") else { return false }
        return path.split(separator: "/", omittingEmptySubsequences: false)
            .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private static func readUInt16(_ data: Data, _ offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32(_ data: Data, _ offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(value)
    }

    private static func runTool(executable: String, arguments: [String], workingDirectory: URL? = nil) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            throw PortableBackupError.archiveTool(error.localizedDescription)
        }
        guard process.terminationStatus == 0 else {
            throw PortableBackupError.archiveTool(
                "\(URL(fileURLWithPath: executable).lastPathComponent) exited with status \(process.terminationStatus)"
            )
        }
    }
}
