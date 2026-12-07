import Foundation
import IssaCore
import Testing

@testable import IssaReader_iOS

/// "Welcome." or "Welcome back.": the one flag, and the install that
/// predates it.
@Suite("Whether a reader has signed in before")
struct SignInHistoryTests {
    private func defaults() -> (UserDefaults, String) { SharedFixtures.scratchDefaults() }

    @Test("a fresh install is welcomed; one that has signed in is welcomed back")
    func flag() {
        let (defaults, suite) = defaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        #expect(!SignInHistory.hasSignedInBefore(defaults))
        #expect(SignInGreeting(signedInBefore: SignInHistory.hasSignedInBefore(defaults)) == .first)

        SignInHistory.noteSignedIn(defaults)
        #expect(SignInHistory.hasSignedInBefore(defaults))
        #expect(SignInGreeting(signedInBefore: SignInHistory.hasSignedInBefore(defaults)) == .returning)
    }

    /// The build that added the flag meets installs that never wrote it. A
    /// remembered server is the sign that one of them has signed in.
    @Test("an install updating from an earlier build is welcomed back by its remembered server")
    func upgrade() {
        let (defaults, suite) = defaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        defaults.set("https://books.example.org", forKey: InstallMarker.lastServerKey)
        #expect(SignInHistory.hasSignedInBefore(defaults))
        // Settled once: the answer no longer depends on the address.
        defaults.removeObject(forKey: InstallMarker.lastServerKey)
        #expect(SignInHistory.hasSignedInBefore(defaults))
    }

    /// The address is stored as soon as a server answers, before anyone has
    /// signed in: typing one and backing out of the browser is not a return.
    @Test("an address typed on a fresh install, with no sign-in, is still a first visit")
    func addressWithoutSignIn() {
        let (defaults, suite) = defaults()
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        #expect(!SignInHistory.hasSignedInBefore(defaults), "asked as the form first appears")
        defaults.set("https://books.example.org", forKey: InstallMarker.lastServerKey)
        #expect(!SignInHistory.hasSignedInBefore(defaults))
    }

    @Test("the two greetings are the design's words")
    func copy() {
        #expect(SignInGreeting.first.title == "Welcome.")
        #expect(SignInGreeting.first.lead == "Connect to your Storyteller server for your library, sync and read-along.")
        #expect(SignInGreeting.returning.title == "Welcome back.")
        #expect(SignInGreeting.returning.lead == "Connect to your server and pick up exactly where the narrator left off.")
    }
}

@Suite("The Add a catalog form")
@MainActor
struct AddCatalogFormTests {
    private func probe(_ address: String, title: String? = "Maple Street Library", signIn: OPDSCatalog.SignInScheme? = nil) -> OPDSProbe {
        OPDSProbe(url: URL(string: address)!, title: title, signIn: signIn)
    }

    private func form(_ finding: AddCatalogForm.Finding, name: String = "Maple Street Library") -> AddCatalogForm {
        var form = AddCatalogForm()
        form.finding = finding
        form.name = name
        return form
    }

    // MARK: - Which button

    @Test("no sign-in: Add Catalog, with the line that nothing is downloaded yet")
    func openCatalog() {
        let form = form(.found(probe("https://books.example.org/opds")))
        #expect(form.action == .add)
        #expect(form.buttonTitle == "Add Catalog")
        #expect(form.caption == "Nothing is downloaded until you choose a book.")
        #expect(form.chip?.title == "Found “Maple Street Library”")
        #expect(form.chip?.detail == "No sign-in needed.")
        #expect(form.canSubmit)
        #expect(!form.isCleartext)
    }

    @Test("a sign-in over HTTPS: the ordinary filled button, and no warning")
    func signInOverHTTPS() {
        var form = form(.found(probe("https://books.example.org/opds", title: nil, signIn: .challenge)))
        #expect(form.action == .signIn)
        #expect(form.buttonTitle == "Sign in and Add Catalog")
        #expect(form.caption == "Nothing is downloaded until you choose a book.")
        #expect(form.chip?.title == "This catalog asks you to sign in.")
        #expect(form.chip?.detail == "Use the username and password for this catalog.")
        // Not until there is a username to send. A password is not insisted
        // on: some catalogs are signed in to with an address alone.
        #expect(!form.canSubmit)
        form.password = "maple-street"
        #expect(!form.canSubmit)
        form.username = "reader"
        #expect(form.canSubmit)
        form.password = ""
        #expect(form.canSubmit)
    }

    /// Board 3: never the ordinary button, and the button names the address.
    @Test("a sign-in over plain HTTP: the button names the address and says it is not encrypted")
    func signInOverHTTP() {
        var form = form(.found(probe("http://192.168.1.10:8080/opds", title: nil, signIn: .challenge)))
        form.username = "reader"
        form.password = "maple-street"
        #expect(form.isCleartext)
        #expect(form.action == .signInInTheClear(address: "http://192.168.1.10:8080"))
        #expect(form.buttonTitle == "Sign in over http://192.168.1.10:8080 (not encrypted)")
        #expect(form.caption
            == "Your password would cross this network as plain text. Nothing is sent until you press the button.")
        #expect(form.canSubmit)
    }

    @Test("an open catalog on plain HTTP is added by the ordinary button; only a sign-in is behind the red one")
    func openOverHTTP() {
        let form = form(.found(probe("http://192.168.1.10:8080/opds")))
        #expect(form.isCleartext)
        #expect(form.action == .add)
        #expect(form.buttonTitle == "Add Catalog")
    }

    @Test("a catalog whose sign-in is sent unasked is warned about over HTTP just the same")
    func basicHeaderOverHTTP() {
        let form = form(.found(probe("http://books.example.org/opds", signIn: .basicHeader)))
        #expect(form.action == .signInInTheClear(address: "http://books.example.org"))
    }

    // MARK: - When it can be pressed

    @Test("nothing can be pressed until a catalog has answered")
    func notBeforeAnAnswer() {
        for finding in [AddCatalogForm.Finding.nothing, .checking, .failed(.unreachable)] {
            let form = form(finding)
            #expect(!form.canSubmit, "\(finding)")
            #expect(form.chip == nil)
            #expect(form.probe == nil)
            #expect(form.action == .add)
        }
    }

    @Test("a catalog needs a name, is not added twice, and not while it is being added")
    func otherRefusals() {
        let found = AddCatalogForm.Finding.found(probe("https://books.example.org/opds"))
        #expect(!form(found, name: "   ").canSubmit)

        var listed = form(found)
        listed.isListed = true
        #expect(!listed.canSubmit)
        #expect(listed.problem == "This catalog is already on your list.")

        var busy = form(found)
        busy.isBusy = true
        #expect(!busy.canSubmit)
    }

    // MARK: - What it says

    @Test("each way an address can fail has a line of its own")
    func failures() {
        let lines = [OPDSError.unreachable, .notACatalog, .unsupportedSignIn, .signInRequired, .server(status: 503), .tooLarge]
            .map { form(.failed($0)).problem ?? "" }
        #expect(lines[0].hasPrefix("Couldn't reach this address."))
        #expect(lines[1] == "Something answered at this address, but it isn't an OPDS catalog.")
        #expect(lines[2] == "This catalog uses a kind of sign-in Issa Reader doesn't support.")
        #expect(lines[3] == "That username or password wasn't accepted.")
        #expect(lines[4].contains("503"))
        #expect(Set(lines).count == lines.count, "two failures share a line")
        #expect(lines.allSatisfy { !$0.isEmpty })
        #expect(form(.nothing).problem == nil)
    }

    @Test("what pressing the button came to is said in place of what was found")
    func submitFailure() {
        var form = form(.found(probe("https://books.example.org/opds", signIn: .challenge)))
        form.submitFailure = CatalogCopy.failure(.signInRequired)
        #expect(form.problem == "That username or password wasn't accepted.")
    }

    @Test("the name is the catalog's own title, or its host when it gave none")
    func suggestedName() {
        #expect(AddCatalogForm.suggestedName(for: probe("https://books.example.org/opds")) == "Maple Street Library")
        #expect(AddCatalogForm.suggestedName(for: probe("https://books.example.org/opds", title: nil)) == "books.example.org")
        #expect(AddCatalogForm.suggestedName(for: probe("http://192.168.1.10:8080/opds", title: "")) == "192.168.1.10")
        let long = AddCatalogForm.suggestedName(for: probe("https://a.example.org", title: String(repeating: "x", count: 500)))
        #expect(long.count == CatalogCopy.nameLimit)
        #expect(form(.found(probe("https://books.example.org/opds", title: nil))).chip?.title == "Found “books.example.org”")
    }

    /// The reader typed one host and a redirect put the question to another:
    /// they are told whose password is being asked for.
    @Test("a sign-in asked for by another host than the one typed names that host")
    func handedOn() {
        let elsewhere = probe("https://login.example.net/opds", title: nil, signIn: .challenge)
        #expect(AddCatalogForm.handedOn(typed: "books.example.org/opds", found: elsewhere) == "login.example.net")
        var form = form(.found(elsewhere))
        form.handedOnTo = "login.example.net"
        #expect(form.chip?.detail == "Use the username and password for login.example.net.")

        let same = probe("https://books.example.org/catalog/", title: nil, signIn: .challenge)
        #expect(AddCatalogForm.handedOn(typed: "books.example.org/opds", found: same) == nil)
        #expect(AddCatalogForm.handedOn(typed: "http://BOOKS.example.org", found: same) == nil)
        // An open catalog asks for nothing, wherever it landed.
        #expect(AddCatalogForm.handedOn(typed: "books.example.org", found: probe("https://cdn.example.net/opds")) == nil)
    }
}

@Suite("A catalog book's control")
struct CatalogEntryControlTests {
    private let epub = OPDSAcquisitionLink(
        url: URL(string: "https://books.example.org/a.epub")!, type: "application/epub+zip",
        rel: OPDSAcquisitionLink.openAccess, size: 189_231)
    private let pdf = OPDSAcquisitionLink(
        url: URL(string: "https://books.example.org/a.pdf")!, type: "application/pdf",
        rel: OPDSAcquisitionLink.openAccess)

    private func entry(_ links: [OPDSAcquisitionLink]) -> OPDSEntry {
        OPDSEntry(id: "a", title: "A", content: .publication(links))
    }

    private func download(_ stage: CatalogDownload.Stage) -> CatalogDownload {
        CatalogDownload(title: "A", stage: stage)
    }

    @Test("an EPUB can be downloaded; anything else is not supported")
    func atRest() {
        #expect(CatalogEntryControl.decide(entry: entry([pdf, epub]), onDevice: nil, download: nil) == .download(size: 189_231))
        #expect(CatalogEntryControl.decide(entry: entry([pdf]), onDevice: nil, download: nil) == .notSupported)
        #expect(CatalogEntryControl.decide(entry: entry([]), onDevice: nil, download: nil) == .notSupported)
    }

    @Test("a download shows its ring, then that it is being added, or why it failed")
    func underWay() {
        let book = entry([epub])
        #expect(CatalogEntryControl.decide(entry: book, onDevice: nil, download: download(.downloading(nil))) == .downloading(fraction: nil))
        #expect(CatalogEntryControl.decide(entry: book, onDevice: nil, download: download(.downloading(0.42))) == .downloading(fraction: 0.42))
        #expect(CatalogEntryControl.decide(entry: book, onDevice: nil, download: download(.adding)) == .adding)
        #expect(CatalogEntryControl.decide(entry: book, onDevice: nil, download: download(.failed("Couldn't download"))) == .failed("Couldn't download"))
    }

    @Test("a book on this device says so, whatever else is true of it")
    func onDevice() {
        #expect(CatalogEntryControl.decide(entry: entry([epub]), onDevice: "u-1", download: nil) == .onDevice(bookUUID: "u-1"))
        #expect(CatalogEntryControl.decide(entry: entry([pdf]), onDevice: "u-1", download: nil) == .onDevice(bookUUID: "u-1"))
        #expect(CatalogEntryControl.decide(entry: entry([epub]), onDevice: "u-1", download: download(.failed("x"))) == .onDevice(bookUUID: "u-1"))
    }

    @Test("a failed download can be started again; one under way cannot")
    func activity() {
        #expect(download(.downloading(0.1)).isActive)
        #expect(download(.adding).isActive)
        #expect(!download(.failed("x")).isActive)
    }
}

@Suite("Stringing a catalog's pages into a list")
struct CatalogPagingTests {
    private func entries(_ ids: [String], group: String? = nil) -> [OPDSEntry] {
        ids.map { OPDSEntry(id: $0, title: $0, content: .publication([]), group: group) }
    }

    @Test("the next page is asked for as the reader nears the end, once")
    func loadMore() {
        #expect(CatalogPaging.shouldLoadMore(appearing: 14, count: 20, hasNext: true, isLoading: false))
        #expect(CatalogPaging.shouldLoadMore(appearing: 19, count: 20, hasNext: true, isLoading: false))
        #expect(!CatalogPaging.shouldLoadMore(appearing: 5, count: 20, hasNext: true, isLoading: false))
        #expect(!CatalogPaging.shouldLoadMore(appearing: 19, count: 20, hasNext: false, isLoading: false))
        #expect(!CatalogPaging.shouldLoadMore(appearing: 19, count: 20, hasNext: true, isLoading: true))
        #expect(!CatalogPaging.shouldLoadMore(
            appearing: CatalogPaging.maximumEntries - 1, count: CatalogPaging.maximumEntries, hasNext: true, isLoading: false))
    }

    @Test("pages that overlap do not list a book twice")
    func overlap() {
        let listed = entries(["a", "b", "c"])
        let merged = CatalogPaging.appending(entries(["c", "d", "d", "e"]), to: listed)
        #expect(merged.map(\.id) == ["a", "b", "c", "d", "e"])
        #expect(CatalogPaging.appending(entries(["a", "a"]), to: []).map(\.id) == ["a"])
    }

    @Test("a next link that leads back to a page already read ends the list")
    func loops() {
        let first = URL(string: "https://books.example.org/opds?page=1")!
        let second = URL(string: "https://books.example.org/opds?page=2")!
        #expect(CatalogPaging.next(second, visited: [first]) == second)
        #expect(CatalogPaging.next(first, visited: [first, second]) == nil)
        #expect(CatalogPaging.next(nil, visited: [first]) == nil)
    }

    @MainActor
    @Test("an empty page reached by a search found nothing; any other has nothing in it yet")
    func emptyPage() {
        #expect(CatalogCopy.empty(searched: true) == "No results")
        #expect(CatalogCopy.empty(searched: false) == "Nothing here yet")
    }

    @Test("entries fall under the headings a grouped page gave them, in order")
    func sections() {
        let all = entries(["a", "b"]) + entries(["c"], group: "Staff Picks") + entries(["d", "e"], group: "Browse")
        let sections = CatalogPaging.sections(all)
        #expect(sections.map(\.title) == [nil, "Staff Picks", "Browse"])
        #expect(sections.map { $0.entries.map(\.id) } == [["a", "b"], ["c"], ["d", "e"]])
        #expect(CatalogPaging.sections([]).isEmpty)
    }
}

@Suite("Names the app gives to what a catalog sends")
struct CatalogNamesTests {
    @Test("a downloaded book's file is named for its title, with nothing a path would read")
    func fileName() {
        #expect(CatalogCopy.fileName(for: "Dracula") == "Dracula.epub")
        #expect(CatalogCopy.fileName(for: "Frankenstein; or, The Modern Prometheus") == "Frankenstein; or, The Modern Prometheus.epub")
        #expect(CatalogCopy.fileName(for: "../../etc/passwd") == "etc passwd.epub")
        #expect(CatalogCopy.fileName(for: "a/b\\c:d*e?f\"g<h>i|j") == "a b c d e f g h i j.epub")
        #expect(CatalogCopy.fileName(for: "  \n\t ") == "Book.epub")
        #expect(CatalogCopy.fileName(for: "...hidden") == "hidden.epub")
        #expect(CatalogCopy.fileName(for: String(repeating: "long ", count: 100)).count <= 85)
        #expect(!CatalogCopy.fileName(for: "one\ntwo").contains("\n"))
    }

    @Test("a catalog's name is one tidy line, or its host when the reader left it empty")
    func catalogName() {
        let url = URL(string: "https://books.example.org/opds")!
        #expect(CatalogCopy.tidied(name: "  Evening\nReading  ", fallback: url) == "Evening Reading")
        #expect(CatalogCopy.tidied(name: "   ", fallback: url) == "books.example.org")
        #expect(CatalogCopy.tidied(name: String(repeating: "n", count: 300), fallback: url).count == CatalogCopy.nameLimit + 1)
    }
}

/// A downloaded book has no original in Files, and the list must never say it
/// has.
@Suite("What the list says about a book from a catalog")
@MainActor
struct CatalogBookCopyTests {
    private func book(_ title: String, fromCatalog: Bool) -> Book {
        var copy = LocalCopy(fileName: "\(title).epub", fingerprint: title, byteCount: 1, importedAt: Date())
        if fromCatalog {
            copy.catalog = LocalCopy.CatalogOrigin(catalogID: "c", entryID: title, catalogName: "Maple Street Library")
        }
        return Book.local(
            uuid: UUID().uuidString.lowercased(), metadata: LocalBookMetadata(title: title),
            narrationDuration: nil, copy: copy)
    }

    @Test("removing a book from Files says its original is kept; removing a downloaded one does not")
    func removalToast() {
        let fromFiles = LocalLibrary.PendingRemoval(books: [book("Dracula", fromCatalog: false)])
        #expect(fromFiles.originalsKept)
        #expect(fromFiles.message == "Removed Dracula. Original kept in Files.")
        #expect(fromFiles.spoken == "Removed Dracula. The original in Files is kept. Undo available.")

        let downloaded = LocalLibrary.PendingRemoval(books: [book("Dracula", fromCatalog: true)])
        #expect(!downloaded.originalsKept)
        #expect(downloaded.message == "Removed Dracula.")
        #expect(downloaded.spoken == "Removed Dracula. Undo available.")
    }

    /// Several at once, as the Mac removes them: one downloaded book among
    /// them and the promise cannot be made for the lot.
    @Test("a removal of several promises originals only when every one came from Files")
    func mixedRemoval() {
        let files = [book("Dracula", fromCatalog: false), book("Emma", fromCatalog: false)]
        #expect(LocalLibrary.PendingRemoval(books: files).message == "Removed 2 books. Originals kept in Files.")
        let mixed = files + [book("Alice", fromCatalog: true)]
        #expect(LocalLibrary.PendingRemoval(books: mixed).message == "Removed 3 books.")
        #expect(LocalLibrary.PendingRemoval(books: mixed).spoken == "Removed 3 books. Undo available.")
    }

    @Test("Book info names the catalog a downloaded book came from; a book from Files reads as it did")
    func bookInfo() {
        let downloaded = book("Dracula", fromCatalog: true).localCopy
        #expect(LocalBookInfoView.addedFrom(downloaded) == "Maple Street Library")
        #expect(LocalBookInfoView.keptLine(downloaded) == "A copy kept by Issa Reader, downloaded from Maple Street Library.")
        #expect(LocalBookInfoView.missingReason(downloaded, progress: 0.4)
            == LocalBooksCopy.restoredNotice(fromCatalog: "Maple Street Library"))

        let fromFiles = book("Dracula", fromCatalog: false).localCopy
        #expect(LocalBookInfoView.addedFrom(fromFiles) == "Files")
        #expect(LocalBookInfoView.keptLine(fromFiles)
            == "A copy kept by Issa Reader. The original in Files stays where it is.")
        #expect(LocalBookInfoView.missingReason(fromFiles, progress: nil)
            == "Your place and highlights came back from the backup, but the EPUB didn’t. Choose Dracula.epub again to keep reading.")
    }

    @Test("a downloaded book whose file did not come back from a backup points at its catalog")
    func restoredNotice() {
        let downloaded = book("Dracula", fromCatalog: true)
        #expect(LocalBookFacts.noticeText(.missing, for: downloaded)
            == "Download it again from Maple Street Library, or add its file from Files, to keep reading — your place and highlights are kept.")
        #expect(LocalBookFacts.noticeText(.missing, for: book("Dracula", fromCatalog: false))
            == "Add it again from Files to keep reading — your place and highlights are kept.")
    }

    @Test("the list's lines are the design's, with this device's name in them")
    func copy() {
        #expect(LocalBooksCopy.privacyLine
            == "Books are kept only on this \(LocalDevice.noun). Issa Reader contacts a catalog only to browse and download.")
        #expect(CatalogCopy.addBooksLead
            == "Books you add are kept on this \(LocalDevice.noun), along with your place and highlights.")
        #expect(CatalogCopy.addBooksFooter
            == "Issa Reader contacts a catalog only to browse and download. Your books stay on this \(LocalDevice.noun).")
        #expect(CatalogCopy.filesCardDetail
            == "From Files or iCloud Drive. They're copied here and read on this \(LocalDevice.noun) only.")
        #expect(CatalogCopy.withoutStoryteller == "Use Issa Reader without Storyteller")
        #expect(CatalogCopy.withoutStorytellerCaption == "Read your own EPUB files, or browse an OPDS catalog.")
        #expect(CatalogCopy.notEncrypted == "Not encrypted — this catalog is on http://.")
        #expect(CatalogCopy.nameHelper == "Shown in your list. Filled in from the catalog; change it if you like.")
        #expect(CatalogCopy.addressHelper == "The OPDS address from your library or book server.")
        #expect(CatalogCopy.catalogCardDetail == "Browse and download books from an online catalog.")
    }
}
