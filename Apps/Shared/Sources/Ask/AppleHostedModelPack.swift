#if !os(tvOS)
import BackgroundAssets
import Foundation
import IssaAsk
import IssaCore
import System
#if os(macOS)
import Security
#endif

/// The search model's files as an Apple-hosted asset pack: the App Store's
/// copy, which `CoreMLEmbeddingModel` tries before its own download from this
/// project's GitHub Release.
///
/// The pack is on-demand, so nothing is fetched until the app asks: when the
/// reader taps Download, or, since 1.12.1, switches on Apple's servers or an
/// AI account (`SearchModelAutoDownload`). How the pack travels is the
/// system's, which no request of ours governs: an automatic download is held
/// to unmetered networks here by the coordinator, which stops it when the
/// network turns metered, and the stop drops the pack and its fetch
/// (`AskCoordinator.stopAutomaticDownloadOffWiFi`).
///
/// It is only a way of getting the files: the model copies them out, checks
/// them against the digests built into the app, and then has this drop the
/// pack. Nothing is loaded from the pack itself.
///
/// Apple's delivery is not something to lean on. Developers report fetches
/// that hang, packs that arrive and never unpack, and progress that is never
/// reported; and a pack that Apple has not yet approved for a build's testers
/// is simply not there. Every one of those ends the same way, in the caller:
/// the model falls back to its download.
struct AppleHostedModelPack: EmbeddingModelPackSource {
    /// The pack's ID in App Store Connect.
    let assetPackID: String
    /// The folder inside the pack that holds the model's files. An app's packs
    /// share one namespace of paths, so the model's are kept under its own ID
    /// (`Models/embeddinggemma-2-coreml-int8/Manifest.json`).
    let folder: String

    /// The pack for this build's model, or nil where the store cannot be asked:
    /// a simulator, or a build that is not in the app group the system keeps
    /// packs in. The Mac's Debug build is one of those (its entitlements have
    /// no group), and touching `AssetPackManager` without the group has been
    /// reported to crash.
    static func ifUsable(bundle: Bundle = .main) -> AppleHostedModelPack? {
        #if targetEnvironment(simulator)
        return nil
        #else
        guard isConfigured(info: bundle.infoDictionary ?? [:], isInGroup: isInAppGroup) else { return nil }
        return AppleHostedModelPack(
            assetPackID: CoreMLEmbeddingModel.assetPackID,
            folder: CoreMLEmbeddingModel.defaultModelID,
        )
        #endif
    }

    /// Whether an app with this Info.plist can use Apple-hosted packs: the
    /// three keys Apple asks for, and membership of the group the first names.
    static func isConfigured(info: [String: Any], isInGroup: (String) -> Bool) -> Bool {
        guard let group = info["BAAppGroupID"] as? String, !group.isEmpty,
              info["BAHasManagedAssetPacks"] as? Bool == true,
              info["BAUsesAppleHosting"] as? Bool == true
        else { return false }
        return isInGroup(group)
    }

    /// Whether this process is entitled to the app group.
    ///
    /// On the Mac the entitlement itself is read. Asking for the group's
    /// container is no test there: macOS hands back a URL of the right shape
    /// whether or not the app is in the group.
    static func isInAppGroup(_ group: String) -> Bool {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil),
              let value = SecTaskCopyValueForEntitlement(
                  task, "com.apple.security.application-groups" as CFString, nil,
              ),
              let groups = value as? [String]
        else { return false }
        return groups.contains(group)
        #else
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) != nil
        #endif
    }

    func makeAvailable(progress: @escaping @Sendable (Double) -> Void) async throws {
        let manager = AssetPackManager.shared
        // Throws when the store has no such pack for this build: not uploaded,
        // or not yet approved for the testers this build went to.
        let pack = try await manager.assetPack(withID: assetPackID)

        let id = assetPackID
        let watching = Task {
            for await update in manager.statusUpdates(forAssetPackWithID: id) {
                switch update {
                case .began:
                    progress(0)
                case let .downloading(_, download):
                    progress(download.fractionCompleted)
                case .finished:
                    progress(1)
                case .paused, .failed:
                    // Not signs of life. A fetch that stays paused, or failed
                    // without `ensureLocalAvailability` throwing, is one the
                    // caller should give up on.
                    break
                @unknown default:
                    break
                }
            }
        }
        defer { watching.cancel() }

        if #available(iOS 26.4, macOS 26.4, *) {
            try await manager.ensureLocalAvailability(of: pack, requireLatestVersion: false)
        } else {
            // The call 26.0 to 26.3 have. Named in full, because a plain
            // `ensureLocalAvailability(of: pack)` is read as the newer one
            // with its second argument defaulted.
            try await manager.ensureLocalAvailability(of:)(pack)
        }
    }

    func url(forRelativePath relativePath: String) async throws -> URL {
        try AssetPackManager.shared.url(for: FilePath("\(folder)/\(relativePath)"))
    }

    func discard() async {
        do {
            try await AssetPackManager.shared.remove(assetPackWithID: assetPackID)
        } catch {
            // Nothing there to remove is the usual reason, and is fine.
            IssaLog.info("ask embedding model pack not removed", [
                "kind": String(describing: type(of: error)),
            ])
        }
    }
}
#endif
