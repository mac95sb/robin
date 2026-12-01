import SQLite
import Foundation
@testable import Robin
import Testing

@Test func cancelledAccountSetWriteRollsBackItsTransaction() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "robin-cancelled-write-\(UUID().uuidString).sqlite")
    defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + "-wal")); try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + "-shm")) }
    let database = try AccountDatabase(at: url)
    try await database.createAccount(id: "cancelled-write")

    let lock = try Connection(url.path)
    try lock.execute("BEGIN IMMEDIATE")

    let set = AccountSet<Slug>("read-guides")
    let member = MemberRequest(accountID: "cancelled-write", database: database)
    let write = Task { try await member[set].insert(try Slug("cancelled-guide")) }
    try await Task.sleep(for: .milliseconds(50))
    write.cancel()
    try lock.execute("COMMIT")

    do {
        try await write.value
        Issue.record("A cancelled account-set write committed")
    } catch is CancellationError { }
    #expect(try await member[set].values().isEmpty)
}

@Test func expiredRecordCleanupDeletesAtMostFiveHundredSessionsPerPass() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "robin-cleanup-\(UUID().uuidString).sqlite")
    defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + "-wal")); try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + "-shm")) }
    let database = try AccountDatabase(at: url)
    try await database.createAccount(id: "cleanup")

    let raw = try Connection(url.path)
    let rows = (0..<501).map { index in
        let digest = Data("session-\(index)".utf8).map { String(format: "%02x", $0) }.joined()
        return "(X'\(digest)', 'cleanup', 0, 1)"
    }.joined(separator: ",")
    let insert = "INSERT INTO auth_sessions(token_digest, account_id, created_at, expires_at) VALUES \(rows)"
    try raw.execute(insert)

    let now = Date(timeIntervalSince1970: 100)
    try await database.cleanupExpired(now: now)
    #expect(try sessionCount(at: url) == 1)
    try await database.cleanupExpired(now: now)
    #expect(try sessionCount(at: url) == 0)
}

private func sessionCount(at url: URL) throws -> Int {
    Int(try Connection(url.path).scalar("SELECT count(*) FROM auth_sessions") as! Int64)
}
