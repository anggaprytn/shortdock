import Darwin
import Foundation

enum ConfigurationStorageError: Error, LocalizedError {
    case directoryUnavailable(String)
    case lockFailed(Int32)
    case profileMissing(String)
    case profileUnreadable(String, String)
    case profileIncompatible(String, String)
    case invalidProfile(String)
    case snapshotFailed(String)
    case atomicWriteFailed(Int32)
    case interruptedRestore(String)

    var errorDescription: String? {
        switch self {
        case .directoryUnavailable(let path): return "ShortDock could not access its configuration folder at \(path)."
        case .lockFailed(let code): return "ShortDock could not lock configuration storage (errno \(code))."
        case .profileMissing(let name): return "Profile ‘\(name)’ is missing. Existing configuration was left unchanged."
        case .profileUnreadable(let name, let details): return "Profile ‘\(name)’ could not be read: \(details)"
        case .profileIncompatible(let name, let details): return "Profile ‘\(name)’ is incompatible: \(details)"
        case .invalidProfile(let details): return "The profile was not saved because validation failed: \(details)"
        case .snapshotFailed(let details): return "ShortDock could not preserve the last known-good configuration: \(details)"
        case .atomicWriteFailed(let code): return "ShortDock could not atomically save configuration (errno \(code))."
        case .interruptedRestore(let details): return "Backup restore did not complete: \(details)"
        }
    }
}

struct LoadedProfile {
    let profile: PadProfile
    let requiresSchemaMigration: Bool
}

struct PortableConfigurationCopy {
    let profileNames: [String]
    let includesAgentRadarArchive: Bool
    let externalConnectionCount: Int
}

/// A process-local recursive lock plus a file lock keeps all ShortDock
/// configuration writers serialized across windows and app processes.
enum ConfigurationFileLock {
    private static let processLock = NSRecursiveLock()

    static func withExclusiveLock<T>(
        rootURL: URL,
        fileManager: FileManager = .default,
        _ operation: () throws -> T
    ) throws -> T {
        processLock.lock()
        defer { processLock.unlock() }
        do {
            try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
        } catch {
            throw ConfigurationStorageError.directoryUnavailable("\(rootURL.path): \(error.localizedDescription)")
        }
        let lockURL = rootURL.appendingPathComponent("Configuration.lock")
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR, mode_t(S_IRUSR | S_IWUSR))
        guard descriptor >= 0 else { throw ConfigurationStorageError.lockFailed(errno) }
        defer { close(descriptor) }
        while flock(descriptor, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            throw ConfigurationStorageError.lockFailed(errno)
        }
        defer { _ = flock(descriptor, LOCK_UN) }
        return try operation()
    }
}

/// All profile JSON and custom artwork live under this stable user-level
/// Application Support directory, independent of the app bundle's location.
final class ProfileStore {
    static let automaticSnapshotLimit = 10

    let rootURL: URL
    let profilesURL: URL
    private let fileManager: FileManager

    init(rootURL: URL? = nil, fileManager: FileManager = .default) {
        self.fileManager = fileManager
        if let rootURL {
            self.rootURL = rootURL
        } else {
            let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            self.rootURL = support.appendingPathComponent("ShortDock", isDirectory: true)
        }
        profilesURL = self.rootURL.appendingPathComponent("Profiles", isDirectory: true)
    }

    func names() throws -> [String] {
        try withExclusiveLock {
            try namesUnlocked()
        }
    }

    func load(named name: String) throws -> LoadedProfile {
        try withExclusiveLock {
            let url = profileURL(for: name)
            guard fileManager.fileExists(atPath: url.path) else {
                throw ConfigurationStorageError.profileMissing(name)
            }
            guard try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw ConfigurationStorageError.profileIncompatible(name, "the profile file is a symbolic link")
            }
            let data: Data
            do {
                data = try Data(contentsOf: url)
            } catch {
                throw ConfigurationStorageError.profileUnreadable(name, error.localizedDescription)
            }
            return try ProfileFileValidator.decode(data, expectedName: name)
        }
    }

    func save(
        _ profile: PadProfile,
        preferences: PortableAppPreferences? = nil,
        reason: String = "profile-save"
    ) throws {
        try withExclusiveLock {
            try fileManager.createDirectory(at: profilesURL, withIntermediateDirectories: true)
            try validateAssetReferences(in: profile)
            let data = try ProfileFileValidator.encodeAndValidate(profile)
            let target = profileURL(for: profile.name)

            if fileManager.fileExists(atPath: target.path) {
                guard try target.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                    throw ConfigurationStorageError.profileIncompatible(profile.name, "the existing file is a symbolic link and will not be overwritten")
                }
                let oldData: Data
                do {
                    oldData = try Data(contentsOf: target)
                } catch {
                    throw ConfigurationStorageError.profileUnreadable(profile.name, error.localizedDescription)
                }
                do {
                    _ = try ProfileFileValidator.decode(oldData, expectedName: profile.name)
                } catch {
                    try snapshotProfile(name: profile.name, rawData: oldData, preferences: preferences, reason: "unreadable-before-\(reason)")
                    throw ConfigurationStorageError.profileIncompatible(
                        profile.name,
                        "the existing file was preserved and will not be overwritten (\(error.localizedDescription))"
                    )
                }
                guard oldData != data else { return }
                try snapshotProfile(name: profile.name, rawData: oldData, preferences: preferences, reason: reason)
            }

            try AtomicConfigurationFile.replace(data, at: target)
        }
    }

    func create(
        named requestedName: String,
        preferences: PortableAppPreferences? = nil
    ) throws -> PadProfile {
        try withExclusiveLock {
            let trimmed = requestedName.trimmingCharacters(in: .whitespacesAndNewlines)
            let base = trimmed.isEmpty ? "Profile" : trimmed
            let existing = Set(try namesUnlocked().map { $0.lowercased() })
            var name = base
            var suffix = 2
            while existing.contains(safeComponent(name).lowercased()) {
                name = "\(base) \(suffix)"
                suffix += 1
            }
            let profile = PadProfile.starter(named: name)
            try fileManager.createDirectory(at: profilesURL, withIntermediateDirectories: true)
            try AtomicConfigurationFile.replace(try ProfileFileValidator.encodeAndValidate(profile), at: profileURL(for: name))
            _ = preferences
            return profile
        }
    }

    func copyIcon(from sourceURL: URL, profileName: String, pageID: String, controlID: String) throws -> String {
        try withExclusiveLock {
            let assetsDirectory = pageDirectory(profileName: profileName, pageID: pageID)
                .appendingPathComponent("assets", isDirectory: true)
            try fileManager.createDirectory(at: assetsDirectory, withIntermediateDirectories: true)

            let ext = sourceURL.pathExtension.isEmpty ? "img" : sourceURL.pathExtension.lowercased()
            let filename = "\(safeComponent(controlID))-\(UUID().uuidString.prefix(8)).\(ext)"
            let destination = assetsDirectory.appendingPathComponent(filename)
            let didStartScope = sourceURL.startAccessingSecurityScopedResource()
            defer { if didStartScope { sourceURL.stopAccessingSecurityScopedResource() } }
            try fileManager.copyItem(at: sourceURL, to: destination)
            return filename
        }
    }

    func iconURL(profileName: String, pageID: String, filename: String?) -> URL? {
        guard let filename, Self.isSafeAssetFilename(filename) else { return nil }
        let pageURL = pageDirectory(profileName: profileName, pageID: pageID)
            .appendingPathComponent("assets", isDirectory: true)
            .appendingPathComponent(filename)
        if fileManager.fileExists(atPath: pageURL.path) { return pageURL }

        // Earlier ShortDock versions stored artwork at the profile root.
        let legacyURL = directoryURL(for: profileName)
            .appendingPathComponent("assets", isDirectory: true)
            .appendingPathComponent(filename)
        return fileManager.fileExists(atPath: legacyURL.path) ? legacyURL : nil
    }

    func component(for name: String) -> String { safeComponent(name) }

    func profileDirectoryURL(for name: String) -> URL { directoryURL(for: name) }

    /// Copies one consistent, validated view of all profile JSON and artwork.
    /// The lock covers profile reads and asset copies so another ShortDock
    /// process cannot split a backup across two configuration revisions.
    func copyPortableConfiguration(to destination: URL) throws -> PortableConfigurationCopy {
        try withExclusiveLock {
            let names = try namesUnlocked()
            guard !names.isEmpty else {
                throw PortableBackupError.invalidArchive("there are no profiles to export")
            }
            let destinationProfiles = destination.appendingPathComponent("Profiles", isDirectory: true)
            try fileManager.createDirectory(at: destinationProfiles, withIntermediateDirectories: true)
            for name in names {
                let sourceURL = profileURL(for: name)
                let data: Data
                do {
                    data = try Data(contentsOf: sourceURL)
                } catch {
                    throw ConfigurationStorageError.profileUnreadable(name, error.localizedDescription)
                }
                let loaded = try ProfileFileValidator.decode(data, expectedName: name)
                var profile = loaded.profile
                _ = profile.migrateWorkspaceNavigationPresetMappings()
                try validateAssetReferences(in: profile)
                let targetDirectory = destinationProfiles.appendingPathComponent(safeComponent(name), isDirectory: true)
                try AtomicConfigurationFile.replace(
                    ProfileFileValidator.encodeAndValidate(profile),
                    at: targetDirectory.deletingLastPathComponent()
                        .appendingPathComponent(safeComponent(name)).appendingPathExtension("json")
                )
                let sourceDirectory = directoryURL(for: name)
                if fileManager.fileExists(atPath: sourceDirectory.path) {
                    guard try sourceDirectory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                        throw PortableBackupError.unsafeEntry(sourceDirectory.lastPathComponent)
                    }
                    try fileManager.copyItem(at: sourceDirectory, to: targetDirectory)
                }
            }

            let agentRadarURL = rootURL.appendingPathComponent("AgentRadar.json")
            let includesAgentRadarArchive: Bool
            if fileManager.fileExists(atPath: agentRadarURL.path) {
                let values = try agentRadarURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else {
                    throw PortableBackupError.unsafeEntry(agentRadarURL.lastPathComponent)
                }
                try AgentRadarArchiveValidator.validate(Data(contentsOf: agentRadarURL))
                try fileManager.copyItem(at: agentRadarURL, to: destination.appendingPathComponent("AgentRadar.json"))
                includesAgentRadarArchive = true
            } else {
                includesAgentRadarArchive = false
            }

            let connectionsURL = rootURL.appendingPathComponent("Connections.json")
            let connectionArchive: ExternalConnectionArchive
            if fileManager.fileExists(atPath: connectionsURL.path) {
                let values = try connectionsURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else {
                    throw PortableBackupError.unsafeEntry(connectionsURL.lastPathComponent)
                }
                connectionArchive = try JSONDecoder().decode(ExternalConnectionArchive.self, from: Data(contentsOf: connectionsURL))
                try connectionArchive.validate()
            } else {
                connectionArchive = ExternalConnectionArchive()
            }
            let connectionEncoder = JSONEncoder()
            connectionEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try AtomicConfigurationFile.replace(
                connectionEncoder.encode(connectionArchive),
                at: destination.appendingPathComponent("Connections.json")
            )

            let deploymentStateURL = rootURL.appendingPathComponent("CoolifyDeployments.json")
            let deploymentStates: [String: CoolifyPersistedConnectionState]
            if fileManager.fileExists(atPath: deploymentStateURL.path) {
                let values = try deploymentStateURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else {
                    throw PortableBackupError.unsafeEntry(deploymentStateURL.lastPathComponent)
                }
                deploymentStates = try CoolifyStateStore.decodeArchive(Data(contentsOf: deploymentStateURL))
            } else {
                deploymentStates = [:]
            }
            try AtomicConfigurationFile.replace(
                try CoolifyStateStore.encodeArchive(deploymentStates),
                at: destination.appendingPathComponent("CoolifyDeployments.json")
            )
            return PortableConfigurationCopy(
                profileNames: names,
                includesAgentRadarArchive: includesAgentRadarArchive,
                externalConnectionCount: connectionArchive.connections.count
            )
        }
    }

    func snapshotCount(fullConfiguration: Bool = false) throws -> Int {
        try withExclusiveLock {
            let url = automaticSnapshotDirectory(fullConfiguration: fullConfiguration)
            guard fileManager.fileExists(atPath: url.path) else { return 0 }
            return try fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix("snapshot-") }.count
        }
    }

    func capturePreImportSnapshot(preferences: PortableAppPreferences) throws {
        try captureFullSnapshot(preferences: preferences, reason: "before-import")
    }

    func captureFullSnapshot(preferences: PortableAppPreferences, reason: String) throws {
        try withExclusiveLock {
            try snapshotWholeConfiguration(preferences: preferences, reason: reason)
        }
    }

    func applyBackup(
        _ inspection: PortableBackupInspection,
        currentPreferences: PortableAppPreferences
    ) throws -> PortableAppPreferences {
        try withExclusiveLock {
            try snapshotWholeConfiguration(preferences: currentPreferences, reason: "before-import")

            let incomingProfiles = inspection.stagingDirectoryURL.appendingPathComponent("Profiles", isDirectory: true)
            let importedProfiles = rootURL.appendingPathComponent(".Profiles.importing-\(UUID().uuidString)", isDirectory: true)
            try fileManager.copyItem(at: incomingProfiles, to: importedProfiles)
            do {
                try validateProfileDirectory(importedProfiles)
            } catch {
                try? fileManager.removeItem(at: importedProfiles)
                throw ConfigurationStorageError.interruptedRestore(error.localizedDescription)
            }

            let stagedRadarURL = inspection.stagingDirectoryURL.appendingPathComponent("AgentRadar.json")
            let stagedRadarData: Data?
            if fileManager.fileExists(atPath: stagedRadarURL.path) {
                do {
                    let data = try Data(contentsOf: stagedRadarURL)
                    try AgentRadarArchiveValidator.validate(data)
                    stagedRadarData = data
                } catch {
                    try? fileManager.removeItem(at: importedProfiles)
                    throw ConfigurationStorageError.interruptedRestore("the Agent Radar archive could not be validated: \(error.localizedDescription)")
                }
            } else {
                stagedRadarData = nil
            }
            let stagedConnectionsURL = inspection.stagingDirectoryURL.appendingPathComponent("Connections.json")
            let stagedConnectionsData: Data
            if fileManager.fileExists(atPath: stagedConnectionsURL.path) {
                do {
                    let data = try Data(contentsOf: stagedConnectionsURL)
                    let archive = try JSONDecoder().decode(ExternalConnectionArchive.self, from: data)
                    try archive.validate()
                    stagedConnectionsData = data
                } catch {
                    try? fileManager.removeItem(at: importedProfiles)
                    throw ConfigurationStorageError.interruptedRestore("the external connection settings could not be validated: \(error.localizedDescription)")
                }
            } else {
                stagedConnectionsData = try JSONEncoder().encode(ExternalConnectionArchive())
            }
            let stagedDeploymentStateURL = inspection.stagingDirectoryURL.appendingPathComponent("CoolifyDeployments.json")
            let stagedDeploymentStateData: Data
            if fileManager.fileExists(atPath: stagedDeploymentStateURL.path) {
                do {
                    let data = try Data(contentsOf: stagedDeploymentStateURL)
                    _ = try CoolifyStateStore.decodeArchive(data)
                    stagedDeploymentStateData = data
                } catch {
                    try? fileManager.removeItem(at: importedProfiles)
                    throw ConfigurationStorageError.interruptedRestore("the Coolify deployment state could not be validated: \(error.localizedDescription)")
                }
            } else {
                stagedDeploymentStateData = try CoolifyStateStore.encodeArchive([:])
            }
            let radarURL = rootURL.appendingPathComponent("AgentRadar.json")
            let oldRadarData: Data?
            if fileManager.fileExists(atPath: radarURL.path) {
                let values = try radarURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else {
                    try? fileManager.removeItem(at: importedProfiles)
                    throw ConfigurationStorageError.interruptedRestore("the current Agent Radar archive is not a regular file and was left untouched")
                }
                do {
                    oldRadarData = try Data(contentsOf: radarURL)
                } catch {
                    try? fileManager.removeItem(at: importedProfiles)
                    throw ConfigurationStorageError.interruptedRestore("the current Agent Radar archive could not be preserved: \(error.localizedDescription)")
                }
            } else {
                oldRadarData = nil
            }
            let connectionsURL = rootURL.appendingPathComponent("Connections.json")
            let oldConnectionsData: Data?
            if fileManager.fileExists(atPath: connectionsURL.path) {
                let values = try connectionsURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else {
                    try? fileManager.removeItem(at: importedProfiles)
                    throw ConfigurationStorageError.interruptedRestore("the current external connection settings are not a regular file and were left untouched")
                }
                do {
                    oldConnectionsData = try Data(contentsOf: connectionsURL)
                } catch {
                    try? fileManager.removeItem(at: importedProfiles)
                    throw ConfigurationStorageError.interruptedRestore("the current external connection settings could not be preserved: \(error.localizedDescription)")
                }
            } else {
                oldConnectionsData = nil
            }
            let deploymentStateURL = rootURL.appendingPathComponent("CoolifyDeployments.json")
            let oldDeploymentStateData: Data?
            if fileManager.fileExists(atPath: deploymentStateURL.path) {
                let values = try deploymentStateURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else {
                    try? fileManager.removeItem(at: importedProfiles)
                    throw ConfigurationStorageError.interruptedRestore("the current Coolify deployment state is not a regular file and was left untouched")
                }
                do {
                    oldDeploymentStateData = try Data(contentsOf: deploymentStateURL)
                } catch {
                    try? fileManager.removeItem(at: importedProfiles)
                    throw ConfigurationStorageError.interruptedRestore("the current Coolify deployment state could not be preserved: \(error.localizedDescription)")
                }
            } else {
                oldDeploymentStateData = nil
            }
            let hadProfiles = fileManager.fileExists(atPath: profilesURL.path)
            var profilesInstalled = false
            do {
                if hadProfiles {
                    let result = importedProfiles.path.withCString { newPath in
                        profilesURL.path.withCString { oldPath in
                            renamex_np(newPath, oldPath, UInt32(RENAME_SWAP))
                        }
                    }
                    guard result == 0 else {
                        throw ConfigurationStorageError.interruptedRestore("the atomic profile directory swap failed (errno \(errno))")
                    }
                } else {
                    guard rename(importedProfiles.path, profilesURL.path) == 0 else {
                        throw ConfigurationStorageError.interruptedRestore("the imported profile directory could not be installed (errno \(errno))")
                    }
                }
                profilesInstalled = true

                if let stagedRadarData {
                    try AtomicConfigurationFile.replace(stagedRadarData, at: radarURL)
                } else if fileManager.fileExists(atPath: radarURL.path) {
                    try fileManager.removeItem(at: radarURL)
                }
                try AtomicConfigurationFile.replace(stagedConnectionsData, at: connectionsURL)
                try AtomicConfigurationFile.replace(stagedDeploymentStateData, at: deploymentStateURL)
                try synchronizeDirectory(rootURL)
            } catch {
                do {
                    if profilesInstalled {
                        if hadProfiles {
                            let rollbackResult = importedProfiles.path.withCString { newPath in
                                profilesURL.path.withCString { oldPath in
                                    renamex_np(newPath, oldPath, UInt32(RENAME_SWAP))
                                }
                            }
                            guard rollbackResult == 0 else {
                                throw ConfigurationStorageError.interruptedRestore("profile rollback failed (errno \(errno))")
                            }
                        } else {
                            try fileManager.removeItem(at: profilesURL)
                        }
                    }
                    if let oldRadarData {
                        try AtomicConfigurationFile.replace(oldRadarData, at: radarURL)
                    } else if fileManager.fileExists(atPath: radarURL.path) {
                        try fileManager.removeItem(at: radarURL)
                    }
                    if let oldConnectionsData {
                        try AtomicConfigurationFile.replace(oldConnectionsData, at: connectionsURL)
                    } else if fileManager.fileExists(atPath: connectionsURL.path) {
                        try fileManager.removeItem(at: connectionsURL)
                    }
                    if let oldDeploymentStateData {
                        try AtomicConfigurationFile.replace(oldDeploymentStateData, at: deploymentStateURL)
                    } else if fileManager.fileExists(atPath: deploymentStateURL.path) {
                        try fileManager.removeItem(at: deploymentStateURL)
                    }
                    try? fileManager.removeItem(at: importedProfiles)
                } catch {
                    throw ConfigurationStorageError.interruptedRestore(
                        "restore failed and rollback needs recovery from Backups/Automatic/Full: \(error.localizedDescription)"
                    )
                }
                throw ConfigurationStorageError.interruptedRestore(error.localizedDescription)
            }
            if hadProfiles { try? fileManager.removeItem(at: importedProfiles) }
            return inspection.preferences
        }
    }

    func validateAssetReferences(in profile: PadProfile, under profilesDirectory: URL? = nil) throws {
        let profileRoot = (profilesDirectory ?? profilesURL).appendingPathComponent(safeComponent(profile.name), isDirectory: true)
        for page in profile.pages {
            for control in page.controls.values {
                guard let filename = control.iconFilename else { continue }
                guard Self.isSafeAssetFilename(filename) else {
                    throw ConfigurationStorageError.invalidProfile("\(profile.name) contains an unsafe artwork filename")
                }
                let pageAsset = profileRoot.appendingPathComponent("pages", isDirectory: true)
                    .appendingPathComponent(safeComponent(page.id), isDirectory: true)
                    .appendingPathComponent("assets", isDirectory: true)
                    .appendingPathComponent(filename)
                let legacyAsset = profileRoot.appendingPathComponent("assets", isDirectory: true).appendingPathComponent(filename)
                guard assetExistsSafely(at: pageAsset) || assetExistsSafely(at: legacyAsset) else {
                    throw ConfigurationStorageError.invalidProfile("\(profile.name) references missing artwork ‘\(filename)’ on \(page.id)/\(control.id)")
                }
            }
        }
    }

    private func namesUnlocked() throws -> [String] {
        guard fileManager.fileExists(atPath: profilesURL.path) else { return [] }
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: profilesURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ConfigurationStorageError.directoryUnavailable(profilesURL.path)
        }
        do {
            let profileFiles = try fileManager.contentsOfDirectory(at: profilesURL, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                .filter { $0.pathExtension.lowercased() == "json" }
            for file in profileFiles {
                let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else {
                    throw ConfigurationStorageError.directoryUnavailable("profile entry ‘\(file.lastPathComponent)’ is not a regular file")
                }
            }
            return profileFiles
                .map { $0.deletingPathExtension().lastPathComponent }
                .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        } catch {
            throw ConfigurationStorageError.directoryUnavailable("\(profilesURL.path): \(error.localizedDescription)")
        }
    }

    private func snapshotProfile(
        name: String,
        rawData: Data,
        preferences: PortableAppPreferences?,
        reason: String
    ) throws {
        let snapshotRoot = automaticSnapshotDirectory(fullConfiguration: false)
        try fileManager.createDirectory(at: snapshotRoot, withIntermediateDirectories: true)
        let token = UUID().uuidString
        let staging = snapshotRoot.appendingPathComponent(".pending-\(token)", isDirectory: true)
        let destination = snapshotRoot.appendingPathComponent(snapshotName(), isDirectory: true)
        do {
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
            let profileCopies = staging.appendingPathComponent("Profiles", isDirectory: true)
            try fileManager.createDirectory(at: profileCopies, withIntermediateDirectories: true)
            try AtomicConfigurationFile.replace(
                rawData,
                at: profileCopies.appendingPathComponent(safeComponent(name)).appendingPathExtension("json")
            )
            let profileDirectory = directoryURL(for: name)
            if fileManager.fileExists(atPath: profileDirectory.path) {
                try fileManager.copyItem(at: profileDirectory, to: profileCopies.appendingPathComponent(safeComponent(name), isDirectory: true))
            }
            if let preferences {
                try AtomicConfigurationFile.replace(try Self.encode(preferences), at: staging.appendingPathComponent("Preferences.json"))
            }
            let metadata = AutomaticSnapshotMetadata(
                createdAt: ISO8601DateFormatter().string(from: Date()),
                reason: reason,
                profileName: name
            )
            try AtomicConfigurationFile.replace(try Self.encode(metadata), at: staging.appendingPathComponent("Snapshot.json"))
            try fileManager.moveItem(at: staging, to: destination)
            try synchronizeDirectory(snapshotRoot)
            try rotateSnapshots(at: snapshotRoot)
        } catch {
            try? fileManager.removeItem(at: staging)
            throw ConfigurationStorageError.snapshotFailed(error.localizedDescription)
        }
    }

    private func snapshotWholeConfiguration(preferences: PortableAppPreferences, reason: String) throws {
        let snapshotRoot = automaticSnapshotDirectory(fullConfiguration: true)
        try fileManager.createDirectory(at: snapshotRoot, withIntermediateDirectories: true)
        let staging = snapshotRoot.appendingPathComponent(".pending-\(UUID().uuidString)", isDirectory: true)
        let destination = snapshotRoot.appendingPathComponent(snapshotName(), isDirectory: true)
        do {
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
            if fileManager.fileExists(atPath: profilesURL.path) {
                try fileManager.copyItem(at: profilesURL, to: staging.appendingPathComponent("Profiles", isDirectory: true))
            } else {
                try fileManager.createDirectory(at: staging.appendingPathComponent("Profiles", isDirectory: true), withIntermediateDirectories: true)
            }
            let agentRadarURL = rootURL.appendingPathComponent("AgentRadar.json")
            if fileManager.fileExists(atPath: agentRadarURL.path) {
                try fileManager.copyItem(at: agentRadarURL, to: staging.appendingPathComponent("AgentRadar.json"))
            }
            let connectionsURL = rootURL.appendingPathComponent("Connections.json")
            if fileManager.fileExists(atPath: connectionsURL.path) {
                let values = try connectionsURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else {
                    throw PortableBackupError.unsafeEntry(connectionsURL.lastPathComponent)
                }
                let archive = try JSONDecoder().decode(ExternalConnectionArchive.self, from: Data(contentsOf: connectionsURL))
                try archive.validate()
                try fileManager.copyItem(at: connectionsURL, to: staging.appendingPathComponent("Connections.json"))
            }
            let deploymentStateURL = rootURL.appendingPathComponent("CoolifyDeployments.json")
            if fileManager.fileExists(atPath: deploymentStateURL.path) {
                let values = try deploymentStateURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else {
                    throw PortableBackupError.unsafeEntry(deploymentStateURL.lastPathComponent)
                }
                _ = try CoolifyStateStore.decodeArchive(Data(contentsOf: deploymentStateURL))
                try fileManager.copyItem(at: deploymentStateURL, to: staging.appendingPathComponent("CoolifyDeployments.json"))
            }
            try AtomicConfigurationFile.replace(try Self.encode(preferences), at: staging.appendingPathComponent("Preferences.json"))
            let metadata = AutomaticSnapshotMetadata(
                createdAt: ISO8601DateFormatter().string(from: Date()),
                reason: reason,
                profileName: nil
            )
            try AtomicConfigurationFile.replace(try Self.encode(metadata), at: staging.appendingPathComponent("Snapshot.json"))
            try fileManager.moveItem(at: staging, to: destination)
            try synchronizeDirectory(snapshotRoot)
            try rotateSnapshots(at: snapshotRoot)
        } catch {
            try? fileManager.removeItem(at: staging)
            throw ConfigurationStorageError.snapshotFailed(error.localizedDescription)
        }
    }

    func validateProfileDirectory(_ directory: URL) throws {
        let files = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey])
        let profileFiles = files.filter { $0.pathExtension.lowercased() == "json" }
        guard !profileFiles.isEmpty else { throw ConfigurationStorageError.invalidProfile("the backup contains no profile files") }
        var names = Set<String>()
        for file in profileFiles {
            let name = file.deletingPathExtension().lastPathComponent
            guard names.insert(name.lowercased()).inserted else {
                throw ConfigurationStorageError.invalidProfile("duplicate profile name ‘\(name)’")
            }
            let loaded = try ProfileFileValidator.decode(Data(contentsOf: file), expectedName: name)
            try validateAssetReferences(in: loaded.profile, under: directory)
        }
        for item in files where item.pathExtension.lowercased() != "json" {
            let values = try item.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard values.isSymbolicLink != true,
                  values.isDirectory == true,
                  names.contains(item.lastPathComponent.lowercased()) else {
                throw ConfigurationStorageError.invalidProfile("the Profiles directory contains an unexpected item ‘\(item.lastPathComponent)’")
            }
        }
    }

    private func rotateSnapshots(at directory: URL) throws {
        let snapshots = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])
            .filter { $0.lastPathComponent.hasPrefix("snapshot-") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for old in snapshots.prefix(max(0, snapshots.count - Self.automaticSnapshotLimit)) {
            try fileManager.removeItem(at: old)
        }
    }

    private func automaticSnapshotDirectory(fullConfiguration: Bool) -> URL {
        rootURL.appendingPathComponent("Backups", isDirectory: true)
            .appendingPathComponent("Automatic", isDirectory: true)
            .appendingPathComponent(fullConfiguration ? "Full" : "Profiles", isDirectory: true)
    }

    private func snapshotName() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss.SSS'Z'"
        return "snapshot-\(formatter.string(from: Date()))-\(UUID().uuidString.prefix(8))"
    }

    private func profileURL(for name: String) -> URL {
        profilesURL.appendingPathComponent(safeComponent(name)).appendingPathExtension("json")
    }

    private func directoryURL(for name: String) -> URL {
        profilesURL.appendingPathComponent(safeComponent(name), isDirectory: true)
    }

    private func pageDirectory(profileName: String, pageID: String) -> URL {
        directoryURL(for: profileName)
            .appendingPathComponent("pages", isDirectory: true)
            .appendingPathComponent(safeComponent(pageID), isDirectory: true)
    }

    private func safeComponent(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        let cleaned = value.unicodeScalars.map { allowed.contains($0) ? String($0) : "-" }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Profile" : cleaned
    }

    private static func isSafeAssetFilename(_ filename: String) -> Bool {
        !filename.isEmpty
            && filename != "."
            && filename != ".."
            && !filename.contains("/")
            && !filename.contains("\\")
            && !filename.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    private static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(value)
    }

    private func withExclusiveLock<T>(_ operation: () throws -> T) throws -> T {
        try ConfigurationFileLock.withExclusiveLock(rootURL: rootURL, fileManager: fileManager, operation)
    }

    private func synchronizeDirectory(_ directory: URL) throws {
        let descriptor = open(directory.path, O_RDONLY)
        guard descriptor >= 0 else { throw ConfigurationStorageError.atomicWriteFailed(errno) }
        defer { close(descriptor) }
        guard fsync(descriptor) == 0 else { throw ConfigurationStorageError.atomicWriteFailed(errno) }
    }

    private func assetExistsSafely(at url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return false }
        return values.isRegularFile == true && values.isSymbolicLink != true
    }
}

private struct AutomaticSnapshotMetadata: Codable {
    let createdAt: String
    let reason: String
    let profileName: String?
}

enum ProfileFileValidator {
    static func decode(_ data: Data, expectedName: String) throws -> LoadedProfile {
        let json: [String: Any]
        do {
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw ConfigurationStorageError.profileIncompatible(expectedName, "the document root is not an object")
            }
            json = object
        } catch let error as ConfigurationStorageError {
            throw error
        } catch {
            throw ConfigurationStorageError.profileUnreadable(expectedName, error.localizedDescription)
        }

        guard let savedName = json["name"] as? String,
              safeComponent(savedName) == safeComponent(expectedName) else {
            throw ConfigurationStorageError.profileIncompatible(expectedName, "the saved profile name does not match its file")
        }
        let schemaVersion: Int?
        if let rawVersion = json["schemaVersion"] {
            guard let number = rawVersion as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID(),
                  floor(number.doubleValue) == number.doubleValue else {
                throw ConfigurationStorageError.profileIncompatible(expectedName, "schemaVersion is not an integer")
            }
            schemaVersion = number.intValue
            guard let schemaVersion,
                  schemaVersion >= 0,
                  schemaVersion <= PadProfile.currentSchemaVersion else {
                throw ConfigurationStorageError.profileIncompatible(expectedName, "schemaVersion is newer than this ShortDock build supports")
            }
        } else {
            schemaVersion = nil
        }

        guard json["pages"] != nil || json["controls"] != nil else {
            throw ConfigurationStorageError.profileIncompatible(expectedName, "the file has no pages or legacy controls")
        }
        if let rawBrightness = json["brightness"] {
            guard let number = rawBrightness as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID(),
                  (0...100).contains(number.intValue) else {
                throw ConfigurationStorageError.profileIncompatible(expectedName, "brightness is outside 0–100")
            }
        }
        if let rawPages = json["pages"] {
            guard let pages = rawPages as? [[String: Any]],
                  schemaVersion == nil || pages.count >= 3 else {
                throw ConfigurationStorageError.profileIncompatible(expectedName, "the pages field is malformed or incomplete")
            }
            var pageIDs = Set<String>()
            for page in pages {
                guard let pageID = page["id"] as? String, !pageID.isEmpty,
                      pageIDs.insert(pageID).inserted else {
                    throw ConfigurationStorageError.profileIncompatible(expectedName, "page identifiers are missing or duplicated")
                }
                if let rawControls = page["controls"] {
                    guard let controls = rawControls as? [String: Any] else {
                        throw ConfigurationStorageError.profileIncompatible(expectedName, "page \(pageID) controls are malformed")
                    }
                    try validateControls(controls, expectedName: expectedName, schemaVersion: schemaVersion, pageID: pageID)
                }
            }
            if let activePageID = json["activePageID"] as? String,
               schemaVersion != nil,
               !pageIDs.contains(activePageID) {
                throw ConfigurationStorageError.profileIncompatible(expectedName, "activePageID does not match a saved page")
            }
        } else if schemaVersion != nil {
            throw ConfigurationStorageError.profileIncompatible(expectedName, "the current schema requires a pages array")
        }
        if let rawControls = json["controls"] {
            guard let controls = rawControls as? [String: Any] else {
                throw ConfigurationStorageError.profileIncompatible(expectedName, "global controls are malformed")
            }
            try validateControls(controls, expectedName: expectedName, schemaVersion: schemaVersion, pageID: nil)
        } else if schemaVersion != nil {
            throw ConfigurationStorageError.profileIncompatible(expectedName, "the current schema requires global controls")
        }

        let profile: PadProfile
        do {
            profile = try JSONDecoder().decode(PadProfile.self, from: data)
        } catch {
            throw ConfigurationStorageError.profileUnreadable(expectedName, error.localizedDescription)
        }
        try validate(profile)
        return LoadedProfile(profile: profile, requiresSchemaMigration: schemaVersion != PadProfile.currentSchemaVersion)
    }

    static func encodeAndValidate(_ profile: PadProfile) throws -> Data {
        try validate(profile)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data: Data
        do {
            data = try encoder.encode(profile)
        } catch {
            throw ConfigurationStorageError.invalidProfile(error.localizedDescription)
        }
        do {
            let roundTrip = try decode(data, expectedName: profile.name)
            guard roundTrip.profile == profile else {
                throw ConfigurationStorageError.invalidProfile("the encoded profile did not round-trip without changes")
            }
        } catch {
            throw ConfigurationStorageError.invalidProfile(error.localizedDescription)
        }
        return data
    }

    static func validate(_ profile: PadProfile) throws {
        guard !profile.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ConfigurationStorageError.invalidProfile("profile name is empty")
        }
        guard (0...100).contains(profile.brightness) else {
            throw ConfigurationStorageError.invalidProfile("brightness is outside 0–100")
        }
        guard profile.pages.count >= 3 else {
            throw ConfigurationStorageError.invalidProfile("three LCD pages are required")
        }
        let visibleIDs = profile.visiblePages.map(\.id)
        guard Set(visibleIDs).count == visibleIDs.count,
              visibleIDs.allSatisfy({ !$0.isEmpty }),
              visibleIDs.contains(profile.activePageID) else {
            throw ConfigurationStorageError.invalidProfile("page IDs or active page are invalid")
        }
        for page in profile.pages {
            for (key, control) in page.controls {
                guard key == control.id, PadPage.isLCDKey(key) else {
                    throw ConfigurationStorageError.invalidProfile("page \(page.id) has an invalid LCD key mapping")
                }
                try validate(control)
            }
        }
        for (key, control) in profile.controls {
            guard key == control.id, isKnownControlID(key) else {
                throw ConfigurationStorageError.invalidProfile("global control ‘\(key)’ is invalid")
            }
            try validate(control)
        }
    }

    private static func validateControls(
        _ controls: [String: Any],
        expectedName: String,
        schemaVersion: Int?,
        pageID: String?
    ) throws {
        for (key, rawValue) in controls {
            guard isKnownControlID(key), let value = rawValue as? [String: Any],
                  let savedID = value["id"] as? String, savedID == key else {
                throw ConfigurationStorageError.profileIncompatible(expectedName, "a control ID or record is malformed on \(pageID ?? "global controls")")
            }
            if schemaVersion != nil && (value["action"] == nil || value["display"] == nil) {
                throw ConfigurationStorageError.profileIncompatible(expectedName, "a current-schema control is missing required action or display data")
            }
            if let actionValue = value["action"] {
                guard let action = actionValue as? String, ActionKind(rawValue: action) != nil else {
                    throw ConfigurationStorageError.profileIncompatible(expectedName, "control \(key) has an unknown action")
                }
            }
            if let displayValue = value["display"] {
                guard let display = displayValue as? String, DisplayKind(rawValue: display) != nil else {
                    throw ConfigurationStorageError.profileIncompatible(expectedName, "control \(key) has an unknown display")
                }
            }
            if let filename = value["iconFilename"], !(filename is NSNull) {
                guard let filename = filename as? String,
                      !filename.isEmpty,
                      !filename.contains("/"),
                      !filename.contains("\\") else {
                    throw ConfigurationStorageError.profileIncompatible(expectedName, "control \(key) has an unsafe artwork filename")
                }
            }
        }
    }

    private static func validate(_ control: ControlProfile) throws {
        if let filename = control.iconFilename,
           filename.isEmpty || filename.contains("/") || filename.contains("\\") {
            throw ConfigurationStorageError.invalidProfile("\(control.id) has an unsafe artwork filename")
        }
    }

    private static func isKnownControlID(_ id: String) -> Bool {
        if PadPage.isLCDKey(id) { return true }
        if ["button7", "button8", "button9"].contains(id) { return true }
        guard id.hasPrefix("knob"),
              let number = Int(id.dropFirst(4).prefix(while: \.isNumber)),
              (1...3).contains(number) else { return false }
        let suffix = String(id.dropFirst(4 + String(number).count))
        return ["CCW", "CW", "Press"].contains(suffix)
    }

    private static func safeComponent(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        let cleaned = value.unicodeScalars.map { allowed.contains($0) ? String($0) : "-" }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Profile" : cleaned
    }
}

enum AtomicConfigurationFile {
    static func replace(_ data: Data, at destination: URL) throws {
        let directory = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).pending")
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard FileManager.default.createFile(
            atPath: temporary.path,
            contents: nil,
            attributes: [.posixPermissions: NSNumber(value: S_IRUSR | S_IWUSR)]
        ) else {
            throw ConfigurationStorageError.atomicWriteFailed(errno)
        }
        do {
            let handle = try FileHandle(forWritingTo: temporary)
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
        } catch {
            throw ConfigurationStorageError.atomicWriteFailed(errno == 0 ? EIO : errno)
        }
        guard rename(temporary.path, destination.path) == 0 else {
            throw ConfigurationStorageError.atomicWriteFailed(errno)
        }
        let descriptor = open(directory.path, O_RDONLY)
        guard descriptor >= 0 else { throw ConfigurationStorageError.atomicWriteFailed(errno) }
        defer { close(descriptor) }
        guard fsync(descriptor) == 0 else { throw ConfigurationStorageError.atomicWriteFailed(errno) }
    }
}
