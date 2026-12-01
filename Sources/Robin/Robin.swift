import Foundation
import Yams
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// A Swift framework for publishing server-rendered sites and small web applications.
public enum Robin {
    /// The public framework version implemented by this package.
    public static let version = "1.0.0"
}

/// Builds a component tree from values and control flow in a view closure.
@resultBuilder
public enum ViewBuilder {
    public static func buildBlock(_ components: any Component...) -> ComponentGroup { .init(components) }
    public static func buildOptional(_ component: (any Component)?) -> any Component { component ?? Empty() }
    public static func buildEither(first component: any Component) -> any Component { component }
    public static func buildEither(second component: any Component) -> any Component { component }
    public static func buildArray(_ components: [any Component]) -> ComponentGroup { .init(components) }
    public static func buildExpression<C: Component>(_ component: C) -> any Component { component }
    public static func buildExpression(_ expression: String) -> any Component { Text(expression) }
}

/// A value that renders safe HTML. App-provided text and attributes are escaped by the renderer.
public protocol Component {
    associatedtype Body: Component
    @ViewBuilder var body: Body { get }
    func render(into context: RenderContext) -> String
}

/// Declares whether a component can be rendered safely during static export.
public enum StaticExportBehavior: Sendable {
    /// The component produces deterministic output from its stored values.
    case deterministic
    /// The component depends on request-time behavior and must stay live.
    case requestTime(String)
}

/// Opts a custom component into static export after declaring its dependencies.
public protocol StaticExportProviding {
    var staticExportBehavior: StaticExportBehavior { get }
}

extension Component {
    /// The default empty body for leaf components.
    public var body: Empty { Empty() }
    /// Renders this component with request-specific values.
    public func render(into context: RenderContext) -> String { body.render(into: context) }
    /// Renders this component without request-specific values.
    public func render() -> String { render(into: .init()) }
    /// Describes whether this component can be included in a static export.
    public var staticExportBehavior: StaticExportBehavior {
        (self as? any StaticExportProviding)?.staticExportBehavior
            ?? .requestTime("a custom component has not declared deterministic output")
    }
}

/// Validation requirements attached to a form field.
public enum FieldRule: Sendable { case email, trimmed, length(ClosedRange<Int>), member(of: any CollectionMarker) }

/// A string collection that can be used to validate membership in a set of allowed values.
public protocol CollectionMarker: Sendable { func contains(_ value: String) -> Bool }

/// A `CollectionMarker` backed by a fixed set of strings.
public struct StringCollection: CollectionMarker {
    let values: Set<String>
    public init(_ values: Set<String>) { self.values = values }
    public func contains(_ value: String) -> Bool { values.contains(value) }
}

/// A named, account-scoped set whose elements are stored in Robin's SQLite database.
public struct AccountSet<Element: Codable & Hashable & Sendable>: Sendable {
    /// The stable name used to distinguish this set from other sets.
    public let name: String
    /// Creates an account set with a stable, nonempty name.
    public init(_ name: String) { precondition(!name.isEmpty && name == name.trimmingCharacters(in: .whitespacesAndNewlines)); self.name = name }
}

/// A value type that can be initialized empty when a form has no submitted value.
public protocol FormValue { static var empty: Self { get } }
extension String: FormValue { public static var empty: String { "" } }
extension EmailAddress: FormValue { public static var empty: EmailAddress { EmailAddress(unchecked: "") } }
extension Slug: FormValue { public static var empty: Slug { try! Slug("invalid") } }
extension Optional: FormValue where Wrapped == String { public static var empty: String? { nil } }

/// Stores a form value together with validation rules used when decoding a submission.
@propertyWrapper
public struct Field<Value: FormValue> {
    /// The value supplied by the form model.
    public var wrappedValue: Value
    /// The validation rules applied to this value during form submission.
    public let rules: [FieldRule]
    /// Creates a field with no validation rules.
    public init(wrappedValue: Value) { self.wrappedValue = wrappedValue; rules = [] }
    /// Creates an empty field with the given validation rules.
    public init(_ rules: FieldRule...) { wrappedValue = .empty; self.rules = rules }
    /// Creates a field with an initial value and validation rules.
    public init(wrappedValue: Value, _ rules: FieldRule...) { self.wrappedValue = wrappedValue; self.rules = rules }
}
extension Field: Sendable where Value: Sendable {}
extension Field: Codable where Value: Codable {
    public init(from decoder: Decoder) throws {
        wrappedValue = try Value(from: decoder)
        rules = []
    }
    public func encode(to encoder: Encoder) throws { try wrappedValue.encode(to: encoder) }
}

/// A typed input model for a native POST form.
public protocol FormInput: Codable, Sendable { init() }

/// Exposes a form input's fields through typed key paths inside a `Form` builder.
@dynamicMemberLookup
public struct FormFields<Input> {
    fileprivate let input: Input
    /// Reads a property from the input model using its key path.
    public subscript<Value>(dynamicMember keyPath: KeyPath<Input, Value>) -> Value { input[keyPath: keyPath] }
}

/// A typed description of a server-side form action.
public struct Action<Input: FormInput> {
    /// The action property name used in the form submission route.
    public let name: String
    fileprivate let ownerPath: String?
    fileprivate let builtinRedirectPath: String?
    fileprivate init(_ name: String, redirectPath: String? = nil) { self.name = name; ownerPath = nil; builtinRedirectPath = redirectPath }
    fileprivate init(ownerPath: String, rateLimit: RateLimit?, handler: @escaping @Sendable (Input, Request) async throws -> Redirect) {
        self.init(ownerPath: ownerPath, name: String(reflecting: Input.self).split(separator: ".").last.map(String.init)?.lowercased() ?? "action", rateLimit: rateLimit, handler: handler)
    }
    fileprivate init(ownerPath: String, name: String, rateLimit: RateLimit?, handler: @escaping @Sendable (Input, Request) async throws -> Redirect) {
        self.name = name
        self.ownerPath = ownerPath
        builtinRedirectPath = nil
        ActionRegistry.shared.register(.init(path: ownerPath + (ownerPath == "/" ? "" : "/") + "_actions/" + name, rateLimit: rateLimit) { values, request in
            let input = try FormInputDecoder.decode(Input.self, values: values)
            return try await handler(input, request)
        })
    }
}
extension Action: Sendable {}

/// A built-in request limit for contact and email authentication actions.
public enum RateLimit: Sendable {
    /// Allows up to five accepted contact messages per address per hour.
    case contact
    /// Allows up to five sign-in or sign-up requests per address per 15 minutes.
    case authentication

    var maximum: Int { switch self { case .contact: 5; case .authentication: 5 } }
    var interval: TimeInterval { switch self { case .contact: 3_600; case .authentication: 900 } }
}

/// A redirect returned by a form action after it completes.
public struct Redirect: Sendable {
    /// The site-relative destination path.
    public let path: String
    /// An optional one-time notice displayed at the destination.
    public let notice: String?
    /// Creates a redirect to a fixed page type.
    public init<P: Page>(to page: P.Type, notice: String? = nil) { path = page.path; self.notice = notice }
    /// Creates a redirect to a page instance, including instance-specific routes.
    public init<P: Page>(to page: P, notice: String? = nil) { path = page.path.description; self.notice = notice }
}

/// Reads public app settings from the process environment.
public struct Settings: Sendable {
    private let environment: [String: String]

    /// Creates a settings reader.
    public init() { environment = ProcessInfo.processInfo.environment }

    init(environment: [String: String]) { self.environment = environment }

    /// Returns an email setting, using the development address when the value is missing or invalid.
    public func email(_ key: String) -> EmailAddress { (try? EmailAddress(environment[key] ?? "editor@example.test")) ?? .empty }
}

/// Sends email through the configured mail transport.
public struct Mail: Sendable {
    private let from: EmailAddress
    private let transport: any MailTransport

    /// Creates a mail service that captures messages in the development inbox.
    public init() {
        from = EmailAddress(unchecked: "editor@example.test")
        transport = DevelopmentMailbox.shared
    }

    /// Creates a mail service with an explicit sender and transport.
    public init(from: EmailAddress, transport: any MailTransport) {
        self.from = from
        self.transport = transport
    }

    /// Delivers an email. If no HTML body is supplied, Robin creates a safe plain-text preview.
    public func send(to: EmailAddress, replyTo: EmailAddress? = nil, subject: String, text: String, html: String? = nil) async throws {
        let safeHTML = html ?? "<pre>\(Text.escape(text))</pre>"
        let message = try MailMessage(from: from, to: to, replyTo: replyTo, subject: subject, text: text, html: safeHTML)
        do { try await transport.send(message) }
        catch { throw MailDeliveryFailure() }
    }
}

/// A transport-neutral email delivered by Robin.
public struct MailMessage: Sendable, Equatable {
    public let id: String
    public let from: EmailAddress
    public let to: EmailAddress
    public let replyTo: EmailAddress?
    public let subject: String
    public let text: String
    public let html: String
    public let receivedAt: Date

    public init(id: String = UUID().uuidString, from: EmailAddress, to: EmailAddress, replyTo: EmailAddress? = nil, subject: String, text: String, html: String, receivedAt: Date = .now) throws {
        guard !id.isEmpty, id.utf8.count <= 64,
              id.utf8.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || [45, 46, 95].contains($0) }),
              subject.utf8.count <= 500,
              !subject.unicodeScalars.contains(where: { $0.value == 13 || $0.value == 10 }) else { throw RobinError.io("Invalid email message header") }
        self.id = id; self.from = from; self.to = to; self.replyTo = replyTo
        self.subject = subject; self.text = text; self.html = html; self.receivedAt = receivedAt
    }
}

/// An email transport. Supply a different implementation to preview, test, or deliver mail.
public protocol MailTransport: Sendable {
    /// Delivers the message once. A failure does not trigger an automatic retry.
    func send(_ message: MailMessage) async throws
}

struct MailDeliveryFailure: Error, Sendable {}

actor DevelopmentMailbox: MailTransport {
    static let shared = DevelopmentMailbox()
    private var messages: [MailMessage] = []
    func send(_ message: MailMessage) { messages.append(message); if messages.count > 100 { messages.removeFirst(messages.count - 100) } }
    func all() -> [MailMessage] { messages }
}

/// The services and account identity available to a signed-in action or loader.
public struct MemberRequest: Sendable {
    /// The verified account identifier for this request.
    public let accountID: String
    /// The mail service available to this request.
    public let mail: Mail
    /// The environment settings available to this request.
    public let settings: Settings
    /// The account database backing member storage, when available.
    public let database: AccountDatabase?
    /// Creates the member-scoped request context.
    public init(accountID: String = "", mail: Mail = .init(), settings: Settings = .init(), database: AccountDatabase? = nil) { self.accountID = accountID; self.mail = mail; self.settings = settings; self.database = database }
    /// Provides access to the named set for the verified account.
    public subscript<Element>(set: AccountSet<Element>) -> AccountSetAccess<Element> where Element: Codable & Hashable & Sendable { .init(accountID: accountID, collection: set.name, database: database) }
}

/// Reads and writes an account set within the current member's scope.
public struct AccountSetAccess<Element: Codable & Hashable & Sendable> {
    private let accountID: String
    private let collection: String
    private let database: AccountDatabase?
    fileprivate init(accountID: String, collection: String, database: AccountDatabase?) { self.accountID = accountID; self.collection = collection; self.database = database }
    /// Inserts a value. Repeated inserts of the same value are idempotent.
    public func insert(_ value: Element) async throws {
        guard !accountID.isEmpty, let database else { throw RobinError.io("Account storage is unavailable outside an authenticated database request") }
        let data = try JSONEncoder().encode(value)
        guard let encoded = String(data: data, encoding: .utf8) else { throw RobinError.io("Could not encode the account set value") }
        try await database.insert(accountID: accountID, collection: collection, codec: String(reflecting: Element.self), element: encoded)
    }
    /// Returns all values stored in this account set.
    public func values() async throws -> Set<Element> {
        guard !accountID.isEmpty, let database else { throw RobinError.io("Account storage is unavailable outside an authenticated database request") }
        let values = try await database.values(accountID: accountID, collection: collection, codec: String(reflecting: Element.self))
        return try Set(values.map { try JSONDecoder().decode(Element.self, from: Data($0.utf8)) })
    }
}

/// The typed context passed to page actions and API handlers.
public struct Request: Sendable {
    /// The authentication helpers for this request.
    public let auth: RequestAuth
    /// The mail service available to the request.
    public let mail: Mail
    /// The environment settings available to the request.
    public let settings: Settings
    /// The verified member context, if the request is authenticated.
    public let member: MemberRequest
    /// The HTTP method.
    public let method: String
    /// The normalized site-relative request path.
    public let path: String
    /// Values captured from path placeholders.
    public let pathParameters: [String: String]
    /// Query parameter values, preserving repeated values.
    public let queryParameters: [String: [String]]
    /// Creates a request context for a route handler.
    public init(auth: RequestAuth = .init(), mail: Mail = .init(), settings: Settings = .init(), member: MemberRequest = .init(), method: String = "GET", path: String = "/", pathParameters: [String: String] = [:], queryParameters: [String: [String]] = [:]) {
        self.auth = auth; self.mail = mail; self.settings = settings; self.member = member
        self.method = method; self.path = path; self.pathParameters = pathParameters; self.queryParameters = queryParameters
    }

    /// Reads one query value and converts it to the requested type.
    ///
    /// Returns `nil` when the parameter is absent and throws a 422 API error when it is repeated or malformed.
    public func query<Value: LosslessStringConvertible>(_ name: String, as type: Value.Type = Value.self) throws -> Value? {
        guard let values = queryParameters[name] else { return nil }
        guard values.count == 1, let value = Value(values[0]) else {
            throw APIError(status: 422, code: "invalid_query", message: "A query parameter is malformed.", fields: [name: "Provide one valid value."])
        }
        return value
    }
}

extension Request {
    public subscript<Element>(set: AccountSet<Element>) -> AccountSetAccess<Element> where Element: Codable & Hashable & Sendable { member[set] }
}

/// Authentication helpers scoped to one browser request.
public struct RequestAuth: Sendable {
    private let database: AccountDatabase?
    private let browserToken: String?
    private let now: @Sendable () -> Date
    /// Creates an unauthenticated request context.
    public init() { database = nil; browserToken = nil; now = { .now } }
    init(database: AccountDatabase?, browserToken: String?, now: @escaping @Sendable () -> Date = { .now }) {
        self.database = database; self.browserToken = browserToken; self.now = now
    }
    /// Checks the browser-bound email confirmation challenge for this request.
    public func emailChallenge() async throws -> EmailChallenge {
        guard let database, let browserToken else { return .init(isValid: false) }
        return try await database.challenge(browserDigest: TokenCrypto.digest(browserToken), now: now()) ?? .init(isValid: false)
    }
    func redeem(_ challenge: EmailChallenge, sessionToken: String, now override: Date? = nil) async throws -> String? {
        guard challenge.isValid, let database, let id = challenge.id, let browserDigest = challenge.browserDigest else { return nil }
        let now = override ?? self.now()
        return try await database.redeemChallenge(id: id, browserDigest: browserDigest, sessionDigest: TokenCrypto.digest(sessionToken), now: now, sessionExpiresAt: now.addingTimeInterval(30 * 24 * 60 * 60))
    }
}

/// The result of checking a staged email challenge.
public struct EmailChallenge: Sendable {
    /// Whether the challenge is valid for the current browser and request.
    public let isValid: Bool
    let id: String?
    let purpose: String?
    let normalizedEmail: String?
    let displayEmail: String?
    let browserDigest: Data?
    public init(isValid: Bool) { self.isValid = isValid; id = nil; purpose = nil; normalizedEmail = nil; displayEmail = nil; browserDigest = nil }
    init(isValid: Bool, id: String, purpose: String, normalizedEmail: String, displayEmail: String, browserDigest: Data) {
        self.isValid = isValid; self.id = id; self.purpose = purpose; self.normalizedEmail = normalizedEmail; self.displayEmail = displayEmail; self.browserDigest = browserDigest
    }
}

/// Loads a value for each request and exposes it only while that request renders.
@propertyWrapper
public struct Loaded<Value: LoadedValue> {
    private let loader: (Request) async throws -> Value
    private let identifier = UUID().uuidString
    /// Creates a loader that receives the complete request context.
    public init(_ loader: @escaping (Request) async throws -> Value) { self.loader = loader }
    /// Creates a loader that receives only the member-scoped context.
    public init(_ loader: @escaping (MemberRequest) async throws -> Value) { self.loader = { request in try await loader(request.member) } }
    /// The value loaded for the current request, or `Value.empty` outside rendering.
    public var wrappedValue: Value { LoadedScope.values[identifier] as? Value ?? Value.empty }
    /// Resolves this loader for a request without sharing its result with other requests.
    public func load(for request: Request) async throws -> Value { try await loader(request) }
}

protocol AnyLoaded {
    func loadAny(for request: Request) async throws -> (String, any Sendable)
}

extension Loaded: AnyLoaded {
    func loadAny(for request: Request) async throws -> (String, any Sendable) { (identifier, try await loader(request)) }
}

enum LoadedScope {
    @TaskLocal static var values: [String: any Sendable] = [:]
}

/// Supplies an empty fallback for values stored by `@Loaded`.
public protocol LoadedValue: Sendable { static var empty: Self { get } }
extension Set: LoadedValue where Element: Hashable { public static var empty: Set<Element> { [] } }
extension EmailChallenge: LoadedValue { public static var empty: EmailChallenge { .init(isValid: false) } }

/// Configures the built-in email-link sign-in and sign-up pages.
public struct Auth: Sendable {
    let afterRequestPath: String?
    let confirmationPath: String?
    let afterVerificationPath: String?
    public init() { afterRequestPath = nil; confirmationPath = nil; afterVerificationPath = nil }
    private init(afterRequest: String, confirmation: String, afterVerification: String) {
        afterRequestPath = afterRequest; confirmationPath = confirmation; afterVerificationPath = afterVerification
    }
    public static func magicLinks<P: Page, C: Page, D: Page>(afterRequest: P.Type, confirmation: C.Type, afterVerification: D.Type) -> Auth {
        .init(afterRequest: P.path, confirmation: C.path, afterVerification: D.path)
    }
    public static var signUp: Action<CredentialInput> { .init("sign-up") }
    public static var signIn: Action<CredentialInput> { .init("sign-in") }
    public static func confirm(_ challenge: EmailChallenge) -> Action<EmptyInput> { .init("confirm") }
    public static func signOut<P: Page>(then page: P.Type) -> Action<EmptyInput> { .init("sign-out", redirectPath: P.path) }
}

/// The email field used by Robin's built-in sign-up and sign-in actions.
public struct CredentialInput: FormInput {
    @Field(.email) public var email: EmailAddress
    public init() {}
}
/// An input model for actions that do not accept submitted fields.
public struct EmptyInput: FormInput {
    /// Creates an empty action input.
    public init() {}
}

public extension Page {
    private static func registeredActionName<Input: FormInput>(_ input: Input.Type) -> String {
        GeneratedActionRegistry.name(owner: Self.self, input: Input.self)
            ?? (String(reflecting: Input.self).split(separator: ".").last.map(String.init)?.lowercased() ?? "action")
    }
    static func action<Input: FormInput>(_ input: Input.Type, rateLimit: RateLimit? = nil, handler: @escaping @Sendable (Input, Request) async throws -> Redirect) -> Action<Input> {
        .init(ownerPath: path, name: registeredActionName(input), rateLimit: rateLimit, handler: handler)
    }
    static func action<Input: FormInput>(_ input: Input.Type, rateLimit: RateLimit? = nil, handler: @escaping @Sendable (Input, MemberRequest) async throws -> Redirect) -> Action<Input> {
        .init(ownerPath: path, name: registeredActionName(input), rateLimit: rateLimit) { input, request in try await handler(input, request.member) }
    }
    static func action<Input: FormInput>(_ input: Input.Type, name: String, rateLimit: RateLimit? = nil, handler: @escaping @Sendable (Input, Request) async throws -> Redirect) -> Action<Input> {
        .init(ownerPath: path, name: name, rateLimit: rateLimit, handler: handler)
    }
    static func action<Input: FormInput>(_ input: Input.Type, name: String, rateLimit: RateLimit? = nil, handler: @escaping @Sendable (Input, MemberRequest) async throws -> Redirect) -> Action<Input> {
        .init(ownerPath: path, name: name, rateLimit: rateLimit) { input, request in try await handler(input, request.member) }
    }
}

/// Renders a native POST form tied to a typed `Action` and its input model.
public struct Form<ActionInput: FormInput, Content: Component>: Component, StaticExportProviding {
    let action: Action<ActionInput>
    let values: ActionInput
    let content: Content
    public init(_ action: Action<ActionInput>, values: ActionInput = ActionInput(), @ViewBuilder content: (FormFields<ActionInput>) -> Content) {
        self.action = action; self.values = values; self.content = content(.init(input: values))
    }
    public func render(into context: RenderContext) -> String {
        let target = action.ownerPath.map { $0 + ($0 == "/" ? "" : "/") + "_actions/" + action.name } ?? "/_web/actions/" + action.name
        let hidden = (try? JSONEncoder().encode(values)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: String] } ?? [:]
        let hiddenInputs = hidden.filter { !["email", "message"].contains($0.key) && !$0.value.isEmpty }.sorted { $0.key < $1.key }.map {
            "<input type=\"hidden\" name=\"\(Text.escape($0.key))\" value=\"\(Text.escape($0.value))\">"
        }.joined()
        let token = context.csrfToken.map { "<input type=\"hidden\" name=\"_csrf\" value=\"\(Text.escape($0))\">" } ?? ""
        let owner = context.currentRoute.map { "<input type=\"hidden\" name=\"_owner\" value=\"\(Text.escape($0))\">" } ?? ""
        let redirect = action.builtinRedirectPath.map { "<input type=\"hidden\" name=\"_redirect\" value=\"\(Text.escape($0))\">" } ?? ""
        let errors = context.fieldErrors.isEmpty ? "" : "<div role=\"alert\" class=\"form-errors\"><p>Check the fields below.</p><ul>\(context.fieldErrors.sorted { $0.key < $1.key }.map { "<li><a href=\"#field-\(Text.escape($0.key))\">\(Text.escape($0.value))</a></li>" }.joined())</ul></div>"
        return "<form method=\"post\" action=\"\(Text.escape(target))\">\(token)\(owner)\(redirect)\(hiddenInputs)\(errors)\(content.render(into: context))</form>"
    }
    public var staticExportBehavior: StaticExportBehavior { .requestTime("server form requires request-time tokens and submission state") }
}

/// Renders a labeled email input and any server-side validation error.
public struct EmailField<Value>: Component {
    let label: String
    public init(_ label: String, field: Value) { self.label = label }
    public func render(into context: RenderContext) -> String {
        let error = context.fieldErrors["email"]
        let describedBy = error == nil ? "" : " aria-invalid=\"true\" aria-describedby=\"error-email\""
        let value = context.fieldValues["email"].map { " value=\"\(Text.escape($0))\"" } ?? ""
        let message = error.map { "<span id=\"error-email\">\(Text.escape($0))</span>" } ?? ""
        return "<label for=\"field-email\">\(Text.escape(label))</label><input id=\"field-email\" type=\"email\" name=\"email\" autocomplete=\"email\" required\(describedBy)\(value)>\(message)"
    }
}
/// Renders a labeled message area and any server-side validation error.
public struct TextArea<Value>: Component {
    let label: String
    public init(_ label: String, field: Value) { self.label = label }
    public func render(into context: RenderContext) -> String {
        let error = context.fieldErrors["message"]
        let describedBy = error == nil ? "" : " aria-invalid=\"true\" aria-describedby=\"error-message\""
        let value = Text.escape(context.fieldValues["message"] ?? "")
        let message = error.map { "<span id=\"error-message\">\(Text.escape($0))</span>" } ?? ""
        return "<label for=\"field-message\">\(Text.escape(label))</label><textarea id=\"field-message\" name=\"message\" required\(describedBy)>\(value)</textarea>\(message)"
    }
}
/// Renders a submit button with the supplied accessible label.
public struct Submit: Component {
    let label: String
    public init(_ label: String) { self.label = label }
    public func render(into context: RenderContext) -> String { "<button type=\"submit\">\(Text.escape(label))</button>" }
}

/// Renders Markdown as escaped, semantic HTML.
public struct Markdown: Component, StaticExportProviding {
    let source: String
    public init(_ source: String) { self.source = source }
    public func render(into context: RenderContext) -> String { "<div>\(MarkdownParser.render(source, context: context))</div>" }
    public var staticExportBehavior: StaticExportBehavior { .deterministic }
}

/// A decoded Markdown document with its front matter and source body.
public struct MarkdownDocument<Fields> {
    /// The decoded front-matter values.
    public let fields: Fields
    /// The Markdown source following the front-matter block.
    public let body: String
    /// Creates a document from decoded fields and a Markdown body.
    public init(fields: Fields, body: String) { self.fields = fields; self.body = body }
}

/// Supplies typed fields and optional validation for a Markdown file's YAML front matter.
public protocol FrontMatter: Decodable, Sendable {
    /// Validates fields that cannot be expressed by decoding alone.
    func validate() throws
}

extension FrontMatter {
    public func validate() throws {}
}

/// A file-specific error found while loading a Markdown collection.
public enum MarkdownContentError: Error, Sendable, LocalizedError {
    case missingDirectory(String)
    case invalidFile(String, String)
    case duplicateSlug(String, String, String)

    public var errorDescription: String? {
        switch self {
        case let .missingDirectory(path): "Markdown directory not found: \(path)"
        case let .invalidFile(file, reason): "\(file): \(reason)"
        case let .duplicateSlug(slug, first, second): "Duplicate Markdown slug '\(slug)' in \(first) and \(second)"
        }
    }
}

/// Loads and validates a directory of Markdown files with typed YAML front matter.
public struct MarkdownCollection<Fields: FrontMatter> {
    private let id: KeyPath<Fields, Slug>
    private let loaded: Result<[MarkdownDocument<Fields>], MarkdownContentError>

    public init(_ directory: String, id: KeyPath<Fields, Slug>, bundle: Bundle = .main) {
        self.id = id
        let url = bundle.resourceURL?.appending(path: directory)
        loaded = Self.load(from: url, displayPath: directory, id: id)
    }

    /// Creates a collection from a directory, useful for generated content and validation tools.
    public init(directoryURL: URL, id: KeyPath<Fields, Slug>) {
        self.id = id
        loaded = Self.load(from: directoryURL, displayPath: directoryURL.path, id: id)
    }

    /// Parsed files in stable filename order. Call `validate()` before serving or exporting the site.
    public var documents: [MarkdownDocument<Fields>] { (try? loaded.get()) ?? [] }

    /// Reports missing files, invalid front matter, unsafe links, and duplicate slugs with filenames.
    public func validate() throws { _ = try loaded.get() }

    private static func load(from directory: URL?, displayPath: String, id: KeyPath<Fields, Slug>) -> Result<[MarkdownDocument<Fields>], MarkdownContentError> {
        do {
            guard let directory,
                  let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
                throw MarkdownContentError.missingDirectory(displayPath)
            }
            var documents: [MarkdownDocument<Fields>] = []
            var seen: [String: String] = [:]
            for url in files.filter({ $0.pathExtension.lowercased() == "md" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let file = url.lastPathComponent
                do {
                    let source = try String(contentsOf: url, encoding: .utf8)
                    let (frontMatter, body) = try Self.split(source, file: file)
                    let fields = try Self.decode(frontMatter, file: file)
                    try fields.validate()
                    if let unsafeLink = MarkdownParser.firstUnsafeLink(in: body) {
                        throw MarkdownContentError.invalidFile(file, "unsafe link target '\(unsafeLink)'")
                    }
                    let slug = fields[keyPath: id].description
                    if let firstFile = seen[slug] {
                        throw MarkdownContentError.duplicateSlug(slug, firstFile, file)
                    }
                    seen[slug] = file
                    documents.append(.init(fields: fields, body: body))
                } catch let error as MarkdownContentError {
                    throw error
                } catch {
                    throw MarkdownContentError.invalidFile(file, error.localizedDescription)
                }
            }
            return .success(documents)
        } catch let error as MarkdownContentError {
            return .failure(error)
        } catch {
            return .failure(.invalidFile(displayPath, error.localizedDescription))
        }
    }

    private static func split(_ source: String, file: String) throws -> (String, String) {
        let lines = source.components(separatedBy: .newlines)
        guard lines.first == "---",
              let end = lines.dropFirst().firstIndex(of: "---") else {
            throw MarkdownContentError.invalidFile(file, "expected YAML front matter between --- lines")
        }
        let frontMatter = lines[1..<end].joined(separator: "\n")
        let body = lines.dropFirst(end + 1).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (frontMatter, body)
    }

    private static func decode(_ source: String, file: String) throws -> Fields {
        do {
            return try YAMLDecoder().decode(Fields.self, from: source)
        } catch {
            if case let DecodingError.keyNotFound(key, _) = error {
                throw MarkdownContentError.invalidFile(file, "missing required field '\(key.stringValue)'")
            }
            throw MarkdownContentError.invalidFile(file, "invalid YAML front matter: \(error.localizedDescription)")
        }
    }
}

extension MarkdownCollection: @unchecked Sendable, CollectionMarker {
    public func contains(_ value: String) -> Bool { documents.contains { $0.fields[keyPath: id].description == value } }
}

/// Request-specific values used when rendering a component tree.
public struct RenderContext: Sendable {
    /// The CSRF token included in native forms.
    public let csrfToken: String?
    /// Values retained from a rejected form submission.
    public let fieldValues: [String: String]
    /// Field validation messages keyed by form field name.
    public let fieldErrors: [String: String]
    /// The one-time notice for the current response, if present.
    public let notice: String?
    /// The route currently being rendered.
    public let currentRoute: String?
    /// The origin used for links to routes that remain live after export.
    public let liveOrigin: URL?
    /// The routes that require the live application after export.
    public let liveRoutes: Set<String>
    /// Creates a rendering context with request and export values.
    public init(csrfToken: String? = nil, fieldValues: [String: String] = [:], fieldErrors: [String: String] = [:], notice: String? = nil, currentRoute: String? = nil, liveOrigin: URL? = nil, liveRoutes: Set<String> = []) {
        self.csrfToken = csrfToken; self.fieldValues = fieldValues; self.fieldErrors = fieldErrors; self.notice = notice; self.currentRoute = currentRoute
        self.liveOrigin = liveOrigin; self.liveRoutes = liveRoutes
    }

    func exportLink(_ value: String) -> String {
        guard let liveOrigin, value.hasPrefix("/"), !value.hasPrefix("//"),
              let source = URLComponents(string: value), liveRoutes.contains(source.path),
              var destination = URLComponents(url: liveOrigin.appending(path: source.path), resolvingAgainstBaseURL: false) else { return value }
        destination.query = source.query
        destination.fragment = source.fragment
        return destination.string ?? value
    }
}

/// A component that renders no HTML.
public struct Empty: Component, StaticExportProviding {
    public init() {}
    public func render(into context: RenderContext) -> String { "" }
    public var staticExportBehavior: StaticExportBehavior { .deterministic }
}

/// A sequence of components rendered in order.
public struct ComponentGroup: Component, StaticExportProviding {
    public let children: [any Component]
    public init(_ children: [any Component]) { self.children = children }
    public func render(into context: RenderContext) -> String { children.map { $0.render(into: context) }.joined() }
    public var staticExportBehavior: StaticExportBehavior { combinedExportBehavior(children) }
}

/// Renders text with HTML-sensitive characters escaped.
public struct Text: Component, StaticExportProviding {
    public let value: String
    public init(_ value: String) { self.value = value }
    public func render(into context: RenderContext) -> String { Self.escape(value) }
    public var staticExportBehavior: StaticExportBehavior { .deterministic }
    static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}

/// Groups child components in a `div`.
public struct Stack<Content: Component>: Component, StaticExportProviding {
    let content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }
    public func render(into context: RenderContext) -> String { "<div>\(content.render(into: context))</div>" }
    public var staticExportBehavior: StaticExportBehavior { content.staticExportBehavior }
}

/// Groups child components in a semantic `section` landmark.
public struct Section<Content: Component>: Component, StaticExportProviding {
    let content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }
    public func render(into context: RenderContext) -> String { "<section>\(content.render(into: context))</section>" }
    public var staticExportBehavior: StaticExportBehavior { content.staticExportBehavior }
}

/// Groups child components in a semantic `article` element.
public struct Article<Content: Component>: Component, StaticExportProviding {
    let content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }
    public func render(into context: RenderContext) -> String { "<article>\(content.render(into: context))</article>" }
    public var staticExportBehavior: StaticExportBehavior { content.staticExportBehavior }
}

/// Groups child components in a semantic `header` element.
public struct Header<Content: Component>: Component, StaticExportProviding {
    let content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }
    public func render(into context: RenderContext) -> String { "<header>\(content.render(into: context))</header>" }
    public var staticExportBehavior: StaticExportBehavior { content.staticExportBehavior }
}

/// Groups child components in the page's main content landmark.
public struct Main<Content: Component>: Component, StaticExportProviding {
    let content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }
    public func render(into context: RenderContext) -> String { "<main>\(content.render(into: context))</main>" }
    public var staticExportBehavior: StaticExportBehavior { content.staticExportBehavior }
}

/// Renders a labeled navigation landmark around its child components.
public struct Navigation<Content: Component>: Component, StaticExportProviding {
    let label: String
    let content: Content
    public init(label: String, @ViewBuilder content: () -> Content) { self.label = label; self.content = content() }
    public func render(into context: RenderContext) -> String { "<nav class=\"robin-navigation\" aria-label=\"\(Text.escape(label))\">\(content.render(into: context))</nav>" }
    public var staticExportBehavior: StaticExportBehavior { content.staticExportBehavior }
}

/// Renders text or child components inside a paragraph.
public struct Paragraph: Component, StaticExportProviding {
    let content: any Component
    public init(_ text: String) { content = Text(text) }
    public init<C: Component>(@ViewBuilder content: () -> C) { self.content = content() }
    public func render(into context: RenderContext) -> String { "<p>\(content.render(into: context))</p>" }
    public var staticExportBehavior: StaticExportBehavior { content.staticExportBehavior }
}

/// Renders an escaped heading at the requested HTML heading level.
public struct Heading: Component, StaticExportProviding {
    let text: String
    let level: Int
    public init(_ text: String, level: Int = 1) { self.text = text; self.level = min(max(level, 1), 6) }
    public func render(into context: RenderContext) -> String { "<h\(level)>\(Text.escape(text))</h\(level)>" }
    public var staticExportBehavior: StaticExportBehavior { .deterministic }
}

/// Links to a page type or page instance.
public struct Link<Destination>: Component, StaticExportProviding {
    private let content: any Component
    let destination: Destination
    public init(_ label: String, to destination: Destination) { content = Text(label); self.destination = destination }
    /// Creates a link whose entire child component tree is clickable.
    public init<C: Component>(to destination: Destination, @ViewBuilder content: () -> C) { self.content = content(); self.destination = destination }
    public func render(into context: RenderContext) -> String {
        let path = (destination as? any Page.Type)?.path ?? (destination as? any Page)?.routePath.description ?? "/"
        return "<a class=\"robin-link\" href=\"\(Text.escape(context.exportLink(path)))\">\(content.render(into: context))</a>"
    }
    public var staticExportBehavior: StaticExportBehavior { content.staticExportBehavior }
}

/// Renders a sequence as an unordered list using a component for each row.
public struct List<Data: Sequence, Content: Component>: Component, StaticExportProviding {
    let data: Data
    let row: (Data.Element) -> Content
    public init(_ data: Data, @ViewBuilder content: @escaping (Data.Element) -> Content) { self.data = data; self.row = content }
    public func render(into context: RenderContext) -> String { "<ul>" + data.map { "<li>\(row($0).render(into: context))</li>" }.joined() + "</ul>" }
    public var staticExportBehavior: StaticExportBehavior { combinedExportBehavior(data.map { row($0) }) }
}

/// Wraps child components as one list item when used in a list builder.
public struct ListItem<Content: Component>: Component, StaticExportProviding {
    let content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }
    public func render(into context: RenderContext) -> String { content.render(into: context) }
    public var staticExportBehavior: StaticExportBehavior { content.staticExportBehavior }
}

/// The small Lucide icon set used by Robin's built-in controls.
public enum LucideSymbol: Sendable, Equatable {
    /// A lowercase information mark in a circle.
    case info
    /// Three horizontal lines for a menu control.
    case menu
    /// A crescent moon for a dark appearance control.
    case moon
    /// A sun for a light appearance control.
    case sun
    /// A left chevron for previous-item navigation.
    case chevronLeft
    /// A right chevron for next-item navigation.
    case chevronRight
}

/// Renders a decorative Lucide SVG. Give its containing control an accessible label.
public struct LucideIcon: Component, StaticExportProviding {
    private let symbol: LucideSymbol
    private let size: Int

    /// Creates a decorative, stroked icon at the requested pixel size.
    public init(_ symbol: LucideSymbol, size: Int = 20) {
        self.symbol = symbol
        self.size = min(max(size, 8), 128)
    }

    public func render(into context: RenderContext) -> String {
        let drawing: String
        switch symbol {
        case .info: drawing = "<circle cx=\"12\" cy=\"12\" r=\"10\"/><path d=\"M12 16v-4m0-4h.01\"/>"
        case .menu: drawing = "<path d=\"M4 6h16M4 12h16M4 18h16\"/>"
        case .moon: drawing = "<path d=\"M20.985 12.486a9 9 0 1 1-9.473-9.472c.405-.022.617.46.402.803a6.5 6.5 0 0 0 8.268 8.268c.344-.215.825-.003.803.401\"/>"
        case .sun: drawing = "<circle cx=\"12\" cy=\"12\" r=\"4\"/><path d=\"M12 2v2m0 16v2M4.93 4.93l1.42 1.42m11.3 11.3 1.42 1.42M2 12h2m16 0h2M4.93 19.07l1.42-1.42m11.3-11.3 1.42-1.42\"/>"
        case .chevronLeft: drawing = "<path d=\"m15 18-6-6 6-6\"/>"
        case .chevronRight: drawing = "<path d=\"m9 18 6-6-6-6\"/>"
        }
        return "<svg aria-hidden=\"true\" focusable=\"false\" width=\"\(size)\" height=\"\(size)\" viewBox=\"0 0 24 24\" fill=\"none\" stroke=\"currentColor\" stroke-width=\"2\" stroke-linecap=\"round\" stroke-linejoin=\"round\">\(drawing)</svg>"
    }

    /// Icons are static SVG and can be exported as HTML.
    public var staticExportBehavior: StaticExportBehavior { .deterministic }
}

/// Renders content using the browser's native popover API.
private func popoverAnchorName(for id: String) -> String {
    let safeID = id.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") ? String($0) : "-" }.joined()
    return "--robin-popover-\(safeID)"
}

public struct Popover<Content: Component>: Component, StaticExportProviding {
    private let id: String
    private let content: Content

    /// Creates a popover whose contents are shown by a matching `PopoverTrigger`.
    public init(_ id: String, @ViewBuilder content: () -> Content) {
        self.id = id
        self.content = content()
    }

    public func render(into context: RenderContext) -> String {
        let anchor = popoverAnchorName(for: id)
        return "<div id=\"\(Text.escape(id))\" popover=\"auto\" data-robin-popover style=\"position:fixed;inset:auto;margin:0;max-height:calc(100dvh - 2rem);overflow:auto;position-anchor:\(anchor);position-area:bottom span-right;justify-self:start;align-self:start\" class=\"robin-popover\">\(content.render(into: context))</div>"
    }

    public var staticExportBehavior: StaticExportBehavior { content.staticExportBehavior }
}

/// A native button that opens or closes a `Popover` through `popovertarget`.
public struct PopoverTrigger: Component, StaticExportProviding {
    private let label: String
    private let target: String
    private let action: Action
    private let icon: LucideSymbol?

    /// Creates a native popover trigger. The browser handles it without JavaScript.
    public init(_ label: String, target: String, action: Action = .toggle, icon: LucideSymbol? = nil) {
        self.label = label
        self.target = target
        self.action = action
        self.icon = icon
    }

    public func render(into context: RenderContext) -> String {
        let labelHTML = icon.map { _ in " aria-label=\"\(Text.escape(label))\"" } ?? ""
        let contents = icon.map { LucideIcon($0).render(into: context) } ?? Text.escape(label)
        let anchor = popoverAnchorName(for: target)
        return "<button type=\"button\"\(labelHTML) data-robin-popover-trigger=\"\(Text.escape(target))\" style=\"anchor-name:\(anchor)\" popovertarget=\"\(Text.escape(target))\" popovertargetaction=\"\(action.rawValue)\" class=\"robin-popover-trigger\">\(contents)</button>"
    }

    public var staticExportBehavior: StaticExportBehavior { .deterministic }

    /// The native action applied to the target popover.
    public enum Action: String, Sendable {
        /// Opens a closed popover or closes an open one.
        case toggle
        /// Opens the popover if it is closed.
        case show
        /// Closes the popover if it is open.
        case hide
    }
}

/// Renders a browser-native disclosure using `<details>` and `<summary>`.
public struct Disclosure<Content: Component>: Component, StaticExportProviding {
    private let summary: String
    private let initiallyOpen: Bool
    private let content: Content

    /// Creates a disclosure that opens and closes without JavaScript.
    public init(_ summary: String, initiallyOpen: Bool = false, @ViewBuilder content: () -> Content) {
        self.summary = summary
        self.initiallyOpen = initiallyOpen
        self.content = content()
    }

    public func render(into context: RenderContext) -> String {
        let open = initiallyOpen ? " open" : ""
        return "<details class=\"robin-disclosure\"\(open)><summary>\(Text.escape(summary))</summary>\(content.render(into: context))</details>"
    }

    public var staticExportBehavior: StaticExportBehavior { content.staticExportBehavior }
}

/// Renders an accessible native modal dialog with a labeled heading.
public struct Dialog<Content: Component>: Component, StaticExportProviding {
    private let id: String
    private let title: String
    private let content: Content

    /// Creates a dialog opened by a matching `DialogTrigger`.
    public init(_ id: String, title: String, @ViewBuilder content: () -> Content) {
        self.id = id
        self.title = title
        self.content = content()
    }

    public func render(into context: RenderContext) -> String {
        let titleID = "\(id)-title"
        return "<dialog id=\"\(Text.escape(id))\" aria-labelledby=\"\(Text.escape(titleID))\" data-robin-dialog-dismiss class=\"robin-dialog\"><h2 id=\"\(Text.escape(titleID))\">\(Text.escape(title))</h2>\(content.render(into: context))</dialog>"
    }

    public var staticExportBehavior: StaticExportBehavior { content.staticExportBehavior }
}

/// A progressively enhanced button that opens a `Dialog` with `showModal()`.
public struct DialogTrigger: Component, StaticExportProviding {
    private let label: String
    private let target: String
    private let icon: LucideSymbol?

    /// Creates a dialog trigger. Robin hides it when JavaScript is unavailable.
    public init(_ label: String, target: String, icon: LucideSymbol? = nil) { self.label = label; self.target = target; self.icon = icon }

    public func render(into context: RenderContext) -> String {
        let labelAttribute = icon.map { _ in " aria-label=\"\(Text.escape(label))\"" } ?? ""
        let contents = icon.map { LucideIcon($0).render(into: context) } ?? Text.escape(label)
        return "<button type=\"button\"\(labelAttribute) data-robin-dialog-open=\"\(Text.escape(target))\" hidden class=\"robin-dialog-trigger\">\(contents)</button>"
    }

    public var staticExportBehavior: StaticExportBehavior { .deterministic }
}

/// Closes its containing dialog through the browser's native `method=dialog` form behavior.
public struct DialogClose: Component, StaticExportProviding {
    private let label: String
    /// Creates a native dialog close button.
    public init(_ label: String = "Close") { self.label = label }
    public func render(into context: RenderContext) -> String {
        "<form method=\"dialog\" class=\"robin-dialog-close\"><button type=\"submit\">\(Text.escape(label))</button></form>"
    }
    public var staticExportBehavior: StaticExportBehavior { .deterministic }
}

/// Marks a component tree as the shared layout for a site.
public struct SiteLayout<Content: Component>: Component, StaticExportProviding {
    let content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }
    public func render(into context: RenderContext) -> String { content.render(into: context) }
    public var staticExportBehavior: StaticExportBehavior { content.staticExportBehavior }
}

/// Renders a browser-enhanced checkbox bound to a Boolean value.
public struct Toggle: Component, StaticExportProviding {
    let label: String
    let isOn: Binding<Bool>
    let controlsColorScheme: Bool
    let icon: LucideSymbol?
    public init(_ label: String, isOn: Binding<Bool>, controlsColorScheme: Bool = false, icon: LucideSymbol? = nil) { self.label = label; self.isOn = isOn; self.controlsColorScheme = controlsColorScheme; self.icon = icon }
    public func render(into context: RenderContext) -> String {
        let state = isOn.clientKey.map { " data-robin-toggle=\"\(Text.escape($0))\"" } ?? " disabled"
        let persistence = isOn.storageKey.map { " data-robin-persist=\"\(Text.escape($0))\"" } ?? ""
        let colorScheme = controlsColorScheme ? " data-robin-color-scheme" : ""
        let checked = isOn.wrappedValue ? " checked" : ""
        let labelContent = icon == nil ? Text.escape(label) : "<span class=\"sr-only\">\(Text.escape(label))</span>"
        let icons: String
        if controlsColorScheme, icon != nil {
            icons = "<span aria-hidden=\"true\" class=\"robin-toggle-icons\"><span class=\"robin-theme-light\">\(LucideIcon(.sun).render(into: context))</span><span class=\"robin-theme-dark\">\(LucideIcon(.moon).render(into: context))</span></span>"
        } else if let icon {
            icons = LucideIcon(icon).render(into: context)
        } else {
            icons = ""
        }
        return "<label class=\"robin-enhancement\"><input type=\"checkbox\"\(state)\(persistence)\(colorScheme)\(checked)>\(labelContent)\(icons)</label>"
    }
    public var staticExportBehavior: StaticExportBehavior { .deterministic }
}

/// Renders the current one-time form notice with status semantics.
public struct Notice: Component, StaticExportProviding {
    public init() {}
    public func render(into context: RenderContext) -> String {
        context.notice.map { "<p role=\"status\">\(Text.escape($0))</p>" } ?? ""
    }
    public var staticExportBehavior: StaticExportBehavior { .requestTime("flash notices depend on the current request") }
}

private func combinedExportBehavior(_ components: [any Component]) -> StaticExportBehavior {
    for component in components {
        if case let .requestTime(reason) = component.staticExportBehavior { return .requestTime(reason) }
    }
    return .deterministic
}

/// A normalized site-relative route path.
public struct Path: Hashable, Sendable, CustomStringConvertible {
    public let description: String
    public init(_ segments: String...) { description = "/" + segments.joined(separator: "/").split(separator: "/").joined(separator: "/") }
    public func appending(_ segment: CustomStringConvertible) -> Path { Path((description + "/" + segment.description).split(separator: "/").map(String.init)) }
    private init(_ parts: [String]) { description = "/" + parts.joined(separator: "/") }
}

/// A validated lowercase slug used for content and route identifiers.
public struct Slug: Hashable, Codable, Sendable, CustomStringConvertible {
    public let description: String
    public init(_ value: String) throws {
        guard !value.isEmpty, value.range(of: "^[a-z0-9]+(?:-[a-z0-9]+)*$", options: .regularExpression) != nil else { throw RobinError.invalidSlug(value) }
        description = value
    }
    public init(from decoder: Decoder) throws { try self.init(decoder.singleValueContainer().decode(String.self)) }
    public func encode(to encoder: Encoder) throws { var box = encoder.singleValueContainer(); try box.encode(description) }
}

/// An input, route, or I/O error reported by Robin.
public enum RobinError: Error, Sendable { case invalidSlug(String), invalidRoute(String), io(String) }

extension RobinError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case let .invalidSlug(value): "Invalid slug '\(value)'"
        case let .invalidRoute(message), let .io(message): message
        }
    }
}

/// Site-wide metadata. Page values override fields they provide.
public struct Metadata: Sendable {
    /// The site's name, used in document titles and structured data.
    public var siteName: String?
    /// The page or site title.
    public var title: String?
    /// The rule for combining a page title with the site name.
    public var titlePattern: TitlePattern
    /// The description used by search and social previews.
    public var description: String?
    /// The document language tag.
    public var language: String?
    /// The canonical document URL.
    public var canonicalURL: URL?
    /// The image used for social previews.
    public var image: URL?
    /// Alternative text for the social preview image.
    public var imageAlt: String?
    /// The publisher identity used in metadata and structured data.
    public var publisher: Publisher?
    /// The author identity used in metadata and structured data.
    public var author: Author?
    /// The article publication date in ISO 8601 form.
    public var datePublished: String?
    /// The article modification date in ISO 8601 form.
    public var dateModified: String?
    /// Optional search indexing instructions.
    public var robots: Robots?
    /// The Open Graph page type.
    public var openGraphType: OpenGraphType?
    /// Schema.org records to emit or overlay on the page.
    public var structuredData: [StructuredData]
    /// Inherited fields to clear on this page instead of inheriting.
    public var clearing: Set<MetadataField>

    /// Creates site or page metadata. Non-`nil` page values override inherited values.
    public init(siteName: String? = nil, title: String? = nil, titlePattern: TitlePattern = .pageThenSite(separator: " · "), description: String? = nil, language: String? = nil, canonicalURL: URL? = nil, image: URL? = nil, imageAlt: String? = nil, publisher: Publisher? = nil, author: Author? = nil, datePublished: String? = nil, dateModified: String? = nil, robots: Robots? = nil, openGraphType: OpenGraphType? = nil, structuredData: [StructuredData] = [], clearing: Set<MetadataField> = []) {
        self.siteName = siteName; self.title = title; self.titlePattern = titlePattern; self.description = description
        self.language = language; self.canonicalURL = canonicalURL; self.image = image; self.imageAlt = imageAlt
        self.publisher = publisher; self.author = author; self.datePublished = datePublished; self.dateModified = dateModified
        self.robots = robots; self.openGraphType = openGraphType; self.structuredData = structuredData; self.clearing = clearing
    }
}

/// Optional metadata values that a page may explicitly clear instead of inheriting.
public enum MetadataField: String, Sendable, Hashable {
    case description, canonicalURL, image, imageAlt, publisher, author, datePublished, dateModified, robots
}

/// Controls how Robin combines a page title with the site name.
public enum TitlePattern: Sendable { case pageThenSite(separator: String) }
/// Identifies a publisher in document metadata.
public enum Publisher: Sendable, Equatable { case organization(String), person(String) }
/// Identifies an author in document metadata.
public enum Author: Sendable, Equatable { case organization(String), person(String) }
/// Controls whether a page may be indexed by search engines.
public enum Robots: Sendable, Equatable { case noIndex }
/// The Open Graph document type emitted for a page.
public enum OpenGraphType: Sendable, Equatable { case article, website }
/// Selects Schema.org structured data for a document.
public enum StructuredData: Sendable { case webSite, article(headline: String?, section: String?) }

/// The default theme with optional color overrides.
public struct Theme: Sendable {
    public var colors: ThemeColors
    public init(colors: ThemeColors = .init()) { self.colors = colors }
}

/// The adaptive colors used by Robin's semantic Tailwind tokens.
public struct ThemeColors: Sendable {
    public var canvas: AdaptiveColor
    public var surface: AdaptiveColor
    public var ink: AdaptiveColor
    public var muted: AdaptiveColor
    public var border: AdaptiveColor
    public var accent: AdaptiveColor
    public var onAccent: AdaptiveColor
    public init(
        canvas: AdaptiveColor = .adaptive(light: "#FFFFFF", dark: "#171717"),
        surface: AdaptiveColor = .adaptive(light: "#F5F5F5", dark: "#262626"),
        ink: AdaptiveColor = .adaptive(light: "#171717", dark: "#FAFAFA"),
        muted: AdaptiveColor = .adaptive(light: "#525252", dark: "#D4D4D4"),
        border: AdaptiveColor = .adaptive(light: "#737373", dark: "#A3A3A3"),
        accent: AdaptiveColor = .adaptive(light: "#1E40AF", dark: "#93C5FD"),
        onAccent: AdaptiveColor = .adaptive(light: "#FFFFFF", dark: "#171717")
    ) {
        self.canvas = canvas; self.surface = surface; self.ink = ink
        self.muted = muted; self.border = border; self.accent = accent; self.onAccent = onAccent
    }
}

/// A light and dark color pair expressed as six-digit hexadecimal values.
public struct AdaptiveColor: Sendable {
    public let light: String
    public let dark: String
    public static func adaptive(light: String, dark: String) -> AdaptiveColor { .init(light: light, dark: dark) }
}

/// A routable page. Fixed pages set `path`; instance pages can compute it from their data.
public protocol Page: Component, StaticExportProviding {
    /// The default route for a page type. Override it for a fixed page route.
    static var path: String { get }
    /// The route for this page value, including data-backed instance paths.
    var path: Path { get }
    /// Metadata values that override or clear the site defaults.
    var metadata: Metadata { get }
    /// The default access policy applied to instances of this page.
    static var access: Access { get }
    /// The access policy for this page value.
    var routeAccess: Access { get }
}

extension Page {
    public static var path: String { "/" + String(describing: Self.self).lowercased() }
    public var path: Path { Path(Self.path) }
    public var metadata: Metadata { Metadata() }
    public static var access: Access { .anonymous }
    public var routePath: Path { path }
    public var routeAccess: Access { Self.access }
    public var staticExportBehavior: StaticExportBehavior { body.staticExportBehavior }
}

/// The authentication requirement for a page or API route.
public enum Access: Sendable, Equatable { case anonymous, signedIn }

/// Route declarations are collected by a `Website` value.
/// Supplies the pages that a website makes available to visitors.
public protocol Routes {
    var pages: [any Page] { get }
}

/// Collects page values in a site's route declaration.
@resultBuilder
public enum RoutesBuilder {
    public static func buildBlock(_ pages: RouteList...) -> RouteList { .init(pages.flatMap(\.pages)) }
    public static func buildExpression<P: Page>(_ page: P) -> RouteList { .init([page]) }
    public static func buildExpression(_ pages: RouteList) -> RouteList { pages }
    public static func buildArray(_ pages: [RouteList]) -> RouteList { .init(pages.flatMap(\.pages)) }
}

/// The pages produced by a `RoutesBuilder` closure.
public struct RouteList: Routes {
    public let pages: [any Page]
    public init(_ pages: [any Page] = []) { self.pages = pages }
}

/// An application that can serve its registered pages with `swift run`.
public protocol Website: Sendable {
    associatedtype PageRoutes: Routes
    /// The defaults inherited by each page's document metadata.
    var metadata: Metadata { get }
    /// The site's adaptive colors.
    var theme: Theme { get }
    /// The built-in email-link authentication routes.
    var auth: Auth { get }
    /// The typed JSON API routes served by this website.
    var apiRoutes: [APIRoute] { get }
    /// The registered HTML pages.
    @RoutesBuilder var pages: PageRoutes { get }
    /// Performs application-specific validation before the server starts or exports.
    func validate() throws
    init()
    static func main() async throws
}

extension Website {
    public var theme: Theme { Theme() }
    public var auth: Auth { Auth() }
    public func validate() throws {}
    public static func main() async {
        do {
            let arguments = Array(ProcessInfo.processInfo.arguments.dropFirst())
            if arguments.first == "export" {
                try SiteExporter.export(Self(), arguments: Array(arguments.dropFirst()))
            } else {
                try await SiteServer(website: Self()).run()
            }
        } catch {
            FileHandle.standardError.write(Data("Robin: \(error.localizedDescription)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }
}

/// A validated email address used for accounts and mail headers.
public struct EmailAddress: Hashable, Codable, Sendable, CustomStringConvertible {
    public let description: String
    public init(_ address: String) throws {
        let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.count <= 254, value.range(of: "^[A-Z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Z0-9](?:[A-Z0-9-]{0,61}[A-Z0-9])?(?:\\.[A-Z0-9](?:[A-Z0-9-]{0,61}[A-Z0-9])?)+$", options: [.regularExpression, .caseInsensitive]) != nil else { throw RobinError.io("Invalid email address") }
        description = value
    }
    init(unchecked value: String) { description = value }
    public init(from decoder: Decoder) throws { try self.init(decoder.singleValueContainer().decode(String.self)) }
    public func encode(to encoder: Encoder) throws { var box = encoder.singleValueContainer(); try box.encode(description) }
}

/// A writable value projection that can be shared with a child component.
@propertyWrapper
public struct Binding<Value> {
    private let read: () -> Value
    private let write: (Value) -> Void
    public let clientKey: String?
    public let storageKey: String?
    public init(get: @escaping () -> Value, set: @escaping (Value) -> Void, clientKey: String? = nil, storageKey: String? = nil) { read = get; write = set; self.clientKey = clientKey; self.storageKey = storageKey }
    public init(projectedValue: Binding<Value>) { self = projectedValue }
    public static func constant(_ value: Value) -> Binding<Value> { .init(get: { value }, set: { _ in }) }
    public var wrappedValue: Value { get { read() } nonmutating set { write(newValue) } }
    public var projectedValue: Binding<Value> { self }
}

/// Owns a value and exposes a `Binding` for browser state enhancements.
@propertyWrapper
public struct State<Value> {
    public var wrappedValue: Value
    private let clientKey: String
    private let storageKey: String?
    public init(wrappedValue: Value) { self.wrappedValue = wrappedValue; clientKey = UUID().uuidString; storageKey = nil }
    public init(wrappedValue: Value, storage: StateStorage) {
        self.wrappedValue = wrappedValue
        if case let .local(key) = storage { clientKey = key; storageKey = key } else { clientKey = UUID().uuidString; storageKey = nil }
    }
    public var projectedValue: Binding<Value> { .init(get: { wrappedValue }, set: { _ in }, clientKey: clientKey, storageKey: storageKey) }
}

/// Selects where a `State` value is retained in the browser.
public enum StateStorage: Sendable { case local(String) }

/// Applies a binding passed into a child component as a property wrapper.
@propertyWrapper
public struct BindingProperty<Value> {
    private var binding: Binding<Value>
    public init(_ binding: Binding<Value>) { self.binding = binding }
    public var wrappedValue: Value { get { binding.wrappedValue } nonmutating set { binding.wrappedValue = newValue } }
    public var projectedValue: Binding<Value> { binding }
}

/// A semantic font family supported by Robin's Tailwind modifiers.
public enum Font: Sendable, Equatable { case display, body, mono }
/// A supported responsive font size.
public enum FontSize: String, Sendable, Equatable { case xl, fourXL }
/// A supported spacing scale value.
public enum Spacing: String, Sendable { case six = "6", twelve = "12" }
/// The direction used by a spacing modifier.
public enum Axis: Sendable, Equatable { case horizontal, vertical }
/// A responsive breakpoint used by a style modifier.
public enum Breakpoint: Sendable, Equatable { case medium }
/// An interaction state used by a style modifier.
public enum Interaction: Sendable { case hover }
/// A semantic color name supplied by `ThemeColors`.
public enum ColorToken: String, Sendable, Equatable { case accent, canvas, surface, ink, muted, border, onAccent = "on-accent" }
/// A named typography preset.
public enum Typography: Sendable { case article }

private struct Styled<Content: Component>: Component, StaticExportProviding {
    let content: Content
    let classes: String
    var stateKey: String? = nil
    var activeClass: String? = nil
    var hideWhen: String? = nil
    var isInitiallyHidden = false
    func render(into context: RenderContext) -> String {
        let html = content.render(into: context)
        if let end = html.firstIndex(of: ">") {
            var opening = String(html[...end])
            if let start = opening.range(of: "class=\""), let close = opening[start.upperBound...].firstIndex(of: "\"") {
                let existing = String(opening[start.upperBound..<close])
                let merged = Array(Set((existing + " " + classes).split(separator: " ").map(String.init))).sorted().joined(separator: " ")
                opening.replaceSubrange(start.upperBound..<close, with: merged)
            } else {
                opening.insert(contentsOf: " class=\"\(classes)\"", at: end)
            }
            var attributes = ""
            if let stateKey { attributes += " data-robin-state=\"\(Text.escape(stateKey))\"" }
            if let activeClass { attributes += " data-robin-active-class=\"\(Text.escape(activeClass))\"" }
            if let hideWhen { attributes += " data-robin-hide-when=\"\(Text.escape(hideWhen))\"" }
            if isInitiallyHidden { attributes += " hidden" }
            if let closing = opening.firstIndex(of: ">") { opening.insert(contentsOf: attributes, at: closing) }
            return opening + html[html.index(after: end)...]
        }
        return html
    }
    var staticExportBehavior: StaticExportBehavior { content.staticExportBehavior }
}

extension Component {
    public func foreground(_ color: ColorToken) -> some Component { Styled(content: self, classes: "text-" + color.rawValue) }
    public func background(_ color: ColorToken) -> some Component { Styled(content: self, classes: "bg-" + color.rawValue) }
    public func font(_ font: Font, size: FontSize? = nil) -> some Component { Styled(content: self, classes: font == .display ? (size == .fourXL ? "font-display text-4xl" : "font-display") : "font-body") }
    public func fontSize(_ size: FontSize, when binding: Binding<Bool>) -> some Component {
        let activeClass = size == .xl ? "robin-state-xl" : "robin-state-four-xl"
        return Styled(content: self, classes: "", stateKey: binding.clientKey, activeClass: activeClass)
    }
    public func padding(_ axis: Axis, _ spacing: Spacing, at breakpoint: Breakpoint? = nil) -> some Component {
        let prefix = breakpoint == .medium ? "md:" : ""
        return Styled(content: self, classes: prefix + (axis == .vertical ? "py-" : "px-") + spacing.rawValue)
    }
    public func underline(on interaction: Interaction) -> some Component { Styled(content: self, classes: "hover:underline") }
    public func typography(_ style: Typography) -> some Component { Styled(content: self, classes: "prose") }
    public func hidden(when binding: Binding<Bool>) -> some Component { Styled(content: self, classes: "", stateKey: binding.clientKey, hideWhen: binding.clientKey, isInitiallyHidden: binding.clientKey == nil && binding.wrappedValue) }
}
