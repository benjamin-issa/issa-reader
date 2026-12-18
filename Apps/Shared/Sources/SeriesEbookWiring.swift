#if !os(tvOS)
import Foundation
import IssaCore
import Observation

/// Hands the model what "Ask across a series" asks of the rest of the app, and
/// follows its switch.
///
/// One call from each platform's services, beside `LocalBooksWiring`: the
/// model owns none of the settings, the Ask machinery or the reader's own
/// books, and is told about each through a closure it can be handed in a test.
@MainActor
enum SeriesEbookWiring {
    static func connect(
        app: AppModel, ask: AskCoordinator, settings: PlaybackSettings, local: LocalLibrary,
    ) {
        app.seriesEbooks = SeriesEbookContext(
            askOn: { [weak settings] in settings?.askEnabled ?? false },
            seriesOn: { [weak settings] in settings?.askSeries ?? false },
            answererOn: { [weak settings, weak ask] in
                guard let settings, let ask else { return false }
                return answersAcrossBooks(ask: ask, settings: settings)
            },
            removedByHand: { [weak settings] in Set(settings?.askSeriesHiddenRemoved ?? []) },
            rememberRemoval: { [weak settings] uuid in settings?.rememberSeriesHiddenRemoval(uuid) },
            localBooks: { [weak local] in
                guard let local else { return [] }
                return local.books.filter { !local.missingFiles.contains($0.uuid) }
            },
        )
        watchSwitch(settings: settings, app: app)
        #if ISSA_UITEST_FIXTURE
        SeriesEbookFixture.markIfRequested()
        #endif
    }

    /// Whether a question can be asked across books here: Apple's servers or
    /// one of the reader's accounts is on. The places the Ask sheet offers,
    /// asked the way it asks them, less the device's own model, which answers
    /// about one book only.
    static func answersAcrossBooks(ask: AskCoordinator, settings: PlaybackSettings) -> Bool {
        let availability = ask.deviceAvailability()
        return AskDefaults.offered(
            settings: settings, registered: ask.keys.registered,
            deviceSupported: AskDefaults.supported(availability),
            cloudOffered: availability.isReady && ask.cloudAvailability().offersSwitch,
        ).contains { $0 != .device }
    }

    /// The switch going off takes every copy fetched for it, whatever turned
    /// it off. Observed here rather than in the switch's view, so a setting
    /// changed any other way does the same.
    static func watchSwitch(settings: PlaybackSettings, app: AppModel) {
        withObservationTracking {
            _ = settings.askSeries
        } onChange: { [weak settings, weak app] in
            // `onChange` runs before the value is set; the hop reads it after.
            Task { @MainActor in
                guard let settings, let app else { return }
                if !settings.askSeries { app.seriesSwitchTurnedOff() }
                watchSwitch(settings: settings, app: app)
            }
        }
    }
}
#endif
