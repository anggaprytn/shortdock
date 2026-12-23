import Foundation

enum ActionKind: String, Codable, CaseIterable, Identifiable {
    case none
    case shortcut
    case launchApp
    case shellCommand

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none: return "No action"
        case .shortcut: return "Keyboard shortcut"
        case .launchApp: return "Open an app"
        case .shellCommand: return "Run a shell command"
        }
    }
}

struct ControlProfile: Codable, Equatable, Identifiable {
    var id: String
    var title: String = ""
    var action: ActionKind = .none
    var shortcut: String = "⌘K"
    var appPath: String = ""
    var shellCommand: String = ""
    var shellTimeoutSeconds: Int? = nil
    var iconFilename: String? = nil
}

struct PadProfile: Codable, Equatable, Identifiable {
    var name: String
    var brightness: Int
    var controls: [String: ControlProfile]

    var id: String { name }

    static func starter(named name: String = "Default") -> PadProfile {
        var controls: [String: ControlProfile] = [:]
        for key in 1...6 {
            let id = "key\(key)"
            controls[id] = ControlProfile(id: id)
        }
        for button in 7...9 {
            let id = "button\(button)"
            controls[id] = ControlProfile(id: id)
        }
        for knob in 1...3 {
            for suffix in ["Press", "CW", "CCW"] {
                let id = "knob\(knob)\(suffix)"
                controls[id] = ControlProfile(id: id)
            }
        }
        return PadProfile(name: name, brightness: 50, controls: controls)
    }

    func control(_ id: String) -> ControlProfile {
        controls[id] ?? ControlProfile(id: id)
    }
}

final class ProfileStore {
    private let rootURL: URL
    private let profilesURL: URL

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        rootURL = support.appendingPathComponent("ShortDock", isDirectory: true)
        profilesURL = rootURL.appendingPathComponent("Profiles", isDirectory: true)
        try? FileManager.default.createDirectory(at: profilesURL, withIntermediateDirectories: true)
    }

    func names() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: profilesURL, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension.lowercased() == "json" }
            .map { $0.deletingPathExtension().lastPathComponent }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func load(named name: String) -> PadProfile? {
        guard let data = try? Data(contentsOf: profileURL(for: name)),
              let profile = try? JSONDecoder().decode(PadProfile.self, from: data) else {
            return nil
        }
        return profile
    }

    func save(_ profile: PadProfile) throws {
        try FileManager.default.createDirectory(at: profilesURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(profile)
        try data.write(to: profileURL(for: profile.name), options: .atomic)
    }

    func create(named requestedName: String) -> PadProfile {
        let base = requestedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Profile" : requestedName
        let existing = Set(names().map { $0.lowercased() })
        var name = base
        var suffix = 2
        while existing.contains(name.lowercased()) {
            name = "\(base) \(suffix)"
            suffix += 1
        }
        let profile = PadProfile.starter(named: name)
        try? save(profile)
        return profile
    }

    func copyIcon(from sourceURL: URL, profileName: String, controlID: String) throws -> String {
        let profileDirectory = directoryURL(for: profileName)
        let assetsDirectory = profileDirectory.appendingPathComponent("assets", isDirectory: true)
        try FileManager.default.createDirectory(at: assetsDirectory, withIntermediateDirectories: true)

        let ext = sourceURL.pathExtension.isEmpty ? "img" : sourceURL.pathExtension.lowercased()
        let filename = "\(safeComponent(controlID))-\(UUID().uuidString.prefix(8)).\(ext)"
        let destination = assetsDirectory.appendingPathComponent(filename)
        let didStartScope = sourceURL.startAccessingSecurityScopedResource()
        defer { if didStartScope { sourceURL.stopAccessingSecurityScopedResource() } }
        try FileManager.default.copyItem(at: sourceURL, to: destination)
        return filename
    }

    func iconURL(profileName: String, filename: String?) -> URL? {
        guard let filename, !filename.contains("/"), !filename.contains("\\") else { return nil }
        let url = directoryURL(for: profileName).appendingPathComponent("assets", isDirectory: true).appendingPathComponent(filename)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func profileURL(for name: String) -> URL {
        profilesURL.appendingPathComponent(safeComponent(name)).appendingPathExtension("json")
    }

    private func directoryURL(for name: String) -> URL {
        profilesURL.appendingPathComponent(safeComponent(name), isDirectory: true)
    }

    private func safeComponent(_ value: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
        let cleaned = value.unicodeScalars.map { allowed.contains($0) ? String($0) : "-" }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "Profile" : cleaned
    }
}
