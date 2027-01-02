#if ISSA_UITEST_FIXTURE
import Foundation
import IssaCore
import Observation
import SwiftUI

/// What Storyteller 3 adds to `FixtureServer`'s answers, on a launch that asked
/// for it. Android's `Storyteller3`, answer for answer: shelves the reader
/// fills and ones rules fill, a book with a review and a score in each
/// category, read-alongs in every state a page draws, and two statuses of the
/// server's own making.
///
/// It keeps what it is sent, as a server does, so a screen shows what a tap
/// changed; and it lists what it was sent in `probe.server`, so a test can say
/// which book and which shelf that was.
final class Storyteller3Fixture: @unchecked Sendable {
    static let argument = "-IssaUITestFixtureStoryteller3"
    /// With it: an account that may not have read-alongs made.
    static let withoutProcessingArgument = "-IssaUITestFixtureNoProcessing"

    static let shared: Storyteller3Fixture? = ProcessInfo.processInfo.arguments.contains(argument)
        ? Storyteller3Fixture() : nil

    private typealias Object = [String: Any]

    private static let timeWar = "33333333-3333-4333-8333-333333333333"
    private static let frankenstein = "22222222-2222-4222-8222-222222222222"
    private static let dracula = "44444444-4444-4444-8444-444444444444"
    private static let pride = "55555555-5555-4555-8555-555555555555"
    private static let ballad = "66666666-6666-4666-8666-666666666666"

    private let lock = NSLock()
    private let mayProcess = !ProcessInfo.processInfo.arguments.contains(withoutProcessingArgument)
    private var shelves: [Object] = []
    private var ratings: [String: Object] = [:]
    private var statuses = [frankenstein: "Did not finish"]
    private var making: Set<String> = [pride]

    private init() {
        func shelf(_ uuid: String, _ name: String, _ books: [String], icon: String, color: String? = nil, rules: String? = nil) {
            shelves.append([
                "uuid": uuid, "name": name, "icon": icon, "color": color ?? NSNull(),
                "filter": rules.map { Self.json(Data($0.utf8)) } ?? NSNull(),
                "orderBy": rules == nil ? "position" : "title", "orderDirection": "asc", "limitCount": NSNull(),
                "books": Self.entries(books),
            ])
        }
        shelf("shelf-favourites", "Favourites", [Self.timeWar, FixtureLibrary.readalongUUID, Self.pride], icon: "heart", color: "#d64550")
        shelf("shelf-rainy", "Rainy afternoons", [Self.frankenstein, Self.dracula], icon: "coffee", color: "#f2c14e")
        shelf("shelf-club", "Book club", [Self.pride], icon: "users")
        shelf("shelf-gothic", "Gothic and still to read", [Self.ballad, Self.dracula, Self.frankenstein],
              icon: "moon", color: "#26355d", rules: Self.gothicRules)
        ratings[Self.timeWar] = [
            "uuid": "rating-1", "bookUuid": Self.timeWar, "rating": 4.5,
            "review": "Two rivals write to each other across the centuries, and every letter is a small wonder. I read the last third in one sitting.",
            "dimensions": ["plot": 4, "characters": 5, "prose": 5, "narration": 3.5, "world": 4],
        ]
    }

    /// What the server answers, or nil for what `FixtureServer` answers itself.
    func answer(_ request: URLRequest) -> (Int, Data)? {
        let method = request.httpMethod ?? "GET", path = request.url?.path ?? ""
        let body = Self.body(of: request)
        if method != "GET" { ServerChanges.record("\(method) \(path) \(String(decoding: body, as: UTF8.self))") }
        return lock.withLock { answer(method, path, body, titled: Self.title(askedFor: request)) }
    }

    private func answer(_ method: String, _ path: String, _ body: Data, titled: String?) -> (Int, Data)? {
        switch path {
        case Endpoint.user:
            return (200, Data("""
                {"id":"fixture-user","name":"Sweep","username":"sweep","readOnly":false,
                 "permissions":{"bookList":true,"bookDownload":true,"bookRead":true,"bookProcess":\(mayProcess)}}
                """.utf8))
        case Endpoint.V3.serverPublic:
            return (200, Data(#"{"id":"fixture","publicUrl":null,"capabilities":["progress-sync","readaloud-process"],"publicKey":"fixture"}"#.utf8))
        case Endpoint.V3.serverDetails:
            return (200, Data(#"{"id":"fixture","name":"Storyteller","version":"3.0.1","capabilities":[]}"#.utf8))
        case Endpoint.statuses: return (200, Data(Self.statusList.utf8))
        case Endpoint.userRatings: return (200, Self.data(Array(ratings.values)))
        case Endpoint.V3.userSettings: return (200, Data(Self.categories.utf8))
        case Endpoint.V3.libraryCounts:
            let counts = shelves.map { (Self.text($0, "uuid"), Self.books(on: $0).count) }
            return (200, Self.data(["shelves": Dictionary(uniqueKeysWithValues: counts)]))
        case Endpoint.books: return (200, Self.data(books()))
        case Endpoint.V3.shelfPreview: return (200, Self.named([Self.ballad, Self.dracula, Self.frankenstein]))
        case Endpoint.V3.shelves:
            if method == "POST" { return (201, Self.data(save("shelf-\(shelves.count + 1)", body))) }
            return (200, Self.data(shelves))
        default: break
        }
        if let (uuid, rest) = Self.split(path, after: Endpoint.V3.shelves) {
            guard let shelf = shelves.first(where: { Self.text($0, "uuid") == uuid }) else { return (404, Data()) }
            if rest == "/books" {
                let titles = Dictionary(uniqueKeysWithValues: books().map { (Self.text($0, "uuid"), Self.text($0, "title")) })
                return (200, Self.named(Self.books(on: shelf).filter { titled == nil || titles[$0] == titled }))
            }
            if method == "DELETE" {
                shelves.removeAll { Self.text($0, "uuid") == uuid }
                return (204, Data())
            }
            return (200, Self.data(method == "PUT" ? save(uuid, body) : shelf))
        }
        guard let (uuid, rest) = Self.split(path, after: Endpoint.books) else { return nil }
        switch rest {
        case "/rating" where method == "GET":
            return ratings[uuid].map { (200, Self.data($0)) } ?? (404, Data())
        case "/rating" where method == "DELETE":
            ratings[uuid] = nil
            return (204, Data())
        case "/rating":
            let change = Self.json(body) as? Object ?? [:]
            ratings[uuid] = (ratings[uuid] ?? [:]).merging(change) { $1 }.merging(["bookUuid": uuid]) { $1 }
            return (200, Self.data(ratings[uuid] ?? [:]))
        case "/status":
            let status = (Self.json(body) as? Object)?.values.first as? String ?? ""
            statuses[uuid] = status.replacingOccurrences(of: "status-", with: "")
            return (204, Data())
        case "/process":
            if method == "DELETE" { making.remove(uuid) } else { making.insert(uuid) }
            return (204, Data())
        case "":
            return books().first { Self.text($0, "uuid") == uuid }.map { (200, Self.data($0)) }
        default: return nil
        }
    }

    private func save(_ uuid: String, _ body: Data) -> Object {
        var change = Self.json(body) as? Object ?? [:]
        if let books = change["books"] as? [String] { change["books"] = Self.entries(books) }
        let at = shelves.firstIndex { Self.text($0, "uuid") == uuid }
        let now = at.map { shelves[$0] } ?? ["uuid": uuid, "books": [Object]()]
        let saved = now.merging(change) { $1 }
        if let at { shelves[at] = saved } else { shelves.append(saved) }
        return saved
    }

    /// The fixture's catalogue as version 3 sends it: read-alongs with a grade,
    /// one being made again.
    private func books() -> [Object] {
        let rows = Self.json(FixtureLibrary.booksJSON) as? [Object] ?? []
        return rows.map { row in
            var book = row
            let uuid = Self.text(row, "uuid")
            if let status = statuses[uuid] { book["status"] = ["uuid": "status-\(status)", "name": status] }
            if let made = row["readaloud"] as? Object {
                book["readaloud"] = made.merging(["status": "ALIGNED"]) { $1 }
                let isFair = uuid == Self.pride
                book["alignmentSummary"] = [
                    "grade": isFair ? "C" : "A", "sentenceCoverage": isFair ? 74.2 : 96.4, "audioCoverage": isFair ? 81.0 : 97.8,
                ] as Object
                // Both halves are there, so it can be made again.
                book["audiobook"] = [
                    "uuid": "\(uuid)-audiobook", "filepath": "\(uuid).m4b", "missing": false, "identifiers": [String](),
                ] as Object
            }
            if making.contains(uuid) {
                book["processingJob"] = ["status": "RUNNING", "stage": "TRANSCRIBE_CHAPTERS", "progress": 0.42] as Object
            }
            return book
        }
    }

    // MARK: - JSON

    private static func json(_ data: Data) -> Any { (try? JSONSerialization.jsonObject(with: data)) ?? NSNull() }
    private static func data(_ value: Any) -> Data { (try? JSONSerialization.data(withJSONObject: value)) ?? Data() }
    private static func text(_ object: Object, _ key: String) -> String { object[key] as? String ?? "" }
    private static func named(_ uuids: [String]) -> Data { data(uuids.map { ["uuid": $0] }) }
    private static func books(on shelf: Object) -> [String] { (shelf["books"] as? [Object] ?? []).map { text($0, "bookUuid") } }

    private static func entries(_ books: [String]) -> [Object] {
        books.enumerated().map { ["bookUuid": $1, "position": $0] }
    }

    /// `/root/<uuid>/rest` as its uuid and the rest.
    private static func split(_ path: String, after root: String) -> (String, String)? {
        guard path.hasPrefix(root + "/") else { return nil }
        let rest = path.dropFirst(root.count + 1)
        let uuid = rest.prefix { $0 != "/" }
        return (String(uuid), String(rest.dropFirst(uuid.count)))
    }

    /// The title a smart shelf was asked about, where it was asked about one book.
    private static func title(askedFor request: URLRequest) -> String? {
        guard let url = request.url,
              let filter = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "filter" })?.value
        else { return nil }
        return (json(Data(filter.utf8)) as? Object)?["value"] as? String
    }

    /// A protocol is handed the body as a stream.
    private static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var body = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { return body }
            body.append(buffer, count: count)
        }
    }

    private static let statusList = """
        [{"uuid":"status-To read","name":"To read","label":"To read","isDefault":true},
         {"uuid":"status-Reading","name":"Reading","label":"Reading","isDefault":false},
         {"uuid":"status-Finished","name":"Finished","label":"Finished","isDefault":false},
         {"uuid":"status-Did not finish","name":"Did not finish","label":"Did not finish","isDefault":false},
         {"uuid":"status-Lent out","name":"Lent out","label":"Lent out","isDefault":false}]
        """

    private static let categories = """
        {"ratingDimensions":[{"id":"plot","label":"Plot"},{"id":"characters","label":"Characters"},
         {"id":"prose","label":"Prose"},{"id":"narration","label":"Narration"},{"id":"world","label":"World building"}]}
        """

    /// Every shape a rule's line is drawn in: a list of names, words, a number,
    /// and a group of its own.
    private static let gothicRules = """
        {"type":"and","children":[
         {"type":"condition","field":"series","operator":"includes","value":["series-Gothic Horror"]},
         {"type":"condition","field":"title","operator":"contains","value":"the"},
         {"type":"condition","field":"pageCount","operator":"lessThan","value":600},
         {"type":"or","children":[
          {"type":"condition","field":"status","operator":"isAnyOf","value":["status-To read"]},
          {"type":"condition","field":"status","operator":"isAnyOf","value":["status-Did not finish"]}]}]}
        """
}

/// What the app asked the server to change, oldest first, one to a line.
@MainActor
@Observable
final class ServerChanges {
    static let shared = ServerChanges()
    private(set) var all: [String] = []

    nonisolated static func record(_ change: String) {
        DispatchQueue.main.async { MainActor.assumeIsolated { shared.all.append(change) } }
    }
}

/// The changes as an invisible element, as `LinkDecisionProbe` publishes its
/// decision.
struct ServerChangesProbe: View {
    static let identifier = "probe.server"

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .accessibilityElement()
            .accessibilityIdentifier(Self.identifier)
            .accessibilityLabel("server probe")
            .accessibilityValue(ServerChanges.shared.all.joined(separator: "\n"))
            .allowsHitTesting(false)
    }
}
#endif
