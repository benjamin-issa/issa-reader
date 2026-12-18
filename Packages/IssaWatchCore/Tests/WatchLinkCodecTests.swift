import Foundation
import IssaCore
import Testing

@testable import IssaWatchCore

@Suite("The link's payloads, written and read back")
struct WatchLinkCodecTests {
    @Test("every payload comes back the same after crossing the link")
    func everyPayloadRoundTrips() throws {
        for (name, sample) in LinkSamples.all {
            let arrived = try crossed(sample.propertyList)
            #expect(same(try decoded(arrived, like: sample), sample), "\(name) changed on the way")
        }
        for sample in LinkSamples.bare {
            let arrived = try crossed(sample.propertyList)
            #expect(same(try decoded(arrived, like: sample), sample), "a bare \(type(of: sample)) changed on the way")
        }
    }

    @Test("every payload carries the link's version")
    func everyPayloadIsVersioned() {
        for (name, sample) in LinkSamples.all {
            #expect(sample.propertyList["v"] as? Int == WatchLink.version, "\(name) has no version")
        }
    }

    @Test("a message, a reply and a transfer each name themselves as the key table does")
    func typeNames() {
        let names = Dictionary(uniqueKeysWithValues: LinkSamples.all.map { ($0.name, $0.payload.propertyList["t"] as? String) })
        #expect(names["auth-request"] == "auth.request")
        #expect(names["handoff-play"] == "handoff.play")
        #expect(names["status-request"] == "status.request")
        #expect(names["auth-grant"] == "auth.grant")
        #expect(names["auth-none"] == "auth.none")
        #expect(names["bookmark-add"] == "bookmark.add")
        #expect(names["bookmark-add-owned"] == "bookmark.add")
        #expect(names["handoff-ready"] == "handoff.ready")
        #expect(names["command-remove"] == "command")
        #expect(names["command-sign-out"] == "command")
        // A context is not a message: it names nothing.
        #expect(names["phone-context"] == .some(nil))
        #expect(names["watch-context"] == .some(nil))
    }

    @Test("a context's sections sit under the keys the design names")
    func contextKeys() {
        #expect(Set(LinkSamples.phoneContext.propertyList.keys) == ["v", "auth", "settings", "desired", "writes"])
        #expect(Set(LinkSamples.watchContext.propertyList.keys) == ["v", "status", "settings", "lastListen", "writes"])
        let command = PhoneTransfer.remove(bookID: "book-dracula").propertyList
        #expect(command["op"] as? String == "remove")
        #expect(command["id"] as? String == "book-dracula")
        #expect(command["rev"] == nil, "a revision that was not given is not written")
        let numbered = PhoneTransfer.remove(bookID: "book-dracula", revision: 7).propertyList
        #expect(numbered["rev"] as? Int == 7)
        #expect(PhoneTransfer.signOut.propertyList["op"] as? String == "signOut")
    }

    /// The owner rides beside the annotation, as two keys an older iPhone
    /// does not know and passes over; a Watch that does not say writes
    /// neither.
    @Test("a bookmark's owner is two keys beside it, and is written only when there is one")
    func bookmarkOwnerKeys() throws {
        let owned = WatchTransfer.bookmarkAdd(LinkSamples.bookmark, owner: LinkSamples.bookmarkOwner).propertyList
        #expect(Set(owned.keys) == ["v", "t", "annotation", "server", "account"])
        #expect(owned["server"] as? String == LinkSamples.server)
        #expect(owned["account"] as? String == "account-1")
        let ownerless = WatchTransfer.bookmarkAdd(LinkSamples.bookmark).propertyList
        #expect(Set(ownerless.keys) == ["v", "t", "annotation"])
        #expect(ownerless["annotation"] as? Data == owned["annotation"] as? Data, "the bookmark itself is the same")
    }

    @Test("a bookmark with half an owner, or an empty one, is read with none, and is not refused")
    func halfAnOwner() throws {
        let owned = try crossed(
            WatchTransfer.bookmarkAdd(LinkSamples.bookmark, owner: LinkSamples.bookmarkOwner).propertyList)
        for missing in ["server", "account"] {
            var half = owned
            half[missing] = nil
            #expect(try WatchTransfer(propertyList: half) == .bookmarkAdd(LinkSamples.bookmark, owner: nil))
            half[missing] = ""
            #expect(try WatchTransfer(propertyList: half) == .bookmarkAdd(LinkSamples.bookmark, owner: nil))
            half[missing] = 7
            #expect(try WatchTransfer(propertyList: half) == .bookmarkAdd(LinkSamples.bookmark, owner: nil))
        }
    }

    @Test("an owner's library is read in the form the Watch files it under")
    func ownerServerIsCanonical() throws {
        var owned = try crossed(
            WatchTransfer.bookmarkAdd(LinkSamples.bookmark, owner: LinkSamples.bookmarkOwner).propertyList)
        owned["server"] = "HTTPS://Library.Example.com:443/"
        guard case let .bookmarkAdd(_, owner) = try WatchTransfer(propertyList: owned) else {
            Issue.record("not a bookmark")
            return
        }
        #expect(owner == LinkSamples.bookmarkOwner)
        #expect(owner?.server == LinkSamples.server)
    }

    /// A later version adds keys. This one reads what it knows, at every
    /// depth, and is not put off by the rest.
    @Test("keys this version does not know are ignored, at every depth")
    func unknownKeysAreIgnored() throws {
        for (name, sample) in LinkSamples.all {
            let padded = try #require(Self.padded(try crossed(sample.propertyList)) as? [String: Any])
            #expect(same(try decoded(padded, like: sample), sample), "\(name) was thrown by a key it did not know")
        }
    }

    /// The same property list with a stranger in every dictionary.
    static func padded(_ value: Any) -> Any {
        if let dictionary = value as? [String: Any] {
            var padded = dictionary.mapValues(Self.padded)
            padded["x-added-later"] = ["nested": [1, 2, 3], "word": "new"] as [String: Any]
            return padded
        }
        if let array = value as? [Any] { return array.map(Self.padded) }
        return value
    }

    @Test("a payload from a newer version is refused, not misread")
    func newerVersionsAreRefused() throws {
        for (name, sample) in LinkSamples.all {
            var newer = sample.propertyList
            newer["v"] = WatchLink.version + 1
            #expect(throws: WatchLinkError.newerVersion(WatchLink.version + 1), "\(name) read a newer version") {
                _ = try decoded(newer, like: sample)
            }
        }
    }

    @Test("a payload with no version, or none that could be one, is malformed")
    func missingVersions() {
        for bad: Any? in [nil, "1", 0, -1, 1.5, true] {
            var plist = WatchRequest.authRequest.propertyList
            plist["v"] = bad
            #expect(throws: WatchLinkError.malformed("v")) { _ = try WatchRequest(propertyList: plist) }
        }
    }

    @Test("a message of a kind this version does not know is refused by name")
    func unknownTypes() {
        let stranger: [String: Any] = ["v": 1, "t": "library.refresh"]
        #expect(throws: WatchLinkError.unknownType("library.refresh")) { _ = try WatchRequest(propertyList: stranger) }
        #expect(throws: WatchLinkError.unknownType("library.refresh")) { _ = try PhoneRequest(propertyList: stranger) }
        #expect(throws: WatchLinkError.unknownType("library.refresh")) { _ = try WatchTransfer(propertyList: stranger) }
        #expect(throws: WatchLinkError.unknownType("library.refresh")) { _ = try AuthReply(propertyList: stranger) }
        let command: [String: Any] = ["v": 1, "t": "command", "op": "erase"]
        #expect(throws: WatchLinkError.unknownType("command erase")) { _ = try PhoneTransfer(propertyList: command) }
    }

    @Test("a Remove whose revision cannot be read is still a Remove, with no revision")
    func anUnreadableRevision() throws {
        for revision in ["seven", 7.5, true, Data()] as [Any] {
            let command: [String: Any] = ["v": 1, "t": "command", "op": "remove", "id": "book-dracula", "rev": revision]
            #expect(try PhoneTransfer(propertyList: try crossed(command)) == .remove(bookID: "book-dracula"))
        }
        let numbered: [String: Any] = ["v": 1, "t": "command", "op": "remove", "id": "book-dracula", "rev": 7]
        #expect(try PhoneTransfer(propertyList: try crossed(numbered)) == .remove(bookID: "book-dracula", revision: 7))
    }

    @Test("what a payload cannot do without is named when it is missing")
    func requiredKeys() {
        #expect(throws: WatchLinkError.malformed("auth")) { _ = try PhoneContext(propertyList: ["v": 1]) }
        #expect(throws: WatchLinkError.malformed("status")) { _ = try WatchContext(propertyList: ["v": 1]) }
        #expect(throws: WatchLinkError.malformed("id")) {
            _ = try PhoneTransfer(propertyList: ["v": 1, "t": "command", "op": "remove"])
        }
        #expect(throws: WatchLinkError.malformed("token")) {
            _ = try AuthReply(propertyList: ["v": 1, "t": "auth.grant", "server": LinkSamples.server])
        }
        #expect(throws: WatchLinkError.malformed("token")) {
            _ = try AuthReply(propertyList: ["v": 1, "t": "auth.grant", "server": LinkSamples.server, "token": ""])
        }
        #expect(throws: WatchLinkError.malformed("bookID")) {
            _ = try WatchRequest(propertyList: ["v": 1, "t": "handoff.play", "bookTime": 1.0, "timestamp": 2.0])
        }
        #expect(throws: WatchLinkError.malformed("annotation")) {
            _ = try WatchTransfer(propertyList: ["v": 1, "t": "bookmark.add", "annotation": Data("not json".utf8)])
        }
    }

    /// One unreadable row costs that row. The iPhone's page still shows the
    /// rest of what is on the Watch.
    @Test("a book the page cannot read is left out, and the others stay")
    func oneBadBookDoesNotTakeTheList() throws {
        var plist = try crossed(LinkSamples.watchContext.propertyList)
        var status = try #require(plist["status"] as? [String: Any])
        var books = try #require(status["books"] as? [[String: Any]])
        books[1]["state"] = 7
        books.append(["title": "no identifier"])
        status["books"] = books
        plist["status"] = status
        let context = try WatchContext(propertyList: plist)
        #expect(context.status.books.map(\.id) == ["book-time-machine", "book-alice"])
    }

    @Test("a state from a later version reaches this one as itself")
    func unknownBookStatesSurvive() throws {
        let later = WatchBookStatus(
            id: "book-dracula", title: "Dracula", bytes: 1, state: .init(rawValue: "verifying"), fraction: 0.5)
        let reply = StatusReply(status: WatchStatus(signedIn: true, books: [later]))
        let back = try StatusReply(propertyList: try crossed(reply.propertyList))
        #expect(back.status.books.first?.state.rawValue == "verifying")
    }

    /// Sizes cross the link at their full width whatever the device: the
    /// Watch that reads them may count in 32 bits.
    @Test("a size past 4 GB crosses the link whole")
    func sizesAreSixtyFourBit() throws {
        let status = WatchStatus(
            signedIn: true,
            books: [WatchBookStatus(id: "b", title: "t", bytes: 5_000_000_000, state: .onWatch, fraction: 1)],
            usedBytes: 5_000_000_000, freeBytes: 27_000_000_000)
        let back = try StatusReply(propertyList: try crossed(StatusReply(status: status).propertyList))
        #expect(back.status == status)
    }

    @Test("a number that is not one never becomes a place or a share")
    func nonFiniteNumbers() {
        #expect(Handoff(bookID: "b", bookTime: .nan, timestamp: 0).bookTime == 0)
        #expect(Handoff(bookID: "b", bookTime: -5, timestamp: 0).bookTime == 0)
        #expect(LastListen(bookID: "b", bookTime: .infinity, timestamp: 0).bookTime == 0)
        #expect(WatchBookStatus(id: "b", title: "", bytes: 0, state: .downloading, fraction: .nan).fraction == 0)
        #expect(WatchBookStatus(id: "b", title: "", bytes: 0, state: .downloading, fraction: 1.7).fraction == 1)
        #expect(throws: WatchLinkError.malformed("bookTime")) {
            _ = try WatchRequest(propertyList: [
                "v": 1, "t": "handoff.play", "bookID": "b", "bookTime": Double.nan, "timestamp": 2.0,
            ])
        }
    }

    @Test("a true is not a 1, and a 1 is not a true")
    func booleansAndNumbersStayApart() {
        #expect(LinkFields.integer(true) == nil)
        #expect(LinkFields.number(false) == nil)
        #expect(LinkFields.integer(NSNumber(value: 3)) == 3)
        #expect(LinkFields.integer(3.0) == 3)
        #expect(LinkFields.integer(3.5) == nil)
        #expect(LinkFields.integer(1e30) == nil)
        #expect(LinkFields.number(3) == 3)
        #expect(LinkFields(["on": true]).optionalBool("on") == true)
        #expect(LinkFields(["on": 1]).optionalBool("on") == nil)
        #expect(LinkFields(["on": "yes"]).optionalBool("on") == nil)
    }

    @Test("a position's timestamp tells whose write it was")
    func writesAttribute() {
        let writes = PositionWrites(["book-dracula": LinkSamples.timestamp])
        #expect(writes.wrote(LinkSamples.timestamp, for: "book-dracula"))
        #expect(!writes.wrote(LinkSamples.timestamp + 1, for: "book-dracula"))
        #expect(!writes.wrote(LinkSamples.timestamp, for: "book-alice"))
    }
}

@Suite("The token travels in one place")
struct WatchLinkTokenTests {
    /// Every string and every key in a property list, at any depth, with data
    /// read as the text it may hold.
    static func texts(in value: Any) -> [String] {
        if let dictionary = value as? [String: Any] {
            return dictionary.flatMap { [$0.key] + texts(in: $0.value) }
        }
        if let array = value as? [Any] { return array.flatMap(texts(in:)) }
        if let string = value as? String { return [string] }
        if let data = value as? Data { return [String(decoding: data, as: UTF8.self)] }
        return []
    }

    @Test("nothing that rests on disk holds the token, or has a place for one")
    func nothingRestingHoldsAToken() throws {
        for (name, sample) in LinkSamples.resting {
            for text in Self.texts(in: try crossed(sample.propertyList)) {
                #expect(!text.contains(LinkSamples.token), "\(name) carries the token")
                #expect(!text.lowercased().contains("token"), "\(name) has a key or value named for a token: \(text)")
            }
        }
    }

    /// The structural half: a transport that takes `some WatchLinkContext` or
    /// `some WatchLinkTransfer` cannot be handed the one payload with a token
    /// in it, because that payload is neither.
    @Test("the reply that carries the token is neither a context nor a transfer")
    func theGrantIsOnlyAReply() {
        let reply: Any = AuthReply.grant(LinkSamples.grant)
        #expect(reply is any WatchLinkReply)
        #expect(!(reply is any WatchLinkContext))
        #expect(!(reply is any WatchLinkTransfer))
        #expect(!(reply is any WatchLinkMessage))
        let grant: Any = LinkSamples.grant
        #expect(!(grant is any WatchLinkPayload))
    }

    @Test("of everything the link carries, only the grant holds the token")
    func onlyTheGrantHoldsIt() throws {
        for (name, sample) in LinkSamples.all {
            let holds = Self.texts(in: sample.propertyList).contains { $0.contains(LinkSamples.token) }
            #expect(holds == (name == "auth-grant"), "\(name)")
        }
    }

    /// What the iPhone's context says of a sign-in is made from the grant by
    /// dropping the token, in one place.
    @Test("a grant's status says who and where, and not the token")
    func statusDropsTheToken() {
        let status = LinkSamples.grant.status(epoch: 3)
        #expect(status == AuthStatus(epoch: 3, state: .signedIn, server: LinkSamples.server, user: LinkSamples.user))
        #expect(!Self.texts(in: status.fields).contains { $0.contains(LinkSamples.token) })
    }

    @Test("a grant printed, interpolated or dumped does not show its token")
    func aGrantDoesNotPrintItsToken() {
        let grant = LinkSamples.grant
        var dumped = ""
        dump(grant, to: &dumped)
        dump(AuthReply.grant(grant), to: &dumped)
        for text in ["\(grant)", String(describing: grant), String(reflecting: grant), dumped,
                     "\(AuthReply.grant(grant))", String(reflecting: AuthReply.grant(grant))] {
            #expect(!text.contains(LinkSamples.token), "\(text)")
            #expect(text.contains(LinkSamples.server))
        }
    }
}

/// The property lists a 1.11.0 build writes, kept: a later version reads them
/// here for as long as a Watch or an iPhone may still be running that build.
///
/// Written by this suite itself when `ISSA_WRITE_WATCH_LINK_FIXTURES=1`, from
/// `LinkSamples`, and committed. A change to the wire that an older build
/// could not read shows here as a fixture that no longer decodes to its
/// sample; the answer to that is a new version beside this one, not new
/// files over these.
@Suite("Payloads a 1.11.0 build wrote")
struct WatchLinkFixtureTests {
    static let directory = "link-v1"

    /// One fixture, read. From the bundle, except on the run that writes
    /// them: the bundle that run reads was copied before it wrote, so what it
    /// wrote is read from where it lies in the checkout.
    static func fixture(_ name: String) throws -> [String: Any] {
        let url = isWriting
            ? sourceDirectory.appendingPathComponent("\(name).plist")
            : try #require(
                Bundle.module.url(forResource: "Fixtures/\(directory)/\(name)", withExtension: "plist"),
                "Fixtures/\(directory)/\(name).plist is missing")
        let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), options: [], format: nil)
        return try #require(plist as? [String: Any], "\(name) is not a dictionary")
    }

    /// Where the fixtures live in the checkout, for the run that writes them.
    static var sourceDirectory: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures").appendingPathComponent(directory)
    }

    static var isWriting: Bool {
        ProcessInfo.processInfo.environment["ISSA_WRITE_WATCH_LINK_FIXTURES"] == "1"
    }

    @Test("each one still reads as what it was written from")
    func fixturesDecode() throws {
        if Self.isWriting {
            try FileManager.default.createDirectory(at: Self.sourceDirectory, withIntermediateDirectories: true)
            for (name, sample) in LinkSamples.all {
                let data = try PropertyListSerialization.data(
                    fromPropertyList: sample.propertyList, format: .xml, options: 0)
                try data.write(to: Self.sourceDirectory.appendingPathComponent("\(name).plist"))
            }
        }
        for (name, sample) in LinkSamples.all {
            let fixture = try Self.fixture(name)
            #expect(same(try decoded(fixture, like: sample), sample), "\(name) no longer reads as it was written")
        }
        // And the settings document the contexts carry, read on its own as a
        // device reads the copy it kept.
        let settings = try #require(try Self.fixture("phone-context")["settings"] as? [String: Any])
        #expect(WatchSettings(propertyList: settings) == LinkSamples.settings)
    }

    /// A Watch before 1.12.1 (85) says nothing of whose a bookmark is, and
    /// one from then on says it beside the same annotation.
    @Test("an older Watch's bookmark reads with no owner, and a newer one's with its owner")
    func bookmarkOwners() throws {
        let older = try WatchTransfer(propertyList: try Self.fixture("bookmark-add"))
        #expect(older == .bookmarkAdd(LinkSamples.bookmark, owner: nil))
        let newer = try WatchTransfer(propertyList: try Self.fixture("bookmark-add-owned"))
        #expect(newer == .bookmarkAdd(LinkSamples.bookmark, owner: LinkSamples.bookmarkOwner))
    }
}
