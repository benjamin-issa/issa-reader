import Foundation
import IssaCore

/// The sizes "Keep at most" offers, on the Watch's own Cleanup page and on
/// the iPhone's Watch Settings page alike.
///
/// One list for both, so a size chosen on one device is a row on the other
/// and never an odd value squeezed in between its neighbours.
public enum WatchKeepAtMost {
    /// In bytes, counted in thousands as sizes are shown. The default is
    /// among them.
    public static let choices: [Int64] = [1, 2, 4, 8, 16, 32].map { $0 * 1_000_000_000 }

    /// The choices, with the one in force among them even where it is none
    /// of these: the other device, on a later version, may have set another.
    public static func choices(including current: Int64) -> [Int64] {
        choices.contains(current) ? choices : (choices + [current]).sorted()
    }

    /// "2 GB".
    public static func title(_ bytes: Int64) -> String { ByteCountText.text(max(bytes, 0)) }
}
