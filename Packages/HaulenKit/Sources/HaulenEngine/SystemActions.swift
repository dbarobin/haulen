import AppKit
import HaulenCore

public enum SystemActions {
    /// Adds tags to those a file already has.
    public static func addFinderTags(_ names: [String], to path: String) {
        guard !names.isEmpty else { return }
        let url = NSURL(fileURLWithPath: path)
        var value: AnyObject?
        try? url.getResourceValue(&value, forKey: .tagNamesKey)
        let existing = value as? [String] ?? []
        let added = names.filter { !existing.contains($0) }
        if !added.isEmpty { try? url.setResourceValue(existing + added, forKey: .tagNamesKey) }
    }

    /// Adds a song to the Music library. The path is an argument of the script and never part of its text.
    public static func addToMusic(_ path: String) async -> Bool {
        let script = ["on run argv", "set theFile to (POSIX file (item 1 of argv)) as alias", "tell application \"Music\" to add theFile to library playlist 1", "end run"]
        let result = try? await Subprocess.run("/usr/bin/osascript", script.flatMap { ["-e", $0] } + ["--", path], timeout: 60)
        return result?.status == 0
    }

    public static func sleepMac() async { _ = try? await Subprocess.run("/usr/bin/pmset", ["sleepnow"], timeout: 10) }

    @discardableResult
    public static func moveToTrash(_ path: String) -> Bool {
        (try? FileManager.default.trashItem(at: URL(filePath: path), resultingItemURL: nil)) != nil
    }
}
