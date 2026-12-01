import Foundation

enum RequestOrigin {
    static func matches(_ value: String?, siteOrigin: URL) -> Bool {
        guard let value, let candidate = URL(string: value), candidate.user == nil, candidate.password == nil,
              candidate.path.isEmpty || candidate.path == "/", candidate.query == nil, candidate.fragment == nil,
              candidate.scheme == siteOrigin.scheme,
              candidate.host?.lowercased() == siteOrigin.host?.lowercased() else { return false }
        return candidate.port == siteOrigin.port
    }

    static func matchesWhenPresent(_ value: String?, siteOrigin: URL) -> Bool {
        guard let value, value != "null" else { return true }
        return matches(value, siteOrigin: siteOrigin)
    }
}
