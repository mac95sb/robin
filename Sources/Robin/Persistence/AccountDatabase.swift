import Foundation
import Foundation

struct DatabaseArchiveManifest: Codable {
    let formatVersion: Int
    let applicationVersion: String
    let schemaVersion: Int
    let createdAt: Date

    init(schemaVersion: Int, createdAt: Date) {
        formatVersion = 1; applicationVersion = Robin.version; self.schemaVersion = schemaVersion; self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey { case formatVersion, applicationVersion, schemaVersion, createdAt }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        formatVersion = try values.decode(Int.self, forKey: .formatVersion)
        applicationVersion = try values.decode(String.self, forKey: .applicationVersion)
        schemaVersion = try values.decode(Int.self, forKey: .schemaVersion)
        createdAt = try values.decode(Date.self, forKey: .createdAt)
    }
}

/// A local SQLite store for accounts, sessions, proofs, and account-owned sets.
public actor AccountDatabase {
    private let connection: SQLiteConnection

    /// Opens the database at the given file URL and applies supported migrations.
    public init(at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        connection = try SQLiteConnection(path: url.path)
        try connection.migrate()
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Writes a consistent SQLite online backup and schema manifest to a new archive directory.
    public func backup(to archiveURL: URL) throws { try connection.backupArchive(to: archiveURL) }

    /// Validates and installs an archive, then invalidates sessions and pending proofs.
    public static func restore(archiveAt archiveURL: URL, to databaseURL: URL) throws {
        try SQLiteConnection.restoreArchive(archiveURL, to: databaseURL)
    }

    /// Creates an account row with the supplied stable identifier.
    public func createAccount(id: String) throws { try connection.createAccount(id: id) }
    func ping() throws { try connection.ping() }
    func cleanupExpired(now: Date) throws { try connection.cleanupExpired(now: now) }
    func consumeRateLimit(key: String, now: Date, interval: TimeInterval, maximum: Int) throws -> Bool {
        try connection.consumeRateLimit(key: key, now: now, interval: interval, maximum: maximum)
    }

    func hasAccount(email: String) throws -> Bool { try connection.hasAccount(email: email) }

    func createMagicLink(purpose: String, normalizedEmail: String, displayEmail: String, tokenDigest: Data, expiresAt: Date) throws {
        try connection.createMagicLink(purpose: purpose, normalizedEmail: normalizedEmail, displayEmail: displayEmail, tokenDigest: tokenDigest, expiresAt: expiresAt)
    }

    func stageMagicLink(tokenDigest: Data, browserDigest: Data, challengeID: String, now: Date, expiresAt: Date) throws -> Bool {
        try connection.stageMagicLink(tokenDigest: tokenDigest, browserDigest: browserDigest, challengeID: challengeID, now: now, expiresAt: expiresAt)
    }

    func challenge(browserDigest: Data, now: Date) throws -> EmailChallenge? {
        try connection.challenge(browserDigest: browserDigest, now: now)
    }

    func redeemChallenge(id: String, browserDigest: Data, sessionDigest: Data, now: Date, sessionExpiresAt: Date) throws -> String? {
        try connection.redeemChallenge(id: id, browserDigest: browserDigest, sessionDigest: sessionDigest, now: now, sessionExpiresAt: sessionExpiresAt)
    }

    func accountID(forSession digest: Data, now: Date) throws -> String? { try connection.accountID(forSession: digest, now: now) }
    func revokeSession(_ digest: Data) throws { try connection.revokeSession(digest) }

    func insert(accountID: String, collection: String, codec: String, element: String) throws {
        try connection.insert(accountID: accountID, collection: collection, codec: codec, element: element)
    }

    func values(accountID: String, collection: String, codec: String) throws -> [String] {
        try connection.values(accountID: accountID, collection: collection, codec: codec)
    }
}

