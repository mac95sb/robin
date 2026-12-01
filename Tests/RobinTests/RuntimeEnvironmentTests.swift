import Foundation
import Testing
@testable import Robin

@Test func runtimeEnvironmentLoadsProjectFileAndLetsProcessValuesWin() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try #"""
    # Project-local mail settings
    export SMTP_HOST = relay-a.example # selected for this app
    SMTP_USER='fieldnotes' # app-specific account
    SMTP_PASSWORD="pa#ss\nword" # quoted values keep inline comment markers
    PORT=8100
    """#.write(to: directory.appending(path: ".env"), atomically: true, encoding: .utf8)

    let environment = try RuntimeEnvironment.load(process: ["SMTP_HOST": "relay-b.example", "PORT": "8200"], directory: directory)
    #expect(environment["SMTP_HOST"] == "relay-b.example")
    #expect(environment["SMTP_USER"] == "fieldnotes")
    #expect(environment["SMTP_PASSWORD"] == "pa#ss\nword")
    #expect(environment["PORT"] == "8200")
}

@Test func runtimeEnvironmentCanSelectAnExplicitFile() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try "SMTP_HOST=relay.example\n".write(to: directory.appending(path: "fieldnotes.env"), atomically: true, encoding: .utf8)

    let environment = try RuntimeEnvironment.load(process: ["ROBIN_ENV_FILE": "fieldnotes.env"], directory: directory)
    #expect(environment["SMTP_HOST"] == "relay.example")
}

@Test func runtimeEnvironmentKeepsMailSettingsScopedToProjectDirectory() throws {
    let first = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let second = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: first)
        try? FileManager.default.removeItem(at: second)
    }
    try "SMTP_HOST=relay-one.example\n".write(to: first.appending(path: ".env"), atomically: true, encoding: .utf8)
    try "SMTP_HOST=relay-two.example\n".write(to: second.appending(path: ".env"), atomically: true, encoding: .utf8)

    let firstEnvironment = try RuntimeEnvironment.load(process: [:], directory: first)
    let secondEnvironment = try RuntimeEnvironment.load(process: [:], directory: second)
    #expect(firstEnvironment["SMTP_HOST"] == "relay-one.example")
    #expect(secondEnvironment["SMTP_HOST"] == "relay-two.example")
}

@Test func runtimeEnvironmentRejectsMalformedAndDuplicateEntries() throws {
    #expect(throws: RobinError.self) {
        try RuntimeEnvironment.parse("SMTP_HOST=first.example\nSMTP_HOST=second.example")
    }
    #expect(throws: RobinError.self) {
        try RuntimeEnvironment.parse("SMTP_PASSWORD=secret\ninvalid entry")
    }
}

@Test func missingExplicitEnvironmentFileFailsClearly() {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    #expect(throws: RobinError.self) {
        try RuntimeEnvironment.load(process: ["ROBIN_ENV_FILE": "missing.env"], directory: directory)
    }
}
