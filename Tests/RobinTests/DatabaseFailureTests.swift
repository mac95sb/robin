import SQLite
import Foundation
import Testing
@testable import Robin

@Test func failedMagicLinkRedemptionRollsBackAndCanBeRetried() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "robin-redemption-rollback-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appending(path: "robin.sqlite")
    let database = try AccountDatabase(at: url)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let token = TokenCrypto.randomToken()
    let browser = TokenCrypto.randomToken()
    let proofDigest = TokenCrypto.digest(token)
    let browserDigest = TokenCrypto.digest(browser)
    try await database.createMagicLink(purpose: "sign-up", normalizedEmail: "rollback@example.test", displayEmail: "rollback@example.test", tokenDigest: proofDigest, expiresAt: now.addingTimeInterval(900))
    try #require(await database.stageMagicLink(tokenDigest: proofDigest, browserDigest: browserDigest, challengeID: "rollback", now: now, expiresAt: now.addingTimeInterval(300)))

    try execute("CREATE TRIGGER reject_test_session BEFORE INSERT ON auth_sessions BEGIN SELECT RAISE(ABORT, 'injected session failure'); END;", at: url)
    do {
        _ = try await database.redeemChallenge(id: "rollback", browserDigest: browserDigest, sessionDigest: TokenCrypto.digest(TokenCrypto.randomToken()), now: now, sessionExpiresAt: now.addingTimeInterval(86_400))
        Issue.record("Expected the injected session failure to abort redemption")
    } catch { }

    #expect(!(try await database.hasAccount(email: "rollback@example.test")))
    #expect(try await database.challenge(browserDigest: browserDigest, now: now)?.isValid == true)
    try execute("DROP TRIGGER reject_test_session;", at: url)
    let accountID = try #require(await database.redeemChallenge(id: "rollback", browserDigest: browserDigest, sessionDigest: TokenCrypto.digest(TokenCrypto.randomToken()), now: now, sessionExpiresAt: now.addingTimeInterval(86_400)))
    #expect(accountID.isEmpty == false)
    #expect(try await database.hasAccount(email: "rollback@example.test"))
}

@Test func databaseRejectsUnsupportedSchemaAndLeavesItUntouched() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "robin-schema-version-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appending(path: "robin.sqlite")
    try execute("CREATE TABLE sentinel (value TEXT); INSERT INTO sentinel VALUES ('preserved'); PRAGMA user_version=99;", at: url)

    var failed = false
    do { _ = try AccountDatabase(at: url) }
    catch { failed = true }
    #expect(failed)
    #expect(try scalar("PRAGMA user_version", at: url) == 99)
    #expect(try scalar("SELECT count(*) FROM sentinel", at: url) == 1)
}

@Test func failedMigrationRollsBackItsSchemaTransaction() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "robin-migration-rollback-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appending(path: "robin.sqlite")
    try execute("PRAGMA user_version=1;", at: url)

    var failed = false
    do { _ = try AccountDatabase(at: url) }
    catch { failed = true }
    #expect(failed)
    #expect(try scalar("PRAGMA user_version", at: url) == 1)
    #expect(try scalar("SELECT count(*) FROM sqlite_master WHERE type='table' AND name='accounts'", at: url) == 0)
}

private func execute(_ sql: String, at url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Connection(url.path).execute(sql)
}

private func scalar(_ sql: String, at url: URL) throws -> Int {
    Int(try Connection(url.path).scalar(sql) as! Int64)
}
