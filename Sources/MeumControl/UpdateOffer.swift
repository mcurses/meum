// What the automatic update check does with a release it found, and which release page meum opens.
//
// A version is written to update-offered (so it isn't offered again) only once the person has seen the offer or its
// install has started. A release waiting for the person to be away lives only in memory: if meum quits first, the
// next check finds it again instead of skipping it.
import Foundation

public enum UpdateOffer {
    public enum Step: Equatable, Sendable {
        /// Already offered (or installing): nothing to do.
        case nothing
        /// Install it once the person is away; not marked offered yet.
        case waitForAway
        /// Show the offer now, and mark the version offered.
        case offer
        /// Whether the version is written to update-offered now.
        public var marksOffered: Bool { self == .offer }
    }

    public static func step(found: String, offered: String?, installWhenAway: Bool) -> Step {
        if offered == found { return .nothing }
        return installWhenAway ? .waitForAway : .offer
    }

    /// The feed's release page, only when it is https: meum opens it on a press.
    public static func page(_ s: String?) -> URL? {
        guard let s, let u = URL(string: s), u.scheme?.lowercased() == "https", u.host?.isEmpty == false else { return nil }
        return u
    }
}
