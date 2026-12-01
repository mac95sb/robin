import Foundation

enum MIMEMessage {
    static func serialize(_ message: MailMessage) -> Data {
        let boundary = "robin-\(message.id.replacingOccurrences(of: "-", with: ""))"
        let subject = Data(message.subject.utf8).base64EncodedString()
        let text = encoded(message.text)
        let html = encoded(message.html)
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = TimeZone(secondsFromGMT: 0)
        date.dateFormat = "EEE, dd MMM yyyy HH:mm:ss Z"
        var headers = [
            "Message-ID: <\(message.id)@robin.local>",
            "Date: \(date.string(from: message.receivedAt))",
            "From: \(message.from.description)",
            "To: \(message.to.description)",
        ]
        if let replyTo = message.replyTo { headers.append("Reply-To: \(replyTo.description)") }
        headers += [
            "Subject: =?UTF-8?B?\(subject)?=",
            "MIME-Version: 1.0",
            "Content-Type: multipart/alternative; boundary=\"\(boundary)\"",
            "",
            "--\(boundary)",
            "Content-Type: text/plain; charset=utf-8",
            "Content-Transfer-Encoding: base64",
            "",
            text,
            "--\(boundary)",
            "Content-Type: text/html; charset=utf-8",
            "Content-Transfer-Encoding: base64",
            "",
            html,
            "--\(boundary)--",
        ]
        return Data(headers.joined(separator: "\r\n").utf8)
    }

    private static func encoded(_ text: String) -> String {
        Data(text.utf8).base64EncodedString(options: .lineLength76Characters)
            .replacingOccurrences(of: "\n", with: "\r\n")
    }
}
