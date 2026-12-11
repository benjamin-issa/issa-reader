import Foundation
import IssaCore
import Testing

@testable import IssaWatchCore

/// The Watch app's and its widget extension's configuration files, read from
/// the checkout.
///
/// None of what these pin fails a build, and each fails the Watch quietly.
/// Without the audio background mode a book stops when the wrist goes down.
/// With a group name that is not the one the code writes to, the widgets draw
/// nothing. With a version written into a plist, the App Store refuses the
/// iPhone app for carrying a Watch app whose version is not its own, after
/// the archive has been made. So they are read here, where a slip shows the
/// same day.
@Suite("The Watch targets' configuration files")
struct WatchBundleConfigurationTests {
    /// The checkout's root: this file is `Packages/IssaWatchCore/Tests/…`.
    static var root: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }

    static func plist(_ path: String) throws -> [String: Any] {
        let data = try Data(contentsOf: root.appendingPathComponent(path))
        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        return try #require(plist as? [String: Any], "\(path) is not a dictionary")
    }

    @Test("the Watch app is the iPhone app's companion, can run without it, and plays in the background")
    func appInfo() throws {
        let info = try Self.plist("Apps/IssaReader-Watch/Info.plist")
        #expect(info["WKApplication"] as? Bool == true)
        #expect(info["WKCompanionAppBundleIdentifier"] as? String == "$(ISSA_BUNDLE_ID)")
        #expect(info["WKRunsIndependentlyOfCompanionApp"] as? Bool == true)
        #expect(info["UIBackgroundModes"] as? [String] == ["audio"])
        #expect(info["ITSAppUsesNonExemptEncryption"] as? Bool == false)
    }

    @Test("the widget extension is a WidgetKit extension")
    func widgetInfo() throws {
        let info = try Self.plist("Apps/IssaWatchWidgets/Info.plist")
        let point = (info["NSExtension"] as? [String: Any])?["NSExtensionPointIdentifier"] as? String
        #expect(point == "com.apple.widgetkit-extension")
    }

    /// Never a number written here: the project's own settings, which are the
    /// iPhone app's.
    @Test("both take their version and build from the project", arguments: [
        "Apps/IssaReader-Watch/Info.plist", "Apps/IssaWatchWidgets/Info.plist",
    ])
    func versions(_ path: String) throws {
        let info = try Self.plist(path)
        #expect(info["CFBundleShortVersionString"] as? String == "$(MARKETING_VERSION)")
        #expect(info["CFBundleVersion"] as? String == "$(CURRENT_PROJECT_VERSION)")
    }

    @Test("the Watch's project file sets no version of its own")
    func noVersionInTheSpec() throws {
        let spec = try String(contentsOf: Self.root.appendingPathComponent("project.watch.yml"), encoding: .utf8)
        let settings = spec.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
        let overrides = settings.filter { $0.contains("MARKETING_VERSION:") || $0.contains("CURRENT_PROJECT_VERSION:") }
        #expect(overrides.isEmpty)
    }

    /// The group the snapshot is written to and read from, and nothing else:
    /// each further entitlement is something the App ID has to be given by
    /// hand before an archive will sign.
    @Test("each is in the app's group, and claims nothing else", arguments: [
        "Apps/IssaReader-Watch/IssaReader-Watch.entitlements",
        "Apps/IssaWatchWidgets/IssaWatchWidgets.entitlements",
    ])
    func entitlements(_ path: String) throws {
        let entitlements = try Self.plist(path)
        #expect(Array(entitlements.keys) == ["com.apple.security.application-groups"])
        #expect(entitlements["com.apple.security.application-groups"] as? [String] == [CurrentBookSnapshotStore.appGroup])
    }

    /// The reasons, from Apple's list: disk space shown to the wearer and
    /// checked before a download (85F4.1, E174.1); the app's own defaults and
    /// its group's (CA92.1, 1C8F.1).
    @Test("each declares why it asks for free space and reads its defaults, and that it tracks nothing", arguments: [
        "Apps/IssaReader-Watch/PrivacyInfo.xcprivacy", "Apps/IssaWatchWidgets/PrivacyInfo.xcprivacy",
    ])
    func privacyManifest(_ path: String) throws {
        let manifest = try Self.plist(path)
        #expect(manifest["NSPrivacyTracking"] as? Bool == false)
        #expect((manifest["NSPrivacyTrackingDomains"] as? [Any])?.isEmpty == true)
        #expect((manifest["NSPrivacyCollectedDataTypes"] as? [Any])?.isEmpty == true)
        let declared = try #require(manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        var reasons: [String: Set<String>] = [:]
        for entry in declared {
            let type = try #require(entry["NSPrivacyAccessedAPIType"] as? String)
            reasons[type] = Set(entry["NSPrivacyAccessedAPITypeReasons"] as? [String] ?? [])
        }
        #expect(reasons == [
            "NSPrivacyAccessedAPICategoryDiskSpace": ["85F4.1", "E174.1"],
            "NSPrivacyAccessedAPICategoryUserDefaults": ["CA92.1", "1C8F.1"],
        ])
    }
}
