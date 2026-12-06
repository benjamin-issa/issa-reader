import Foundation

public extension WatchBookStatus.State {
    /// Wanted on the Watch, and not going to arrive until the wearer does
    /// something there: there is no room for it, or its download failed and
    /// is not being tried again.
    ///
    /// Deliberately says no more than that. Why is the Watch's to show, on
    /// the Watch: the commonest reason is room, and how much room a device
    /// has free may not be sent to another one without the person's explicit
    /// permission. So the iPhone is told only that the book needs the
    /// wearer's attention, and says "Open Issa Reader on your Watch to see
    /// why."
    ///
    /// A name added after the first five. `State` is an open type, so a build
    /// that has never heard of this one still lists the book, in a state it
    /// does not know.
    static let needsAttention = Self(rawValue: "needsAttention")
}
