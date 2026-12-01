import Foundation

/// An HTTP method supported by a typed API route.
public enum APIHTTPMethod: String, CaseIterable, Codable, Equatable, Sendable {
    case get = "GET"
    case post = "POST"
    case put = "PUT"
    case delete = "DELETE"
}

/// A typed JSON endpoint registered by a `Website`.
public struct APIRoute: Sendable {
    /// The absolute site-relative route pattern, optionally containing `{name}` segments.
    public let path: String
    /// The HTTP method accepted by this route.
    public let method: APIHTTPMethod
    /// The authentication requirement for this route.
    public let access: Access
    private let handle: @Sendable (Data, Request) async throws -> Data

    /// Creates a JSON endpoint with a typed request body and response.
    /// - Parameters:
    ///   - method: The HTTP method accepted by this route.
    ///   - path: The absolute site-relative route pattern.
    ///   - access: Whether the endpoint is public or requires a signed-in member.
    ///   - handler: The operation that receives the decoded body and request context.
    public init<Body, Response>(
        _ method: APIHTTPMethod,
        path: String,
        access: Access = .anonymous,
        handler: @escaping @Sendable (Body, Request) async throws -> Response
    ) where Body: Decodable & Sendable, Response: Encodable & Sendable {
        self.method = method
        self.path = path
        self.access = access
        handle = { data, request in
            let body: Body
            do { body = try JSONDecoder().decode(Body.self, from: data.isEmpty ? Data("{}".utf8) : data) }
            catch { throw APIError(status: 422, code: "invalid_body", message: "The JSON request could not be decoded.") }
            do { return try JSONEncoder.sorted.encode(try await handler(body, request)) }
            catch let error as APIError { throw error }
            catch { throw APIError(status: 500, code: "internal_error", message: "The request could not be completed.") }
        }
    }

    func invoke(_ data: Data, request: Request) async throws -> Data { try await handle(data, request) }

    func pathParameters(for path: String) -> [String: String]? {
        let pattern = self.path.split(separator: "/", omittingEmptySubsequences: true)
        let actual = path.split(separator: "/", omittingEmptySubsequences: true)
        guard pattern.count == actual.count else { return nil }
        var parameters: [String: String] = [:]
        for (expected, supplied) in zip(pattern, actual) {
            let segment = String(expected)
            if segment.hasPrefix("{") && segment.hasSuffix("}") {
                let name = String(segment.dropFirst().dropLast())
                guard !name.isEmpty, let decoded = String(supplied).removingPercentEncoding, !decoded.isEmpty else { return nil }
                parameters[name] = decoded
            } else if segment != supplied { return nil }
        }
        return parameters
    }
}

/// A structured error returned by a JSON API route.
public struct APIError: Error, Sendable {
    /// The HTTP status code for the error response.
    public let status: Int
    /// A stable machine-readable error code.
    public let code: String
    /// A safe message suitable for the API client.
    public let message: String
    /// Optional field-specific validation messages.
    public let fields: [String: String]?
    /// Creates an API error response.
    public init(status: Int, code: String, message: String, fields: [String: String]? = nil) {
        self.status = status; self.code = code; self.message = message; self.fields = fields
    }
}

private extension JSONEncoder {
    static var sorted: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}

extension Website {
    public var apiRoutes: [APIRoute] { [] }
}

extension APIRoute {
    static func validate(_ routes: [APIRoute], pages: [any Page]) throws {
        var identities = Set<String>()
        let pagePaths = Set(pages.map { $0.routePath.description })
        for route in routes {
            guard route.path.hasPrefix("/"), !route.path.hasSuffix("/"), !route.path.contains("//"),
                  !route.path.contains("?"), !route.path.contains("#"), !route.path.hasPrefix("/_web/") else {
                throw RobinError.invalidRoute("Invalid JSON API path '\(route.path)'")
            }
            for segment in route.path.split(separator: "/") where segment.contains("{") || segment.contains("}") {
                let name = segment.hasPrefix("{") && segment.hasSuffix("}") ? segment.dropFirst().dropLast() : Substring()
                guard !name.isEmpty, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else {
                    throw RobinError.invalidRoute("Invalid path parameter in JSON API route '\(route.path)'")
                }
            }
            var parameterNames = Set<String>()
            let routeShape = route.path.split(separator: "/").map { segment -> String in
                if segment.hasPrefix("{") && segment.hasSuffix("}") {
                    let name = String(segment.dropFirst().dropLast())
                    guard parameterNames.insert(name).inserted else { return "<duplicate>" }
                    return "{}"
                }
                return String(segment)
            }.joined(separator: "/")
            guard !routeShape.contains("<duplicate>") else { throw RobinError.invalidRoute("Duplicate path parameter in JSON API route '\(route.path)'") }
            let identity = route.method.rawValue + " /" + routeShape
            guard identities.insert(identity).inserted else { throw RobinError.invalidRoute("Duplicate JSON API route '\(identity)'") }
            guard !pagePaths.contains(where: { route.pathParameters(for: $0) != nil }) else { throw RobinError.invalidRoute("JSON API route '\(route.path)' conflicts with a page") }
        }
    }
}
