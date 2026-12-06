import Foundation

/// A song: an audio file on the phone. Its id is the file name.
struct Song: Codable, Hashable, Identifiable {
    var id: String
    var title: String
    var artist: String?
    /// Rider whose phone has the file (songs are sent from there to whoever needs them).
    var owner: String?
}

/// Songs live as plain files in the app's Documents folder (also visible in the Files app).
/// A track's id is its file name.
enum Library {
    static let extensions: Set<String> = ["mp3", "m4a", "aac", "wav", "aif", "aiff", "caf", "flac"]

    static var folder: URL { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    static func tracks() -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names
            .filter { extensions.contains(($0 as NSString).pathExtension.lowercased()) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func url(for name: String) -> URL? {
        guard let safe = sanitize(name) else { return nil }
        let url = folder.appendingPathComponent(safe)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func remove(_ name: String) {
        if let url = url(for: name) { try? FileManager.default.removeItem(at: url) }
    }

    /// Copies a file into the library. `name` overrides the file name (used for received songs).
    @discardableResult
    static func add(_ source: URL, name: String? = nil) -> Bool {
        guard let safe = sanitize(name ?? source.lastPathComponent) else { return false }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let dest = folder.appendingPathComponent(safe)
        try? FileManager.default.removeItem(at: dest)
        return (try? FileManager.default.copyItem(at: source, to: dest)) != nil
    }

    /// Whether this iPhone can keep and play a song with this file name (format check).
    static func canStore(_ name: String) -> Bool { sanitize(name) != nil }

    /// Only a bare audio file name is accepted (never a path).
    private static func sanitize(_ name: String) -> String? {
        let base = (name as NSString).lastPathComponent
        guard base == name, !base.hasPrefix("."),
              extensions.contains((base as NSString).pathExtension.lowercased()) else { return nil }
        return base
    }
}
