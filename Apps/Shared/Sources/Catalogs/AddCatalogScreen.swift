#if !os(tvOS)
import IssaCore
import IssaUI
import Observation
import SwiftUI

/// What the "Add a catalog" screen is doing: looking the typed address up,
/// and, when the button is pressed, signing in and saving.
///
/// The screen's every word and every enabled state is `AddCatalogForm`'s to
/// decide; this moves the form along. The order it keeps is the screen's one
/// promise: a look-up sends the question and nothing else, and a username and
/// password leave the device only from `submit`, which only the button calls.
@Observable
@MainActor
final class AddCatalogModel {
    var address = ""
    private(set) var form = AddCatalogForm()
    /// Whether the reader has typed a name of their own, which a look-up then
    /// leaves alone.
    @ObservationIgnored private var nameIsTheirs = false
    /// The origin the username and password fields were last shown for:
    /// what the reader typed in them was typed for that catalog, and for no
    /// other the address is edited to.
    @ObservationIgnored private var signInOrigin: OPDSOrigin?

    @ObservationIgnored private let catalogs: CatalogLibrary
    /// How long the reader has to stop typing for before the address is
    /// looked up.
    @ObservationIgnored var pause: Duration = .milliseconds(600)

    init(catalogs: CatalogLibrary) {
        self.catalogs = catalogs
    }

    var name: String {
        get { form.name }
        set {
            form.name = newValue
            nameIsTheirs = true
        }
    }

    var username: String {
        get { form.username }
        set {
            form.username = newValue
            form.submitFailure = nil
        }
    }

    var password: String {
        get { form.password }
        set {
            form.password = newValue
            form.submitFailure = nil
        }
    }

    /// Whether the address would be spoken to in the clear: found on plain
    /// HTTP, or typed with `http://` and not looked up yet.
    var isCleartext: Bool {
        form.probe != nil ? form.isCleartext : OPDSAddress.isExplicitCleartext(address)
    }

    /// The address changed: what was found for the old one no longer stands,
    /// at once, and the new one is looked up when the typing pauses.
    ///
    /// Run as the screen's task for the address, so a later keystroke cancels
    /// the look-up an earlier one started.
    func look() async {
        let typed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        form.finding = .nothing
        form.isListed = false
        form.handedOnTo = nil
        form.submitFailure = nil
        guard !typed.isEmpty else { return }
        try? await Task.sleep(for: pause)
        guard !Task.isCancelled else { return }
        form.finding = .checking
        do throws(OPDSError) {
            let probe = try await catalogs.probe(typed)
            guard !Task.isCancelled else { return }
            // Emptied before the fields are shown again: a password typed for
            // one catalog must not be sent to another the address now names.
            // The same catalog, looked up again, keeps them.
            let origin = OPDSOrigin(probe.url)
            if origin != signInOrigin {
                form.username = ""
                form.password = ""
            }
            if probe.signIn != nil { signInOrigin = origin }
            form.finding = .found(probe)
            form.isListed = catalogs.isListed(probe.url)
            form.handedOnTo = AddCatalogForm.handedOn(typed: typed, found: probe)
            if !nameIsTheirs { form.name = AddCatalogForm.suggestedName(for: probe) }
        } catch {
            guard !Task.isCancelled, error != .cancelled else { return }
            form.finding = .failed(error)
        }
    }

    /// The button was pressed.
    ///
    /// For a catalog that asks for a sign-in, this is the first moment the
    /// username and password go anywhere: they are tried against the catalog,
    /// and it is saved only if they work.
    ///
    /// - Returns: the catalog added, or nil with `form.problem` saying why not.
    func submit() async -> OPDSCatalog? {
        guard form.canSubmit, let probe = form.probe else { return nil }
        // Asked again now, not only when the address was looked up: a second
        // press while the screen is leaving would list the catalog twice.
        guard !catalogs.isListed(probe.url) else { return nil }
        form.isBusy = true
        defer { form.isBusy = false }
        form.submitFailure = nil
        var name = form.name
        var credentials: (username: String, password: String)?
        if probe.signIn != nil {
            do throws(OPDSError) {
                let first = try await catalogs.verify(probe, username: form.username, password: form.password)
                // Behind a sign-in the catalog could not say its name until
                // now; the reader's own, if they typed one, still wins.
                if !nameIsTheirs, !first.title.isEmpty { name = first.title }
                credentials = (form.username, form.password)
            } catch {
                form.submitFailure = CatalogCopy.failure(error)
                return nil
            }
        }
        guard let catalog = catalogs.add(name: name, found: probe, credentials: credentials) else {
            form.submitFailure = CatalogCopy.couldNotSave
            return nil
        }
        return catalog
    }
}

/// "Add a catalog": an address, what was found there, a name, and one button.
///
/// Pushed on the phone and the iPad; a sheet on the Mac.
struct AddCatalogScreen: View {
    @Environment(LocalLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var model: AddCatalogModel?

    var body: some View {
        ScrollView {
            if let model {
                content(model)
                    .frame(maxWidth: 460)
                    .padding(.horizontal, Metrics.spacing32)
                    .padding(.vertical, Metrics.spacing24)
                    .frame(maxWidth: .infinity)
            }
        }
        .background(Palette.paper.ignoresSafeArea())
        .navigationTitle(CatalogCopy.addCatalogTitle)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #else
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
        }
        #endif
        .task {
            if model == nil { model = AddCatalogModel(catalogs: library.catalogs) }
        }
        .task(id: model?.address) { await model?.look() }
        .accessibilityIdentifier("screen.addCatalog")
    }

    @ViewBuilder
    private func content(_ model: AddCatalogModel) -> some View {
        @Bindable var model = model
        let form = model.form
        VStack(alignment: .leading, spacing: Metrics.spacing24) {
            VStack(alignment: .leading, spacing: Metrics.spacing8) {
                Text(CatalogCopy.addressLabel).boardLabel()
                TextField(
                    CatalogCopy.addressLabel, text: $model.address,
                    prompt: Text(verbatim: CatalogCopy.addressExample).foregroundStyle(Palette.inkCaption.color))
                    .labelsHidden()
                    .accessibilityIdentifier("field.catalogAddress")
                    .boardField()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .submitLabel(.next)
                    #endif
                Text(CatalogCopy.addressHelper).boardCaption()
                if model.isCleartext {
                    Text(CatalogCopy.notEncrypted)
                        .boardCaption(Palette.alert)
                        .accessibilityIdentifier("addCatalog.notEncrypted")
                }
                if form.finding == .checking {
                    HStack(spacing: Metrics.spacing8) {
                        ProgressView().controlSize(.small)
                        Text(CatalogCopy.checking).boardCaption()
                    }
                }
            }

            if let chip = form.chip {
                foundChip(title: chip.title, detail: chip.detail)
            }

            if form.needsSignIn {
                field(CatalogCopy.usernameLabel, text: $model.username, identifier: "field.catalogUsername")
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.username)
                    #endif
                VStack(alignment: .leading, spacing: Metrics.spacing8) {
                    Text(CatalogCopy.passwordLabel).boardLabel()
                    SecureField(CatalogCopy.passwordLabel, text: $model.password)
                        .labelsHidden()
                        .accessibilityIdentifier("field.catalogPassword")
                        .boardField()
                        #if os(iOS)
                        .textContentType(.password)
                        #endif
                }
            }

            if form.probe != nil {
                VStack(alignment: .leading, spacing: Metrics.spacing8) {
                    field(CatalogCopy.nameLabel, text: $model.name, identifier: "field.catalogName")
                    Text(CatalogCopy.nameHelper).boardCaption()
                }
            }

            if let problem = form.problem {
                Text(problem)
                    .boardCaption(Palette.alert)
                    .accessibilityIdentifier("addCatalog.problem")
            }

            if form.probe != nil {
                VStack(spacing: Metrics.spacing8 + 2) {
                    submitButton(model)
                    Text(form.caption)
                        .boardCaption()
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity)
                }
                // The design's four points more above the button.
                .padding(.top, 4)
            }
        }
    }

    private func field(_ label: String, text: Binding<String>, identifier: String) -> some View {
        VStack(alignment: .leading, spacing: Metrics.spacing8) {
            Text(label).boardLabel()
            TextField(label, text: text)
                .labelsHidden()
                .accessibilityIdentifier(identifier)
                .boardField()
        }
    }

    /// The chip that says the address answered: a tick on a green badge, what
    /// was found, and whether it wants a sign-in.
    private func foundChip(title: String, detail: String) -> some View {
        HStack(spacing: Metrics.spacing12) {
            Image(systemName: "checkmark")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Palette.foundMark.color)
                .frame(width: 32, height: 32)
                .background(Palette.foundBadge.color, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(BoardType.detailEmphasis)
                    .foregroundStyle(Palette.ink)
                Text(detail)
                    .font(BoardType.caption)
                    .foregroundStyle(Palette.inkSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, Metrics.spacing12)
        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Palette.border, lineWidth: 1))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("addCatalog.found")
    }

    /// The one button, in whichever of its three forms the form calls for.
    /// The plain-HTTP sign-in is never the filled one: it is red-edged, and
    /// its label names the address the password would go to.
    @ViewBuilder
    private func submitButton(_ model: AddCatalogModel) -> some View {
        let form = model.form
        let button = Button {
            Task {
                if await model.submit() != nil { dismiss() }
            }
        } label: {
            HStack(spacing: Metrics.spacing8) {
                if form.isBusy { ProgressView().controlSize(.small) }
                Text(form.buttonTitle)
            }
        }
        .disabled(!form.canSubmit)
        .accessibilityIdentifier("button.addCatalog")
        if case .signInInTheClear = form.action {
            button.buttonStyle(BoardOutlinedButtonStyle(tone: .warning))
        } else {
            button.buttonStyle(BoardFilledButtonStyle())
        }
    }
}
#endif
