#if !os(tvOS)
import IssaCore
import IssaUI
import SwiftUI

/// Server address, then how to sign in.
///
/// Two routes, both ending in the same place — `AppModel.adopt(token:)`.
///
/// The browser is the answer for nearly everyone: `GET /api/v2/token/app`
/// shows the server's own sign-in page, which offers a password *and* every
/// identity provider its operator configured, and hands a token straight back.
/// That is why there is no separate password form. Asking "password or
/// provider?" up front is a question the reader often cannot answer — it is a
/// fact about their server, not about them — and the server's own page never
/// has to ask it. See `AppTokenGrant`.
///
/// The device code stays for a television, which has no browser worth using,
/// and as the fallback when a browser cannot be opened at all.
///
/// The client still never implements an OIDC client. The password route is the
/// server's own local credential check, not a federated one, and the browser
/// route only opens a page the server rendered — so which providers a reader
/// sees is entirely the server admin's business, and this app names none of them.
///
/// tvOS has its own form and its own reasons; see `TVSignInView`.
public struct SignInView: View {
    /// Where the reader is, carrying the model that route needs — so there is no
    /// way to be in a route without its model, or to hold a model for a route
    /// nobody is looking at.
    private enum Route {
        /// The whole of signing in, now: the field, the button, and the link.
        case address
        case browser(BrowserSignInModel)
        case pairing(DeviceSignInModel)
    }

    @Environment(AppModel.self) private var app
    /// The books on this device, and this window's way to them: the business
    /// of "Use Issa Reader without Storyteller".
    @Environment(LocalLibrary.self) private var localLibrary: LocalLibrary?
    @Environment(LocalBooksRoute.self) private var localRoute: LocalBooksRoute?
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    /// "Welcome." to an install nobody has signed in on, "Welcome back." to
    /// one somebody has. Read once, as the form appears.
    @State private var greeting = SignInGreeting(signedInBefore: SignInHistory.hasSignedInBefore())
    @State private var route: Route = .address
    @State private var address: String = ""
    @State private var connecting = false
    /// Why the reader is back here, when the browser route ended without
    /// either a token or an error — a real outcome the SDK cannot describe,
    /// and one that used to be rendered as nothing at all.
    @State private var signInNote: String?

    public init() {}

    public var body: some View {
        ZStack {
            Palette.paper.ignoresSafeArea()
            // Centred while it fits, and scrolling when it does not: the form
            // gained a button and a caption in 1.11.0, and at the larger text
            // sizes, or with the keyboard up on a small phone, it is taller
            // than the screen it used to be pinned to the middle of.
            GeometryReader { proxy in
                ScrollView {
                    content
                        .frame(maxWidth: 460)
                        .padding(Metrics.spacing32)
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                        // The screen's identifier, on the column itself: on
                        // the stack around a scroll view it reached no
                        // element a test could find.
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("screen.signIn")
                }
                .scrollBounceBehavior(.basedOnSize)
            }
        }
        .onAppear { if address.isEmpty { address = app.serverAddress } }
    }

    /// Busy with this form's own connect, or with any the model has under way
    /// — the taking of a cleartext offer, a launch's restore. A press meanwhile
    /// reached a `connect` that returned at once, and went on to open a sign-in
    /// against whatever address was left.
    private var busy: Bool { connecting || app.isConnecting }

    private var isAtAddress: Bool {
        if case .address = route { return true }
        return false
    }

    /// The URL the session is actually talking to, not a re-derivation of the
    /// text. `connect` resolves a bare hostname by probing, and `normalize`
    /// would undo that.
    private var serverURL: URL? {
        app.session?.serverURL ?? AppModel.normalizeServerURL(app.serverAddress)
    }

    /// Whether the address in the field would be spoken to in the clear.
    ///
    /// A bare address counts: it is tried over HTTPS first, but what
    /// `normalize` makes of it — and what a LAN server answers on — is plain
    /// HTTP, and the field's own hint suggests exactly that form.
    static func isCleartext(typed address: String) -> Bool {
        AppModel.normalizeServerURL(address)?.scheme?.lowercased() == "http"
    }

    private var serverLabel: String {
        serverURL?.absoluteString ?? app.serverAddress
    }

    @ViewBuilder
    private var content: some View {
        if app.phase == .expired, isAtAddress {
            expiredNotice
        } else {
            switch route {
            case .address:
                serverForm
            case let .browser(model):
                BrowserSignInView(model: model, serverAddress: serverLabel) { token in
                    adopt(token, from: model)
                } onCancel: { note in
                    // Cancelled here rather than in the view's `onDisappear`.
                    // The browser covers this hierarchy, so `onDisappear` fires
                    // while the sign-in is still going and cancelling there
                    // killed every attempt; leaving the route is the moment
                    // that actually means "stop".
                    model.cancel()
                    signInNote = note
                    route = .address
                }
            case let .pairing(model):
                DeviceCodeView(model: model) { token in
                    adopt(token)
                } onCancel: {
                    model.cancel()
                    route = .address
                }
            }
        }
    }

    /// - Parameter browser: the flow the token came from, stopped once it has
    ///   handed one over. Nothing else stops it now that the view does not.
    private func adopt(_ token: String, from browser: BrowserSignInModel? = nil) {
        Task {
            await app.adopt(token: token)
            browser?.cancel()
            // Only when it did not work. A successful adopt ends at
            // `.ready`, and `RootView` swaps this whole screen out — rewinding
            // first put the entry screen up for a frame on every successful
            // sign-in. When it *did* fail, `AppModel.adopt` has now set
            // `loadError`, so there is something to show.
            guard app.phase != .ready else { return }
            route = .address
        }
    }

    // MARK: - The address, and coming back to it

    /// Shown when a token has gone stale, rather than dropping the reader back
    /// to a blank address field.
    private var expiredNotice: some View {
        // In the form's own type and colours: "Sign in again" leads to the
        // form's routes, and backing out of one lands on the form itself.
        VStack(alignment: .leading, spacing: Metrics.spacing24) {
            VStack(alignment: .leading, spacing: Metrics.spacing8) {
                Text("Signed out").boardLabel(Palette.tangerineText.color)
                Text("Your session has ended.")
                    .font(BoardType.title)
                    .tracking(BoardType.titleTracking)
                    .foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text("Sessions last about a month. Your library and downloads are still here — sign in again to carry on.")
                    .font(BoardType.body)
                    .lineSpacing(1)
                    .foregroundStyle(Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(app.serverAddress)
                .font(BoardType.body.monospaced())
                .foregroundStyle(Palette.inkCaption.color)
            VStack(spacing: 0) {
                Button("Sign in again") {
                    Task { await startSignIn(then: .browser) }
                }
                .buttonStyle(BoardFilledButtonStyle())
                .accessibilityIdentifier("button.signInAgain")
                // A small link here, where the form has a button: this reader
                // already has a server.
                if localLibrary != nil {
                    BoardLink(title: CatalogCopy.withoutStoryteller, action: useWithoutStoryteller)
                        .accessibilityHint(withoutStorytellerHint)
                        .accessibilityIdentifier("link.withoutStoryteller")
                        .padding(.top, Metrics.spacing8)
                }
            }
        }
    }

    /// The form, as 1.11.0's design draws it: eleven things in one column,
    /// in groups 24 points apart.
    private var serverForm: some View {
        VStack(alignment: .leading, spacing: Metrics.spacing24) {
            VStack(alignment: .leading, spacing: Metrics.spacing8) {
                Text("Issa Reader").boardLabel(Palette.tangerineText.color)
                Text(greeting.title)
                    .font(BoardType.title)
                    .tracking(BoardType.titleTracking)
                    .foregroundStyle(Palette.ink)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text(greeting.lead)
                    .font(BoardType.body)
                    .lineSpacing(1)
                    .foregroundStyle(Palette.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: Metrics.spacing8) {
                Text("Server").boardLabel()
                // Was `storyteller.home.arpa` — RFC 8375's home-network domain,
                // correct and completely opaque to anyone who has not read the
                // RFC. A placeholder's job is to show the shape of the answer.
                // A string literal handed to `Text` is a `LocalizedStringKey`
                // and gets parsed as Markdown, which autolinks a bare URL and
                // paints it in the tint — so the example address came out
                // looking like text somebody had already typed and tapped.
                // `verbatim` skips that parse, and a `Text` carries its own
                // colour, so the prompt can hold both.
                //
                // In `prompt:`, not an overlay. The overlay was
                // `.accessibilityHidden(true)` over a `TextField("")`, which
                // left the field with no accessible name at all: VoiceOver
                // announced a bare "text field" on the first screen of the app.
                TextField(
                    "Server",
                    text: $address,
                    prompt: Text(verbatim: "https://yourlibrary.com")
                        .foregroundStyle(Palette.inkCaption.color),
                )
                .labelsHidden()
                .accessibilityIdentifier("field.serverAddress")
                .boardField()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    #endif
                Text("Your library's web address. On your own network it might look like 192.168.1.10:8001.")
                    .boardCaption()

                // Moved here from the deleted chooser, so the fact is in view
                // while the address that causes it is being typed. It is about
                // the connection, not the route: both ways in send the same
                // credential to the same server over the same wire.
                //
                // From the field, not from `serverURL`. That is the session's
                // or the stored server's, so while a new address was typed
                // the line described the previous one: no warning for a fresh
                // `http://` address, and a red one under an `https://` address
                // typed over a stored LAN server.
                if Self.isCleartext(typed: address) {
                    Text("Not encrypted — this server is on http://.")
                        .boardCaption(Palette.alert)
                }
            }

            // The server's answer, then this attempt's. Two slots, because
            // they say different things: `loadError` is about reaching the
            // server at all, `signInNote` about a browser session that closed
            // without finishing.
            if let error = app.loadError {
                Text(error).boardCaption(Palette.alert)
            }
            // Under the sentence that names both addresses, which is the
            // error above while an offer stands.
            if let offer = app.cleartextOffer {
                cleartextOfferButton(offer)
            }
            if let signInNote {
                Text(signInNote).boardCaption(Palette.inkSecondary)
            }

            primaryAction
            separator
            withoutStorytellerButton
        }
    }

    /// The way in for someone with no server: their own EPUB files, or an
    /// OPDS catalog, read on this device.
    ///
    /// A button of the form's own weight since 1.11.0, where it was a quiet
    /// link under the device code's: the form's first question is "do you
    /// have a Storyteller server", and "no" deserves as plain an answer as
    /// "yes". Enabled whatever the address field says; it has nothing to do
    /// with a server.
    @ViewBuilder
    private var withoutStorytellerButton: some View {
        if localLibrary != nil {
            VStack(spacing: Metrics.spacing8) {
                Button(action: useWithoutStoryteller) {
                    HStack(spacing: Metrics.spacing8) {
                        Image(systemName: "books.vertical")
                            .accessibilityHidden(true)
                        Text(CatalogCopy.withoutStoryteller)
                    }
                }
                .buttonStyle(BoardOutlinedButtonStyle())
                .accessibilityHint(withoutStorytellerHint)
                .accessibilityIdentifier("button.withoutStoryteller")

                Text(CatalogCopy.withoutStorytellerCaption)
                    .boardCaption()
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
            }
        }
    }

    private var withoutStorytellerHint: String {
        "Reads books on this \(LocalDevice.noun) without a server."
    }

    /// With nothing here yet, "Add your books"; otherwise the list. On the
    /// Mac both are the one window, which decides for itself.
    private func useWithoutStoryteller() {
        guard let localLibrary else { return }
        #if os(macOS)
        openWindow(id: "LocalBooks")
        #else
        localRoute?.useWithoutStoryteller(hasAnything: localLibrary.hasAnything)
        #endif
    }

    /// The only way to the plain-HTTP address a saved sign-in is filed under,
    /// when the stored `https` one gave no answer (`AppModel.cleartextOffer`).
    /// Its label names the address and what it costs, and nothing carrying a
    /// credential is sent there until it is pressed.
    private func cleartextOfferButton(_ offer: CleartextRescue) -> some View {
        Button {
            Task {
                connecting = true
                defer { connecting = false }
                await app.acceptCleartextOffer()
                // The address is stored by now, the bare form: the field shows
                // it, with its "Not encrypted" line, whether or not the saved
                // sign-in was accepted.
                address = app.serverAddress
            }
        } label: {
            Text(offer.buttonTitle)
        }
        // The same red-edged button a catalog's plain-HTTP sign-in is behind:
        // one look for "this sends a credential in the clear".
        .buttonStyle(BoardOutlinedButtonStyle(tone: .warning))
        .disabled(busy)
        .accessibilityIdentifier("button.useCleartextServer")
    }

    /// The one way in the design puts forward.
    ///
    /// Not a row among equals any more: the chooser asked "password or
    /// provider?", which is a fact about the reader's *server* and not about
    /// them, and the server's own page never has to ask it. So the browser is
    /// the button and the device code is a link.
    private var primaryAction: some View {
        VStack(spacing: Metrics.spacing8 + 2) {
            Button {
                Task { await startSignIn(then: .browser) }
            } label: {
                HStack(spacing: Metrics.spacing8) {
                    if busy { ProgressView().controlSize(.small).tint(.white) }
                    Text(busy ? "Connecting…" : "Continue in browser")
                    if !busy {
                        // The system's glyph, not a drawn one: the HTML
                        // reference strokes it by hand only because it has no
                        // symbol set.
                        Image(systemName: "arrow.up.right")
                            .font(BoardType.caption.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                }
            }
            .buttonStyle(BoardFilledButtonStyle(dimsWhenDisabled: false))
            .disabled(address.isEmpty || busy)

            // One line where two sentences used to name identity providers and
            // passwords. What the reader needs to know is where they are about
            // to be sent and that they are coming back.
            Text("Your library's own sign-in page opens, then you land back here.")
                .boardCaption()
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)

            deviceCodeLink
        }
    }

    /// A line, the word "or", and a line: what is above is for a reader with
    /// a server, and what is below for one without.
    private var separator: some View {
        HStack(spacing: 14) {
            Rectangle().fill(Palette.borderStrong).frame(height: 1)
            Text("or").boardCaption()
            Rectangle().fill(Palette.borderStrong).frame(height: 1)
        }
        .accessibilityHidden(true)
    }

    /// The television's way in, and the fallback when a browser cannot open.
    ///
    /// A link rather than a second button, and still a full-width 44pt target:
    /// demoting it in the hierarchy must not demote it as something to hit.
    private var deviceCodeLink: some View {
        BoardLink(title: "Use a device code") {
            Task { await startSignIn(then: .deviceCode) }
        }
        .disabled(address.isEmpty || busy)
    }

    /// Resolves the server, then goes wherever the tapped control said.
    ///
    /// Both ways in need this first: the address has to become a `serverURL`
    /// before either a browser session or a device grant can be started
    /// against it. The screen the reader used to land on in between is gone,
    /// so this is now the whole of it — connect, then straight on.
    private func startSignIn(then destination: Destination) async {
        connecting = true
        defer { connecting = false }
        signInNote = nil
        // A sign-in the reader started is the screen they asked for. The
        // books on this device are this window's root while signed out, and
        // left showing they would be put over the sign-in as the phase moves.
        localRoute?.showSignIn()
        if address.isEmpty { address = app.serverAddress }
        await app.connect(to: address)
        // A stored token may have signed us straight in.
        //
        // `app.serverAddress`, not the field: connect resolves a bare hostname
        // by probing, and re-normalising what was typed would throw that away
        // and start a grant against the port it just ruled out.
        guard app.phase != .ready, let url = serverURL else { return }
        // And only when the connect actually succeeded. `connect`'s early
        // returns leave the previous session in place, and `serverURL` falls
        // back to it — so typing a new address with a typo used to advance
        // showing the *old* server and open that one's token route.
        guard app.loadError == nil else { return }

        switch destination {
        case .browser:
            route = .browser(BrowserSignInModel(serverURL: url))
        case .deviceCode:
            let model = DeviceSignInModel(serverURL: url)
            route = .pairing(model)
            await model.begin()
        }
    }

    /// Which way in the reader asked for. Not `Route`: these are the two things
    /// a tap can mean, and neither can be entered without a resolved server.
    private enum Destination { case browser, deviceCode }
}

#endif
