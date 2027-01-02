import Foundation

/// The signed-in user, from `GET /api/v2/user`.
public struct User: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String?
    public var username: String?
    public var email: String?
    public var permissions: Permissions?
    /// 3.x only: an account on a server set up for showing, which takes no
    /// changes from anyone.
    public var readOnly: Bool?

    /// Whether the account may start and stop the making of read-alongs.
    public var canMakeReadAlongs: Bool { readOnly != true && permissions?.bookProcess == true }
    /// Whether it may see the library, which on 3.x is also leave to keep
    /// shelves of its own.
    public var canKeepShelves: Bool { permissions?.bookList != false }
    /// Whether anything it changes is kept. Every account may rate and review.
    public var canChangeThings: Bool { readOnly != true }
}

/// What the server will let this user do. Every v2 route self-gates on one of
/// these — there is no global middleware — so a client that hides unavailable
/// actions matches the server exactly.
public struct Permissions: Codable, Hashable, Sendable {
    public var bookCreate: Bool?
    public var bookDelete: Bool?
    public var bookDownload: Bool?
    public var bookList: Bool?
    public var bookProcess: Bool?
    public var bookRead: Bool?
    public var bookUpdate: Bool?
    public var collectionCreate: Bool?
    public var inviteDelete: Bool?
    public var inviteList: Bool?
    public var settingsUpdate: Bool?
    public var userCreate: Bool?
    public var userDelete: Bool?
    public var userList: Bool?
    public var userPasswordReset: Bool?
    public var userRead: Bool?
    public var userUpdate: Bool?

    /// The minimum needed to browse and read.
    public var canRead: Bool { (bookList ?? false) && (bookRead ?? false) }
    public var canDownload: Bool { bookDownload ?? false }
}
