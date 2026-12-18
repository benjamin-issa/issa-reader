import BackgroundAssets
import ExtensionFoundation
import StoreKit

/// The extension Apple requires of any app that uses Apple-hosted asset packs.
///
/// The app has one pack, the optional search model for Ask, and its download
/// policy is on-demand: the system fetches it only when the app asks for it,
/// which it does when the reader taps Download in Settings and, since 1.12.1,
/// when they switch on Apple's servers or an AI account (the app's own rule,
/// `SearchModelAutoDownload`). Nothing here starts a download, and this
/// extension is never asked about an on-demand pack. It exists because
/// `AssetPackManager` will not work without it.
///
/// The app's side is `AppleHostedModelPack`.
@main
struct DownloaderExtension: StoreDownloaderExtension {
    /// Asked only about packs the system would fetch on its own, at install or
    /// update. The app ships none. The answer is Apple's default.
    func shouldDownload(_ assetPack: AssetPack) -> Bool {
        true
    }
}
