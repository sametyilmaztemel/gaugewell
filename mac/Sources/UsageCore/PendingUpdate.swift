import Foundation

/// An update that Claude Desktop has downloaded but cannot install while any profile is open.
/// Until then each idle profile closes itself to make way for it.
public enum PendingUpdate {
    public static func version(cache: String = NSHomeDirectory() + "/Library/Caches/com.anthropic.claudefordesktop.ShipIt",
                               app: String = "/Applications/Claude.app") -> String? {
        guard let installed = bundleVersion(app) else { return nil }
        let folders = ((try? FileManager.default.contentsOfDirectory(atPath: cache)) ?? []).filter { $0.hasPrefix("update.") }
        return folders.compactMap { bundleVersion("\(cache)/\($0)/Claude.app") }
            .filter { $0.compare(installed, options: .numeric) == .orderedDescending }
            .max { $0.compare($1, options: .numeric) == .orderedAscending }
    }

    public static func installed(app: String = "/Applications/Claude.app") -> String? { bundleVersion(app) }

    /// Reads the file itself: `Bundle` would keep the old version after an update.
    private static func bundleVersion(_ path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path + "/Contents/Info.plist"),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { return nil }
        return info["CFBundleShortVersionString"] as? String
    }
}
