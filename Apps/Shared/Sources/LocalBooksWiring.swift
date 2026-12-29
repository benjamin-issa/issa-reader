#if !os(tvOS)
import Foundation

/// Hands the local library to the objects that keep state per book, for both
/// apps' services.
///
/// An account's exit keeps these books' state (`AppModel.localBookUUIDs`), a
/// book leaving the list lets its reader go at once, and one that is gone for
/// good takes its question index, reader style and level with it. The phone's
/// `AppServices` and the Mac's `MacAppServices` each had a copy of this, kept
/// in step by a comment.
@MainActor
enum LocalBooksWiring {
    /// - Parameter afterLoad: run once the library has loaded, for what needs
    ///   the books on disk to be known first.
    static func connect(
        app: AppModel, local: LocalLibrary, ask: AskCoordinator, settings: PlaybackSettings,
        afterLoad: @escaping @MainActor (LocalLibrary) -> Void = { _ in },
    ) {
        app.localBookUUIDs = { [local] in local.uuids }
        // A book of the reader's own keeps its history where it keeps its
        // place, on the device and in no account.
        app.history.keeping = { [settings] in settings.historyKeeping }
        app.history.localStore = { [local] in local.store }
        local.onRemove = { [app] uuid in app.releaseLocalBook(uuid) }
        local.onForget = { [ask, settings] uuid in
            ask.remove(bookUUID: uuid)
            settings.forgetBook(uuid)
        }
        // Before anything can be downloaded: what an earlier run's catalog
        // downloads left half-done is only taking room.
        local.catalogs.removeLeftovers()
        let loading = Task { [local] in await local.load() }
        // And the exit waits for it before it reads them. The list is filled
        // by `load()`, after a store read of its own, and an exit early in a
        // launch could overtake it: a book whose folder a backup did not bring
        // back is known only to the store, so neither the list nor the disk
        // named it, and its style, level and question index were purged.
        app.localBooksLoaded = { await loading.value }
        Task { [local] in
            await loading.value
            afterLoad(local)
        }
    }
}
#endif
