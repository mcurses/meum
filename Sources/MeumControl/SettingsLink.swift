// The decision behind `meum://settings?pane=<pane>`: which Settings section a link may open. Pure; the app opens it.
// Only known panes: a link opens Settings at one of them and does nothing else.
import Foundation

public enum SettingsLink {
    /// The sections a link may open (the ids SettingsView scrolls to).
    public static let panes: Set<String> = ["widgets", "shortcuts", "hooks"]

    /// The pane a meum://settings link names; nil when it is not such a link or names no known pane.
    /// No `pane` opens Settings at the top ("").
    public static func pane(of url: URL) -> String? {
        guard url.scheme == "meum", url.host == "settings", url.path.isEmpty || url.path == "/" else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let p = items.first(where: { $0.name == "pane" })?.value else { return "" }
        return panes.contains(p) ? p : nil
    }
}
