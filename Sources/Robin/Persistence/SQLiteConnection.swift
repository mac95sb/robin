import Foundation
import SQLite

final class SQLiteConnection: @unchecked Sendable {
    private let db: Connection

    init(path: String) throws {
        db = try Connection(path, journalMode: .wal)
        db.busyTimeout = 5
        try db.execute("PRAGMA foreign_keys=ON; PRAGMA synchronous=FULL;")
    }

    func migrate() throws {
        var version = try scalar("PRAGMA user_version") ?? 0
        guard version <= 3 else { throw RobinError.io("The database schema is newer than this Robin version") }
        if version == 0 {
            try migration("""
            CREATE TABLE accounts (id TEXT PRIMARY KEY NOT NULL);
            CREATE TABLE account_set_collections (name TEXT PRIMARY KEY NOT NULL, codec TEXT NOT NULL);
            CREATE TABLE account_set_entries (
              account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
              collection TEXT NOT NULL REFERENCES account_set_collections(name) ON DELETE CASCADE,
              element TEXT NOT NULL,
              PRIMARY KEY (account_id, collection, element)
            );
            PRAGMA user_version=1;
            """)
            version = 1
        }
        if version == 1 {
            try migration("""
            ALTER TABLE accounts ADD COLUMN normalized_email TEXT;
            ALTER TABLE accounts ADD COLUMN display_email TEXT;
            CREATE UNIQUE INDEX accounts_normalized_email_unique ON accounts(normalized_email) WHERE normalized_email IS NOT NULL;
            CREATE TABLE magic_links (
              id TEXT PRIMARY KEY NOT NULL,
              purpose TEXT NOT NULL CHECK(purpose IN ('sign-up','sign-in')),
              normalized_email TEXT NOT NULL,
              display_email TEXT NOT NULL,
              token_digest BLOB NOT NULL UNIQUE,
              expires_at REAL NOT NULL,
              consumed_at REAL
            );
            CREATE INDEX magic_links_expiry ON magic_links(expires_at);
            CREATE TABLE auth_challenges (
              id TEXT PRIMARY KEY NOT NULL,
              link_id TEXT NOT NULL REFERENCES magic_links(id) ON DELETE CASCADE,
              browser_digest BLOB NOT NULL,
              expires_at REAL NOT NULL,
              consumed_at REAL
            );
            CREATE INDEX auth_challenges_browser ON auth_challenges(browser_digest, expires_at);
            CREATE TABLE auth_sessions (
              token_digest BLOB PRIMARY KEY NOT NULL,
              account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
              created_at REAL NOT NULL,
              expires_at REAL NOT NULL
            );
            CREATE INDEX auth_sessions_expiry ON auth_sessions(expires_at);
            PRAGMA user_version=2;
            """)
            version = 2
        }
        if version == 2 {
            try migration("""
            CREATE TABLE rate_limit_buckets (
              bucket_key TEXT PRIMARY KEY NOT NULL,
              window_started_at REAL NOT NULL,
              request_count INTEGER NOT NULL CHECK(request_count > 0)
            );
            PRAGMA user_version=3;
            """)
        }
    }

    func backupArchive(to archiveURL: URL) throws {
        let manager = FileManager.default
        let parent = archiveURL.deletingLastPathComponent()
        try manager.createDirectory(at: parent, withIntermediateDirectories: true)
        guard !manager.fileExists(atPath: archiveURL.path) else { throw RobinError.io("The backup destination already exists") }
        let staging = parent.appending(path: ".\(archiveURL.lastPathComponent).robin-backup-\(UUID().uuidString)")
        try manager.createDirectory(at: staging, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: staging) }
        let destinationPath = staging.appending(path: "robin.sqlite").path
        let target = try Connection(destinationPath)
        target.busyTimeout = 5
        let backup = try db.backup(usingConnection: target)
        try backup.step()
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: destinationPath)
        let manifest = DatabaseArchiveManifest(schemaVersion: Int(try scalar("PRAGMA user_version") ?? 0), createdAt: Date())
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .prettyPrinted]; encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(to: staging.appending(path: "manifest.json"), options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staging.appending(path: "manifest.json").path)
        try manager.moveItem(at: staging, to: archiveURL)
    }

    static func restoreArchive(_ archiveURL: URL, to databaseURL: URL) throws {
        let manager = FileManager.default
        let manifestURL = archiveURL.appending(path: "manifest.json")
        let archiveDatabase = archiveURL.appending(path: "robin.sqlite")
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        guard let manifestData = try? Data(contentsOf: manifestURL),
              let manifest = try? decoder.decode(DatabaseArchiveManifest.self, from: manifestData),
              manifest.formatVersion == 1, (1...3).contains(manifest.schemaVersion),
              manifest.applicationVersion.split(separator: ".").first == Robin.version.split(separator: ".").first,
              manager.fileExists(atPath: archiveDatabase.path) else { throw RobinError.io("The backup archive is missing or unsupported") }
        let parent = databaseURL.deletingLastPathComponent()
        try manager.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let staging = parent.appending(path: ".\(databaseURL.lastPathComponent).robin-restore-\(UUID().uuidString)")
        defer {
            try? manager.removeItem(at: staging)
            try? manager.removeItem(at: URL(fileURLWithPath: staging.path + "-wal"))
            try? manager.removeItem(at: URL(fileURLWithPath: staging.path + "-shm"))
        }
        try manager.copyItem(at: archiveDatabase, to: staging)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: staging.path)
        do {
            let restored = try SQLiteConnection(path: staging.path)
            let archivedVersion = try restored.scalar("PRAGMA user_version") ?? 0
            guard archivedVersion == manifest.schemaVersion else { throw RobinError.io("The backup schema manifest does not match its database") }
            guard try restored.scalarText("PRAGMA integrity_check") == "ok", try restored.hasNoForeignKeyViolations() else {
                throw RobinError.io("The backup database failed integrity checks")
            }
            try restored.migrate()
            try restored.execute("BEGIN IMMEDIATE; DELETE FROM auth_sessions; DELETE FROM auth_challenges; DELETE FROM magic_links WHERE consumed_at IS NULL; DELETE FROM rate_limit_buckets; COMMIT;")
            try restored.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        }
        let prior = parent.appending(path: ".\(databaseURL.lastPathComponent).robin-prior-\(UUID().uuidString)")
        let priorWAL = URL(fileURLWithPath: prior.path + "-wal")
        let priorSHM = URL(fileURLWithPath: prior.path + "-shm")
        let targetWAL = URL(fileURLWithPath: databaseURL.path + "-wal")
        let targetSHM = URL(fileURLWithPath: databaseURL.path + "-shm")
        let hadPrior = manager.fileExists(atPath: databaseURL.path)
        let hadWAL = manager.fileExists(atPath: targetWAL.path)
        let hadSHM = manager.fileExists(atPath: targetSHM.path)
        do {
            if hadPrior { try manager.moveItem(at: databaseURL, to: prior) }
            if hadWAL { try manager.moveItem(at: targetWAL, to: priorWAL) }
            if hadSHM { try manager.moveItem(at: targetSHM, to: priorSHM) }
            try manager.moveItem(at: staging, to: databaseURL)
        } catch {
            if hadPrior { try? manager.moveItem(at: prior, to: databaseURL) }
            if hadWAL { try? manager.moveItem(at: priorWAL, to: targetWAL) }
            if hadSHM { try? manager.moveItem(at: priorSHM, to: targetSHM) }
            throw error
        }
        if hadPrior { try? manager.removeItem(at: prior) }
        try? manager.removeItem(at: priorWAL)
        try? manager.removeItem(at: priorSHM)
    }

    func createAccount(id: String) throws { try run("INSERT INTO accounts(id) VALUES (?) ON CONFLICT(id) DO NOTHING", id) }
    func ping() throws { guard try scalar("SELECT 1") == 1 else { throw RobinError.io("The database is not ready") } }

    func consumeRateLimit(key: String, now: Date, interval: TimeInterval, maximum: Int) throws -> Bool {
        try Task.checkCancellation()
        var allowed = true
        try db.transaction(.immediate) {
            try Task.checkCancellation()
            let row = try first("SELECT window_started_at,request_count FROM rate_limit_buckets WHERE bucket_key=?", [key])
            if let row {
                guard let started = row[0] as? Double, let storedCount = row[1] as? Int64 else {
                    throw RobinError.io("The rate limit record has an invalid format")
                }
                let count = Int(storedCount)
                if now.timeIntervalSince1970 - started >= interval || now.timeIntervalSince1970 < started {
                    try run("UPDATE rate_limit_buckets SET window_started_at=?,request_count=1 WHERE bucket_key=?", now.timeIntervalSince1970, key)
                } else if count >= maximum {
                    allowed = false
                } else {
                    try run("UPDATE rate_limit_buckets SET request_count=request_count+1 WHERE bucket_key=?", key)
                }
            } else {
                try run("INSERT INTO rate_limit_buckets(bucket_key,window_started_at,request_count) VALUES (?,?,1)", key, now.timeIntervalSince1970)
            }
            try cleanupRateLimits(now: now)
            try Task.checkCancellation()
        }
        return allowed
    }

    func cleanupExpired(now: Date) throws {
        let timestamp = now.timeIntervalSince1970
        try run("DELETE FROM auth_challenges WHERE id IN (SELECT id FROM auth_challenges WHERE expires_at<=? OR consumed_at IS NOT NULL LIMIT 500)", timestamp)
        try run("DELETE FROM magic_links WHERE id IN (SELECT id FROM magic_links WHERE expires_at<=? OR consumed_at IS NOT NULL LIMIT 500)", timestamp)
        try run("DELETE FROM auth_sessions WHERE token_digest IN (SELECT token_digest FROM auth_sessions WHERE expires_at<=? LIMIT 500)", timestamp)
        try run("DELETE FROM rate_limit_buckets WHERE bucket_key IN (SELECT bucket_key FROM rate_limit_buckets WHERE window_started_at<? LIMIT 500)", timestamp - 86_400)
    }

    private func cleanupRateLimits(now: Date) throws {
        try run("DELETE FROM rate_limit_buckets WHERE bucket_key IN (SELECT bucket_key FROM rate_limit_buckets WHERE window_started_at<? LIMIT 500)", now.timeIntervalSince1970 - 86_400)
        try execute("DELETE FROM rate_limit_buckets WHERE bucket_key NOT IN (SELECT bucket_key FROM rate_limit_buckets ORDER BY window_started_at DESC LIMIT 10000)")
    }

    func hasAccount(email: String) throws -> Bool { try first("SELECT 1 FROM accounts WHERE normalized_email=?", [email]) != nil }

    func createMagicLink(purpose: String, normalizedEmail: String, displayEmail: String, tokenDigest: Data, expiresAt: Date) throws {
        try run("INSERT INTO magic_links(id,purpose,normalized_email,display_email,token_digest,expires_at) VALUES (?,?,?,?,?,?)",
                UUID().uuidString.lowercased(), purpose, normalizedEmail, displayEmail, tokenDigest.datatypeValue, expiresAt.timeIntervalSince1970)
    }

    func stageMagicLink(tokenDigest: Data, browserDigest: Data, challengeID: String, now: Date, expiresAt: Date) throws -> Bool {
        try Task.checkCancellation()
        var staged = false
        try db.transaction(.immediate) {
            try Task.checkCancellation()
            if let row = try first("SELECT id FROM magic_links WHERE token_digest=? AND consumed_at IS NULL AND expires_at>? LIMIT 1", [tokenDigest.datatypeValue, now.timeIntervalSince1970]),
               let linkID = row[0] as? String {
                try run("INSERT INTO auth_challenges(id,link_id,browser_digest,expires_at) VALUES (?,?,?,?)",
                        challengeID, linkID, browserDigest.datatypeValue, expiresAt.timeIntervalSince1970)
                staged = true
            }
            try Task.checkCancellation()
        }
        return staged
    }

    func challenge(browserDigest: Data, now: Date) throws -> EmailChallenge? {
        guard let row = try first("""
        SELECT c.id,l.purpose,l.normalized_email,l.display_email
        FROM auth_challenges c JOIN magic_links l ON l.id=c.link_id
        WHERE c.browser_digest=? AND c.consumed_at IS NULL AND c.expires_at>? AND l.consumed_at IS NULL AND l.expires_at>?
        ORDER BY c.expires_at DESC LIMIT 1
        """, [browserDigest.datatypeValue, now.timeIntervalSince1970, now.timeIntervalSince1970]),
        let id = row[0] as? String, let purpose = row[1] as? String,
        let normalized = row[2] as? String, let display = row[3] as? String else { return nil }
        return EmailChallenge(isValid: true, id: id, purpose: purpose, normalizedEmail: normalized, displayEmail: display, browserDigest: browserDigest)
    }

    func redeemChallenge(id: String, browserDigest: Data, sessionDigest: Data, now: Date, sessionExpiresAt: Date) throws -> String? {
        try Task.checkCancellation()
        var accountID: String?
        try db.transaction(.immediate) {
            try Task.checkCancellation()
            guard let row = try first("""
            SELECT l.id,l.purpose,l.normalized_email,l.display_email
            FROM auth_challenges c JOIN magic_links l ON l.id=c.link_id
            WHERE c.id=? AND c.browser_digest=? AND c.consumed_at IS NULL AND c.expires_at>?
              AND l.consumed_at IS NULL AND l.expires_at>?
            """, [id, browserDigest.datatypeValue, now.timeIntervalSince1970, now.timeIntervalSince1970]),
            let proofID = row[0] as? String, let intent = row[1] as? String,
            let normalizedEmail = row[2] as? String, let displayEmail = row[3] as? String else { return }
            var resolved = try text("SELECT id FROM accounts WHERE normalized_email=? LIMIT 1", [normalizedEmail])
            if resolved == nil, intent == "sign-up" {
                try run("INSERT INTO accounts(id,normalized_email,display_email) VALUES (?,?,?) ON CONFLICT DO NOTHING",
                        UUID().uuidString.lowercased(), normalizedEmail, displayEmail)
                resolved = try text("SELECT id FROM accounts WHERE normalized_email=? LIMIT 1", [normalizedEmail])
            }
            guard let resolved else { return }
            try run("UPDATE magic_links SET consumed_at=? WHERE id=? AND consumed_at IS NULL", now.timeIntervalSince1970, proofID)
            guard db.changes == 1 else { return }
            try run("UPDATE auth_challenges SET consumed_at=? WHERE id=? AND consumed_at IS NULL", now.timeIntervalSince1970, id)
            guard db.changes == 1 else { throw RobinError.io("Could not consume the staged proof") }
            try run("INSERT INTO auth_sessions(token_digest,account_id,created_at,expires_at) VALUES (?,?,?,?)",
                    sessionDigest.datatypeValue, resolved, now.timeIntervalSince1970, sessionExpiresAt.timeIntervalSince1970)
            try Task.checkCancellation()
            accountID = resolved
        }
        return accountID
    }

    func accountID(forSession digest: Data, now: Date) throws -> String? {
        try text("SELECT account_id FROM auth_sessions WHERE token_digest=? AND expires_at>? LIMIT 1", [digest.datatypeValue, now.timeIntervalSince1970])
    }
    func revokeSession(_ digest: Data) throws { try run("DELETE FROM auth_sessions WHERE token_digest=?", digest.datatypeValue) }

    private func accountID(email: String) throws -> String? { try text("SELECT id FROM accounts WHERE normalized_email=? LIMIT 1", [email]) }

    func insert(accountID: String, collection: String, codec: String, element: String) throws {
        try Task.checkCancellation()
        try db.transaction(.immediate) {
            try Task.checkCancellation()
            try run("INSERT INTO account_set_collections(name,codec) VALUES (?,?) ON CONFLICT(name) DO NOTHING", collection, codec)
            guard try text("SELECT codec FROM account_set_collections WHERE name=?", [collection]) == codec else {
                throw RobinError.io("The account set name is already registered with another element type")
            }
            try run("INSERT INTO account_set_entries(account_id,collection,element) VALUES (?,?,?) ON CONFLICT DO NOTHING", accountID, collection, element)
            try Task.checkCancellation()
        }
    }

    func values(accountID: String, collection: String, codec: String) throws -> [String] {
        guard let stored = try text("SELECT codec FROM account_set_collections WHERE name=?", [collection]) else { return [] }
        guard stored == codec else { throw RobinError.io("The account set name is registered with another element type") }
        let statement = try db.prepare("SELECT element FROM account_set_entries WHERE account_id=? AND collection=? ORDER BY element", [accountID, collection])
        var result: [String] = []
        while try statement.step() { if let value = binding(statement.row, at: 0) as? String { result.append(value) } }
        return result
    }

    private func migration(_ sql: String) throws { try db.transaction(.immediate) { try db.execute(sql) } }
    private func execute(_ sql: String) throws { try db.execute(sql) }
    private func run(_ sql: String, _ bindings: SQLite.Binding?...) throws { try run(sql, bindings) }
    private func run(_ sql: String, _ bindings: [SQLite.Binding?]) throws { try db.run(sql, bindings) }
    private func first(_ sql: String, _ bindings: [SQLite.Binding?] = []) throws -> [SQLite.Binding?]? {
        let statement = try db.prepare(sql, bindings)
        guard try statement.step() else { return nil }
        return (0..<statement.columnCount).map { binding(statement.row, at: $0) }
    }
    private func text(_ sql: String, _ bindings: [SQLite.Binding?] = []) throws -> String? { try first(sql, bindings)?[0] as? String }
    private func binding(_ row: SQLite.Cursor, at index: Int) -> SQLite.Binding? { row[index] }
    private func scalar(_ sql: String) throws -> Int? { (try db.scalar(sql) as? Int64).map(Int.init) }
    private func scalarText(_ sql: String) throws -> String? { try db.scalar(sql) as? String }
    private func hasNoForeignKeyViolations() throws -> Bool {
        let statement = try db.prepare("PRAGMA foreign_key_check")
        return try !statement.step()
    }
}
