import IssaWatchCore
import SwiftUI

/// "Sign in on iPhone": the Watch has no sign-in, and the iPhone had none to
/// give or could not be reached.
struct SignInOnPhoneView: View {
    @Environment(WatchAppModel.self) private var model

    var body: some View {
        WatchMessageScreen(
            heading: "Sign in on iPhone",
            message: "Open Issa Reader on your iPhone and sign in. This Watch will follow.",
        ) {
            Button("Try again") { model.tryAgain() }
                .buttonStyle(WatchPrimaryButtonStyle())
                .accessibilityIdentifier("watch.signIn.tryAgain")
            // The last resort, for a Watch away from its iPhone: reachable,
            // and not something to press by accident.
            Button("Use a code") { model.path.append(.code) }
                .buttonStyle(WatchLinkButtonStyle())
                .accessibilityIdentifier("watch.signIn.useCode")
        }
        .navigationTitle("Issa Reader")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// "Library session ended".
struct SessionEndedView: View {
    @Environment(WatchAppModel.self) private var model

    var body: some View {
        WatchMessageScreen(
            heading: "Library session ended",
            message: "Downloaded books still play. Open Issa Reader on your iPhone to sync again.",
        ) {
            Button("OK") { model.readNotice() }
                .buttonStyle(WatchPrimaryButtonStyle())
                .accessibilityIdentifier("watch.sessionEnded.ok")
        }
        .navigationTitle("Issa Reader")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// "Signed out".
struct SignedOutView: View {
    @Environment(WatchAppModel.self) private var model

    var body: some View {
        WatchMessageScreen(
            heading: "Signed out",
            message: "Books already on this Watch stay until you remove them.",
        ) {
            Button("Sign in again") {
                model.readNotice()
                model.tryAgain()
            }
            .buttonStyle(WatchPrimaryButtonStyle())
            .accessibilityIdentifier("watch.signedOut.signInAgain")
        }
        .navigationTitle("Issa Reader")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Asked the iPhone, and nothing yet to show. Brief: the iPhone answers in a
/// moment or not at all.
struct ConnectingView: View {
    var body: some View {
        VStack(spacing: 8) {
            ProgressView()
                .tint(WatchColors.accent.color)
            Text("Looking for your iPhone…")
                .font(.footnote)
                .foregroundStyle(WatchColors.secondaryText.color)
                .multilineTextAlignment(.center)
                .accessibilityIdentifier("watch.connecting")
        }
        .padding(.horizontal, WatchMetrics.edgePadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WatchColors.screen.color)
        .navigationTitle("Issa Reader")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// The news that the session ended or the Watch was signed out, laid over
/// the home screen of a Watch with books on it.
struct NoticeSheet: View {
    @Environment(WatchAppModel.self) private var model
    let notice: WatchNotice

    var body: some View {
        NavigationStack {
            switch notice {
            case .sessionEnded: SessionEndedView()
            case .signedOut: SignedOutView()
            }
        }
    }
}
