import IssaCore
import IssaWatchCore
import SwiftUI

/// Signing in with a code: the last resort, for a Watch with no iPhone to
/// follow.
///
/// The library's address comes from the iPhone when it has ever known one.
/// A Watch that has never been told one asks for it, in the one text field
/// this app has. It never asks for a password: approval happens in the
/// library's own sign-in page, on another device.
struct CodeSignInView: View {
    @Environment(WatchAppModel.self) private var model
    @State private var code: DeviceCodeModel?
    @State private var isShowing = false

    var body: some View {
        Group {
            if let code {
                DeviceCodeScreen(code: code) { token in
                    model.codeGranted(server: code.serverURL, token: token)
                } startOver: {
                    code.cancel()
                    self.code = nil
                }
            } else {
                AddressEntryView { server in
                    Task { await begin(with: server) }
                }
            }
        }
        .navigationTitle("Sign in")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            isShowing = true
            guard code == nil, let known = model.codeServer else { return }
            await begin(with: known)
        }
        .onDisappear {
            // Covered, by Now Playing say, the screen is still in the stack,
            // and the code stays good under it: the wearer comes back to it.
            // Only a screen that has gone stops asking.
            guard !model.path.contains(.code) else { return }
            isShowing = false
            code?.cancel()
        }
    }

    /// Asks the library for a code and starts waiting for its approval.
    private func begin(with server: URL) async {
        let code = model.codeModel(for: server)
        self.code = code
        await code.begin()
        // The screen went while the library was answering: nobody is left
        // to read the code, so nobody should go on asking after it.
        if !isShowing { code.cancel() }
    }
}

/// The one field: the library's address.
private struct AddressEntryView: View {
    @Environment(WatchAppModel.self) private var model
    let found: (URL) -> Void
    @State private var address = ""
    @State private var isLooking = false
    @State private var problem: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                Text("Enter your library's address.")
                    .font(.footnote)
                    .foregroundStyle(WatchColors.secondaryText.color)
                    .fixedSize(horizontal: false, vertical: true)
                TextField("Library address", text: $address)
                    .textContentType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("watch.code.address")
                if let problem {
                    Text(problem)
                        .font(.footnote)
                        .foregroundStyle(WatchColors.destructiveText.color)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("watch.code.problem")
                }
                Button(isLooking ? "Looking…" : "Continue") {
                    Task { await look() }
                }
                .buttonStyle(WatchPrimaryButtonStyle())
                .disabled(isLooking || address.trimmingCharacters(in: .whitespaces).isEmpty)
                .padding(.top, 4)
                .accessibilityIdentifier("watch.code.continue")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, WatchMetrics.edgePadding)
        }
        .background(WatchColors.screen.color)
    }

    private func look() async {
        isLooking = true
        problem = nil
        defer { isLooking = false }
        if let url = await model.resolveServer(address) {
            found(url)
        } else {
            problem = "No library answered at that address."
        }
    }
}

/// The code, the page to enter it on, and how long it lasts.
private struct DeviceCodeScreen: View {
    let code: DeviceCodeModel
    let granted: (String) -> Void
    let startOver: () -> Void
    @State private var showsQR = false
    #if ISSA_UITEST_FIXTURE
    /// The fixture's QR code is opened once, as a wearer would: not again
    /// each time the screen comes back from under another.
    @State private var hasOpenedQRForFixture = false
    #endif

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                switch code.stage {
                case .starting:
                    ProgressView()
                        .tint(WatchColors.accent.color)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 20)
                case let .awaitingApproval(authorization):
                    approval(authorization)
                case .granted:
                    ProgressView("Signing in…")
                        .tint(WatchColors.accent.color)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 20)
                case let .failed(reason):
                    failure(reason)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, WatchMetrics.edgePadding)
        }
        .background(WatchColors.screen.color)
        .onChange(of: code.stage, initial: true) { _, stage in
            if case let .granted(token) = stage { granted(token) }
        }
        .sheet(isPresented: $showsQR) {
            if case let .awaitingApproval(authorization) = code.stage {
                QRCodeScreen(payload: authorization.approvalPayload)
                    .watchCoverShown("code.qr.sheet")
            }
        }
        // Closed when the app goes to what is playing; the code under it
        // stays good, and "Show QR code" opens it again.
        .watchCover("code.qr", isPresented: $showsQR)
        #if ISSA_UITEST_FIXTURE
        .task {
            guard WatchUITestFixture.opensQRCode, !hasOpenedQRForFixture else { return }
            hasOpenedQRForFixture = true
            showsQR = true
        }
        #endif
    }

    @ViewBuilder
    private func approval(_ authorization: DeviceAuthorization) -> some View {
        Text("On any phone or computer, open your library's sign-in page and enter")
            .font(.footnote)
            .foregroundStyle(WatchColors.secondaryText.color)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("watch.code.instruction")
        // The server's own code, as the page that asks for it writes it.
        Text(authorization.userCode)
            .font(.system(.title2, design: .monospaced).weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 2)
            .accessibilityLabel(WatchText.spokenCode(authorization.userCode))
            .accessibilityIdentifier("watch.code.code")
        Text(code.isRenewing ? "Getting a new code…" : WatchText.codeLifetime(seconds: authorization.expiresIn))
            .font(.footnote)
            .foregroundStyle(WatchColors.secondaryText.color)
            .frame(maxWidth: .infinity, alignment: .center)
            .accessibilityIdentifier("watch.code.lifetime")
        // The page to open, printed: "your library's sign-in page" is not an
        // address anyone can type.
        Text(WatchText.host(authorization.verificationURI))
            .font(.footnote.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .center)
            .multilineTextAlignment(.center)
            .accessibilityLabel("Sign-in page: \(WatchText.host(authorization.verificationURI))")
            .accessibilityIdentifier("watch.code.page")
        Button("Show QR code") { showsQR = true }
            .buttonStyle(WatchSecondaryButtonStyle())
            .padding(.top, 6)
            .accessibilityIdentifier("watch.code.showQR")
    }

    @ViewBuilder
    private func failure(_ reason: String) -> some View {
        Text("Couldn't sign in")
            .font(.headline)
            .accessibilityAddTraits(.isHeader)
        Text(reason)
            .font(.footnote)
            .foregroundStyle(WatchColors.secondaryText.color)
            .fixedSize(horizontal: false, vertical: true)
        Button("Try again") { Task { await code.begin() } }
            .buttonStyle(WatchPrimaryButtonStyle())
            .padding(.top, 6)
        Button("Change address", action: startOver)
            .buttonStyle(WatchLinkButtonStyle())
    }
}

/// The same approval as a QR code, for a phone's camera.
struct QRCodeScreen: View {
    /// What the code carries: the address that opens the approval.
    let payload: String

    var body: some View {
        NavigationStack {
            // Not a scrolling screen: a code that is half off the screen is
            // a code no camera reads. The caption takes what it needs and
            // the code is as large as what is left allows, whole.
            VStack(spacing: 4) {
                Text("Scan with your iPhone's camera")
                    .font(.footnote)
                    .foregroundStyle(WatchColors.secondaryText.color)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
                    .accessibilityIdentifier("watch.qr.caption")
                if let symbol = QRCode.encode(payload) {
                    QRCodeView(code: symbol)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel("QR code for the sign-in page")
                        .accessibilityIdentifier("watch.qr.code")
                } else {
                    Text("This address is too long for a QR code. Enter the code instead.")
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .frame(maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, WatchMetrics.edgePadding)
            .padding(.bottom, 4)
            // Down to the bottom edge: nothing else is drawn there, and on
            // the smallest Watch it is a fifth more code. The code is
            // narrower than the screen, so the screen's corners miss it.
            .ignoresSafeArea(.container, edges: .bottom)
            .background(WatchColors.screen.color)
            .navigationTitle("Sign in")
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// A QR symbol, drawn square, dark on white, inside the light border a
/// reader needs around it.
struct QRCodeView: View {
    let code: QRCode

    var body: some View {
        Canvas { context, size in
            let side = min(size.width, size.height)
            let count = CGFloat(code.size + QRCode.quietZone * 2)
            // Whole pixels a square where the screen allows, so the edges
            // between squares are sharp.
            let module = side / count
            context.fill(Path(CGRect(x: 0, y: 0, width: side, height: side)), with: .color(.white))
            var dark = Path()
            for y in 0 ..< code.size {
                for x in 0 ..< code.size where code.isDark(x: x, y: y) {
                    dark.addRect(CGRect(
                        x: (CGFloat(x + QRCode.quietZone) * module).rounded(.down),
                        y: (CGFloat(y + QRCode.quietZone) * module).rounded(.down),
                        width: module.rounded(.up), height: module.rounded(.up)))
                }
            }
            context.fill(dark, with: .color(.black))
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .accessibilityElement()
        .accessibilityAddTraits(.isImage)
    }
}
