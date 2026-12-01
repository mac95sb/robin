import Foundation
import Testing
@testable import Robin

@Suite("Mail")
struct MailTests {
    @Test func developmentMailboxRetainsHeadersAndPlainAndHTMLBodies() async throws {
        let recipient = try EmailAddress("reader@example.test")
        let replyTo = try EmailAddress("writer@example.test")
        let subject = "Fieldnotes mail \(UUID().uuidString)"
        let mail = Mail()

        try await mail.send(to: recipient, replyTo: replyTo, subject: subject,
            text: "Read this guide", html: "<p>Read this guide</p>")

        let messages = await DevelopmentMailbox.shared.all()
        let message = try #require(messages.last { $0.subject == subject })
        #expect(message.from.description == "editor@example.test")
        #expect(message.to == recipient)
        #expect(message.replyTo == replyTo)
        #expect(message.text == "Read this guide")
        #expect(message.html == "<p>Read this guide</p>")

        let serialized = String(decoding: MIMEMessage.serialize(message), as: UTF8.self)
        #expect(serialized.contains("From: editor@example.test"))
        #expect(serialized.contains("To: reader@example.test"))
        #expect(serialized.contains("Reply-To: writer@example.test"))
        #expect(serialized.contains("multipart/alternative"))
        #expect(serialized.contains("Content-Type: text/plain; charset=utf-8"))
        #expect(serialized.contains("Content-Type: text/html; charset=utf-8"))
        #expect(serialized.contains("Date:"))
    }

    @Test func messageRejectsHeaderInjectionAndOversizedSubject() throws {
        let address = try EmailAddress("editor@example.test")
        #expect(throws: RobinError.self) {
            try MailMessage(from: address, to: address, subject: "Hello\r\nBcc: stranger@example.test",
                text: "Body", html: "<p>Body</p>")
        }
        #expect(throws: RobinError.self) {
            try MailMessage(from: address, to: address, subject: String(repeating: "x", count: 501),
                text: "Body", html: "<p>Body</p>")
        }
    }

    @Test func authenticatedCredentialsCannotUsePlainSMTP() async throws {
        let sender = try EmailAddress("editor@example.test")
        let configuration = SMTPConfiguration(host: "localhost", port: 25, security: .plain,
            credentials: .init(username: "user", password: "secret"), defaultSender: sender)
        #expect(throws: SMTPError.credentialsRequireTLS) {
            try SMTPEmailSender(configuration: configuration)
        }
    }
}
