import Foundation

enum RequestLogContext {
    @TaskLocal static var currentID: String?

    static func write(requestID: String, method: String, route: String, status: Int, durationMS: UInt64) {
        let outcome = status < 400 ? "success" : status < 500 ? "client_error" : "server_error"
        let record = RequestLogRecord(requestID: requestID, method: method, route: route,
            status: status, durationMS: durationMS, outcome: outcome)
        guard let encoded = try? JSONEncoder().encode(record) else { return }
        FileHandle.standardOutput.write(encoded + Data([0x0a]))
    }
}

private struct RequestLogRecord: Encodable {
    let requestID: String
    let method: String
    let route: String
    let status: Int
    let durationMS: UInt64
    let outcome: String

    enum CodingKeys: String, CodingKey {
        case requestID = "request_id"
        case method, route, status, outcome
        case durationMS = "duration_ms"
    }
}
