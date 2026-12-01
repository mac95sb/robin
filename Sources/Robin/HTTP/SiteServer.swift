import Foundation
import Dispatch
#if canImport(Glibc)
import Glibc
#else
import Darwin
#endif

/// A small blocking HTTP/1.1 server used by the `swift run` entry point.
public struct SiteServer<Site: Website & Sendable> {
    private let website: Site
    private let now: @Sendable () -> Date
    /// Creates a server for the given website.
    /// - Parameters:
    ///   - website: The site whose registered pages and API routes are served.
    ///   - now: A clock used for sessions, challenges, and rate limits. Tests can supply a fixed clock.
    public init(website: Site, now: @escaping @Sendable () -> Date = { .now }) {
        self.website = website
        self.now = now
    }

    /// Validates the site, then serves requests until interrupted.
    public func run() async throws {
        (website as? any GeneratedWebsiteIndex)?.registerRobinDeclarations()
        try website.validate()
        let pages = website.pages.pages
        try RouteValidator.validate(pages)
        let apiRoutes = website.apiRoutes
        try APIRoute.validate(apiRoutes, pages: pages)
        // Evaluating each registered page discovers its static action values before a first POST.
        for page in pages { _ = page.render() }
        try ActionRegistry.shared.validate(against: pages)

        let env = try RuntimeEnvironment.load()
        let host = env["HOST"] ?? "127.0.0.1"
        let port = Int(env["PORT"] ?? "8080") ?? 8080
        let webEnvironment = env["WEB_ENV"] ?? "development"
        guard webEnvironment == "development" || webEnvironment == "production" else { throw RobinError.io("WEB_ENV must be development or production") }
        let originValue = env["PUBLIC_ORIGIN"] ?? "http://\(host):\(port)"
        guard let origin = URL(string: originValue), origin.scheme != nil, origin.host != nil,
              origin.user == nil, origin.password == nil, origin.query == nil, origin.fragment == nil else { throw RobinError.io("PUBLIC_ORIGIN must be an absolute origin without user info, query, or fragment") }
        let developmentMailboxEnabled = webEnvironment == "development" && (host == "127.0.0.1" || host == "localhost")
        let mailFrom: EmailAddress
        if webEnvironment == "production" {
            guard let configured = env["MAIL_FROM"] else { throw RobinError.io("Production MAIL_FROM is required") }
            mailFrom = try Self.emailAddress(configured, setting: "MAIL_FROM")
        } else {
            mailFrom = try Self.emailAddress(env["MAIL_FROM"] ?? "editor@example.test", setting: "MAIL_FROM")
        }
        var smtpConfiguration: SMTPConfiguration?
        if webEnvironment == "production" {
            guard origin.scheme == "https" else { throw RobinError.io("Production PUBLIC_ORIGIN must use HTTPS") }
            guard let encodedSecret = env["WEB_SECRET"], let secret = Data(base64Encoded: encodedSecret), secret.count >= 32 else { throw RobinError.io("Production WEB_SECRET must be Base64 for at least 32 random bytes") }
            guard let smtpHost = env["SMTP_HOST"], !smtpHost.isEmpty,
                  smtpHost.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-").contains($0) }) else { throw RobinError.io("Production SMTP_HOST is required and must be a host name or IP address") }
            let smtpTLS = env["SMTP_TLS"] ?? "starttls"
            let security: SMTPConfiguration.Security
            switch smtpTLS {
            case "starttls": security = .startTLS
            case "implicit": security = .implicitTLS
            default: throw RobinError.io("SMTP_TLS must be starttls or implicit")
            }
            guard let smtpPort = Int(env["SMTP_PORT"] ?? (smtpTLS == "implicit" ? "465" : "587")), (1...65_535).contains(smtpPort) else { throw RobinError.io("SMTP_PORT must be between 1 and 65535") }
            let username = env["SMTP_USER"]
            let password = env["SMTP_PASSWORD"]
            guard (username == nil) == (password == nil), username?.isEmpty != true, password?.isEmpty != true else { throw RobinError.io("Set non-empty SMTP_USER and SMTP_PASSWORD together, or leave both unset") }
            guard let editor = env["EDITOR_EMAIL"] else { throw RobinError.io("Production EDITOR_EMAIL is required") }
            _ = try Self.emailAddress(editor, setting: "EDITOR_EMAIL")
            smtpConfiguration = SMTPConfiguration(host: smtpHost, port: smtpPort, security: security,
                credentials: username.flatMap { user in password.map { .init(username: user, password: $0) } }, defaultSender: mailFrom)
        }
        let dataDirectory: URL
        if webEnvironment == "production" {
            guard let configured = env["DATA_DIR"], configured.hasPrefix("/") else {
                throw RobinError.io("Production DATA_DIR is required and must be an absolute path on persistent local storage")
            }
            dataDirectory = URL(fileURLWithPath: configured, isDirectory: true)
        } else if let configured = env["DATA_DIR"] {
            guard configured.hasPrefix("/") else { throw RobinError.io("DATA_DIR must be an absolute path") }
            dataDirectory = URL(fileURLWithPath: configured, isDirectory: true)
        } else {
            let siteName = String((website.metadata.siteName ?? "Robin").map { $0.isLetter || $0.isNumber ? $0 : "-" }).lowercased()
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/share")
            dataDirectory = appSupport.appending(path: "Robin", directoryHint: .isDirectory).appending(path: siteName, directoryHint: .isDirectory)
        }
        let database = try AccountDatabase(at: dataDirectory.appending(path: "robin.sqlite"))
        try await database.ping()
        try await database.cleanupExpired(now: now())
        guard port > 0 && port < 65536 else { throw RobinError.io("PORT must be between 1 and 65535") }
        let descriptor = try Self.listenSocket(host: host, port: port)
        defer { _ = close(descriptor) }
        let smtpSender = try smtpConfiguration.map { try SMTPEmailSender(configuration: $0) }
        let mail = Mail(from: mailFrom, transport: smtpSender ?? DevelopmentMailbox.shared)
        let context = ResponseContext(pages: pages, metadata: website.metadata, theme: website.theme, apis: apiRoutes, auth: website.auth, database: database, origin: origin, mail: mail, settings: Settings(environment: env), developmentMailboxEnabled: developmentMailboxEnabled, now: now)
        let workers = RequestWorkerLimit(maximum: 128)
        let stopped = ServerStopFlag()
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        let terminationSignals = [
            DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global()),
            DispatchSource.makeSignalSource(signal: SIGINT, queue: .global()),
        ]
        for source in terminationSignals {
            source.setEventHandler { stopped.stop(); _ = shutdown(descriptor, Int32(SHUT_RDWR)) }
            source.resume()
        }
        defer { terminationSignals.forEach { $0.cancel() } }
        print("Robin is running at http://\(host):\(port)")
        if developmentMailboxEnabled { print("Development inbox: http://127.0.0.1:\(port)/_web/mailbox") }

        while true {
            var listener = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&listener, 1, 500)
            if stopped.isStopped { break }
            if ready <= 0 { continue }
            var address = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let client = withUnsafeMutablePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(descriptor, $0, &length) }
            }
            if client < 0 {
                if stopped.isStopped { break }
                continue
            }
            Self.preventSIGPIPE(client)
            Self.setReadTimeout(client)
            await workers.acquire()
            Task.detached {
                defer { _ = close(client); Task { await workers.release() } }
                guard let incoming = Self.readRequest(client) else { return }
                let requestID = UUID().uuidString.lowercased()
                let start = DispatchTime.now().uptimeNanoseconds
                await RequestLogContext.$currentID.withValue(requestID) {
                    let response = await Self.response(incoming, context: context)
                    let elapsed = max(0, DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                    RequestLogContext.write(requestID: requestID, method: incoming.method,
                        route: Self.routeTemplate(incoming, context: context), status: response.status, durationMS: elapsed)
                    let responseBody = incoming.method == "HEAD" ? "" : response.body
                    var headers = response.headers
                    headers.append("Content-Length: \(response.body.utf8.count)")
                    headers.append("Connection: close")
                    let message = "HTTP/1.1 \(response.status) \(Self.statusText(response.status))\r\n" + headers.joined(separator: "\r\n") + "\r\n\r\n" + responseBody
                    Self.sendAll(client, data: Data(message.utf8))
                }
            }
        }
        await workers.waitForIdle()
        try await smtpSender?.shutdown()
    }

    private static func listenSocket(host: String, port: Int) throws -> Int32 {
        #if os(Linux)
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        guard fd >= 0 else { throw RobinError.io("Could not open an HTTP socket") }
        var reuse: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        #if !os(Linux)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        let bindAddress = host == "localhost" ? "127.0.0.1" : host
        address.sin_addr = in_addr(s_addr: bindAddress.withCString { inet_addr($0) })
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard result == 0, listen(fd, 64) == 0 else {
            _ = close(fd)
            throw RobinError.io("Could not bind http://\(host):\(port); change PORT to use another port")
        }
        return fd
    }

    private static func emailAddress(_ value: String, setting: String) throws -> EmailAddress {
        do { return try EmailAddress(value) }
        catch { throw RobinError.io("\(setting) must be a valid email address") }
    }

    private static func readRequest(_ socket: Int32) -> IncomingRequest? {
        let maximumBody = 65_536
        let maximumHeader = 16_384
        var data = Data()
        var headerEnd: Data.Index?
        var contentLength = 0
        while data.count < maximumHeader + maximumBody {
            var buffer = [UInt8](repeating: 0, count: 8_192)
            let count = read(socket, &buffer, buffer.count)
            guard count > 0 else { return nil }
            data.append(contentsOf: buffer.prefix(count))
            if headerEnd == nil, let range = data.range(of: Data("\r\n\r\n".utf8)) {
                headerEnd = range.upperBound
                let headerData = data[..<range.lowerBound]
                guard let text = String(data: headerData, encoding: .utf8) else { return nil }
                let lines = text.components(separatedBy: "\r\n")
                guard let line = lines.first else { return nil }
                var headers: [String: String] = [:]
                for line in lines.dropFirst() {
                    guard let colon = line.firstIndex(of: ":") else { continue }
                    let name = line[..<colon].lowercased()
                    guard headers[name] == nil else { return nil }
                    headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                }
                contentLength = Int(headers["content-length"] ?? "0") ?? -1
                guard contentLength >= 0 else { return nil }
                guard line.split(separator: " ").count >= 2 else { return nil }
                if headers["transfer-encoding"] != nil {
                    guard let request = Self.makeRequest(line: line, headers: headers, data: data, bodyStart: headerEnd!, bodyLength: 0) else { return nil }
                    return IncomingRequest(method: request.method, path: request.path, headers: headers, body: Data(), failureStatus: 400, queryItems: request.queryItems)
                }
                guard contentLength <= maximumBody else {
                    guard let request = Self.makeRequest(line: line, headers: headers, data: data, bodyStart: headerEnd!, bodyLength: 0) else { return nil }
                    return IncomingRequest(method: request.method, path: request.path, headers: headers, body: Data(), failureStatus: 413)
                }
                if data.count >= headerEnd! + contentLength {
                    return Self.makeRequest(line: line, headers: headers, data: data, bodyStart: headerEnd!, bodyLength: contentLength)
                }
            } else if let headerEnd, data.count >= headerEnd + contentLength {
                let text = String(data: data[..<(headerEnd - 4)], encoding: .utf8) ?? ""
                guard let line = text.components(separatedBy: "\r\n").first else { return nil }
                var headers: [String: String] = [:]
                for header in text.components(separatedBy: "\r\n").dropFirst() {
                    guard let colon = header.firstIndex(of: ":") else { continue }
                    let name = header[..<colon].lowercased()
                    guard headers[name] == nil else { return nil }
                    headers[name] = header[header.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                }
                return Self.makeRequest(line: line, headers: headers, data: data, bodyStart: headerEnd, bodyLength: contentLength)
            }
        }
        return IncomingRequest(method: "", path: "/", headers: [:], body: Data(), failureStatus: 413)
    }

    private static func makeRequest(line: String, headers: [String: String], data: Data, bodyStart: Data.Index, bodyLength: Int) -> IncomingRequest? {
        let parts = line.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let target = String(parts[1])
        let components = URLComponents(string: "http://localhost" + target)
        let path = components?.path ?? target
        return IncomingRequest(method: String(parts[0]), path: path, headers: headers, body: data[bodyStart..<bodyStart+bodyLength], failureStatus: nil, queryItems: components?.queryItems ?? [])
    }

    private static func response(_ request: IncomingRequest, context: ResponseContext) async -> HTTPResponse {
        let pages = context.pages
        let metadata = context.metadata
        let theme = context.theme
        let apis = context.apis
        let auth = context.auth
        let database = context.database
        let origin = context.origin
        let developmentMailboxEnabled = context.developmentMailboxEnabled
        if let failureStatus = request.failureStatus {
            if apis.contains(where: { $0.method.rawValue == request.method && $0.pathParameters(for: request.path) != nil }) {
                return apiError(.init(status: failureStatus, code: "body_too_large", message: "The request body exceeds the configured limit."))
            }
            return .text(failureStatus, failureStatus == 413 ? "Request body is too large" : "Transfer-Encoding is not supported")
        }
        let path = request.path
        if request.method == "GET" || request.method == "HEAD" {
            if path != "/", path.hasSuffix("/") { return .init(308, ["Location: \(String(path.dropLast()))", "Cache-Control: no-store"], "") }
            if path == RobinAssets.runtimePath { return .init(200, ["Content-Type: text/javascript; charset=utf-8", "Cache-Control: public, max-age=31536000, immutable"], RobinAssets.runtimeScript) }
            if path == "/_web/health/live" { return .json(200, "{\"status\":\"ok\"}") }
            if path == "/_web/health/ready" {
                do { try await database.ping(); return .json(200, "{\"status\":\"ok\"}") }
                catch { return .json(503, "{\"status\":\"not_ready\"}") }
            }
            if path == "/_web/mailbox" {
                guard developmentMailboxEnabled else { return .text(404, "Not found") }
                let messages = await DevelopmentMailbox.shared.all()
                let rows = messages.reversed().map { message in
                    "<article><h2>\(Text.escape(message.subject))</h2><p>From: \(Text.escape(message.from.description))</p><p>To: \(Text.escape(message.to.description))</p><p>Reply-To: \(Text.escape(message.replyTo?.description ?? ""))</p><pre>\(Text.escape(message.text))</pre><iframe title=\"HTML message preview\" sandbox srcdoc=\"\(Text.escape(message.html))\"></iframe></article>"
                }.joined()
                return .html(200, "<!doctype html><html lang=\"en\"><meta charset=\"utf-8\"><title>Development inbox</title><main><h1>Development inbox</h1>\(rows)</main></html>")
            }
            if path == auth.confirmationPath, let token = uniqueQueryValue("token", in: request.queryItems) {
                let browserToken = TokenCrypto.randomToken()
                let now = context.now()
                let staged = (try? await database.stageMagicLink(tokenDigest: TokenCrypto.digest(token), browserDigest: TokenCrypto.digest(browserToken), challengeID: UUID().uuidString.lowercased(), now: now, expiresAt: now.addingTimeInterval(300))) ?? false
                var headers = ["Location: \(path)", "Cache-Control: no-store", "Referrer-Policy: no-referrer", clearChallengeCookie(secure: origin.scheme == "https")]
                if staged { headers.append(challengeCookie(browserToken, secure: origin.scheme == "https")) }
                return .init(303, headers, "")
            }
            let runtime: Request
            do { runtime = try await requestContext(request, database: database, mail: context.mail, settings: context.settings, now: context.now) }
            catch { return .text(503, "The site is temporarily unavailable") }
            if let api = apis.first(where: { $0.method == .get && $0.pathParameters(for: path) != nil }) { return await apiResponse(api, request: request, runtime: runtime, origin: origin) }
            guard let page = pages.first(where: { $0.routePath.description == path }) else { return .text(404, "Not found") }
            if page.routeAccess == .signedIn, runtime.member.accountID.isEmpty { return .init(302, ["Location: /sign-in", "Cache-Control: no-store", "Referrer-Policy: no-referrer"], "") }
            let csrf = UUID().uuidString.lowercased()
            let noticeToken = cookie("robin_notice", in: request.headers["cookie"])
            let notice = await FlashStore.shared.consume(noticeToken)
            let context = RenderContext(csrfToken: csrf, notice: notice, currentRoute: page.routePath.description)
            let html: String
            do { html = try await render(page: page, request: runtime, site: metadata, theme: theme, origin: origin, context: context) }
            catch { return .text(500, "The page could not be loaded") }
            let hasForm = html.contains("<form")
            let privatePage = hasForm || page.metadata.robots == .noIndex || page.routeAccess == .signedIn
            var headers = ["Content-Type: text/html; charset=utf-8", "Cache-Control: \(privatePage ? "no-store" : "public, max-age=0, must-revalidate")"]
            if hasForm { headers.append(csrfCookie(csrf, secure: origin.scheme == "https")) }
            if page.metadata.robots == .noIndex { headers.append("Referrer-Policy: no-referrer") }
            if noticeToken != nil { headers.append("Set-Cookie: robin_notice=; Path=/; Max-Age=0; SameSite=Lax; HttpOnly") }
            return .init(200, headers, html)
        }

        if request.method == "POST" {
            let runtime: Request
            do { runtime = try await requestContext(request, database: database, mail: context.mail, settings: context.settings, now: context.now) }
            catch { return .text(503, "The site is temporarily unavailable") }
            if let api = apis.first(where: { $0.method == .post && $0.pathParameters(for: path) != nil }) { return await apiResponse(api, request: request, runtime: runtime, origin: origin) }
            let action = ActionRegistry.shared.action(at: path)
            let builtinName = path.hasPrefix("/_web/actions/") ? String(path.dropFirst("/_web/actions/".count)) : nil
            guard action != nil || ["sign-up", "sign-in", "confirm", "sign-out"].contains(builtinName ?? "") else {
                if pages.contains(where: { $0.routePath.description == path }) || apis.contains(where: { $0.pathParameters(for: path) != nil }) { return .init(405, ["Allow: GET, HEAD"], "Method not allowed") }
                return .text(404, "Not found")
            }
            guard request.headers["content-type"]?.lowercased().hasPrefix("application/x-www-form-urlencoded") == true else {
                return .text(415, "Unsupported form content type")
            }
            let values: [String: String]
            do { values = try parseForm(request.body) }
            catch FormParseError.tooLarge { return .text(413, "Request body is too large") }
            catch { return .text(422, "The form contains duplicate or invalid fields") }
            let suppliedToken = values["_csrf"]
            let cookieToken = cookie("robin_csrf", in: request.headers["cookie"])
            guard let suppliedToken, let cookieToken, secureEqual(suppliedToken, cookieToken), RequestOrigin.matchesWhenPresent(request.headers["origin"], siteOrigin: origin) else {
                return .text(403, "The form expired. Reload the page and try again.")
            }
            var submitted = values
            submitted.removeValue(forKey: "_csrf")
            let ownerPath: String
            if action != nil, let marker = path.range(of: "/_actions/") {
                let prefix = String(path[..<marker.lowerBound])
                ownerPath = prefix.isEmpty ? "/" : prefix
            } else if let suppliedOwner = submitted["_owner"] { ownerPath = suppliedOwner }
            else { return .text(400, "The form owner is missing") }
            submitted.removeValue(forKey: "_owner")
            let redirectPath = submitted.removeValue(forKey: "_redirect")
            guard let owner = pages.first(where: { $0.routePath.description == ownerPath }) else { return .text(404, "Not found") }
            if owner.routeAccess == .signedIn && runtime.member.accountID.isEmpty { return .text(401, "Sign in is required") }
            do {
                if let action {
                    if let policy = action.rateLimit {
                        let identity = submitted["email"]?.lowercased() ?? "anonymous"
                        let key = rateLimitKey(identity, purpose: action.path)
                        guard try await database.consumeRateLimit(key: key, now: context.now(), interval: policy.interval, maximum: policy.maximum) else {
                            return .init(429, ["Retry-After: \(Int(policy.interval))", "Cache-Control: no-store"], "Please wait before trying again.")
                        }
                    }
                    let redirect = try await action.invoke(submitted, runtime)
                    var headers = ["Location: \(redirect.path)", "Cache-Control: no-store"]
                    if let notice = redirect.notice {
                        let key = await FlashStore.shared.create(notice)
                        headers.append("Set-Cookie: robin_notice=\(key); Path=/; Max-Age=300; SameSite=Lax; HttpOnly\(origin.scheme == "https" ? "; Secure" : "")")
                    }
                    return .init(303, headers, "")
                }
                switch builtinName {
                case "sign-up", "sign-in":
                    let input = try FormInputDecoder.decode(CredentialInput.self, values: submitted)
                    let key = rateLimitKey(input.email.description.lowercased(), purpose: "authentication")
                    guard try await database.consumeRateLimit(key: key, now: context.now(), interval: RateLimit.authentication.interval, maximum: RateLimit.authentication.maximum) else {
                        return .init(429, ["Retry-After: \(Int(RateLimit.authentication.interval))", "Cache-Control: no-store"], "Please wait before requesting another email.")
                    }
                    return try await beginMagicLink(input, purpose: builtinName == "sign-up" ? "sign-up" : "sign-in", auth: auth, database: database, request: runtime, origin: origin, now: context.now())
                case "confirm":
                    return try await confirmMagicLink(auth: auth, database: database, request: runtime, origin: origin)
                case "sign-out":
                    guard !runtime.member.accountID.isEmpty else { return .text(401, "Sign in is required") }
                    if let session = cookie("robin_session", in: request.headers["cookie"]) { try await database.revokeSession(TokenCrypto.digest(session)) }
                    let destination = pages.contains(where: { $0.routePath.description == redirectPath }) ? redirectPath! : (auth.afterRequestPath ?? "/sign-in")
                    return .init(303, ["Location: \(destination)", "Cache-Control: no-store", clearSessionCookie(secure: origin.scheme == "https")], "")
                default:
                    return .text(404, "Not found")
                }
            } catch let error as FormInputError {
                let context = RenderContext(csrfToken: cookieToken, fieldValues: submitted, fieldErrors: error.fields, currentRoute: owner.routePath.description)
                do {
                    let html = try await render(page: owner, request: runtime, site: metadata, theme: theme, origin: origin, context: context)
                    return .init(422, ["Content-Type: text/html; charset=utf-8", "Cache-Control: no-store", "Referrer-Policy: no-referrer"], html)
                } catch { return .text(500, "The form could not be completed. Try again.") }
            } catch is MailDeliveryFailure {
                guard ownerPath == "/contact" else { return .text(503, "Email delivery could not be confirmed. Request another link before continuing.") }
                let form = RenderContext(csrfToken: cookieToken, fieldValues: submitted,
                    fieldErrors: ["message": "Delivery could not be confirmed. Review the message before trying again."],
                    currentRoute: owner.routePath.description)
                do {
                    let html = try await render(page: owner, request: runtime, site: metadata, theme: theme, origin: origin, context: form)
                    return .init(503, ["Content-Type: text/html; charset=utf-8", "Cache-Control: no-store", "Referrer-Policy: no-referrer"], html)
                } catch { return .text(503, "Email delivery could not be confirmed. Review your message before trying again.") }
            } catch {
                return .text(500, "The form could not be completed. Try again.")
            }
        }

        if let api = apis.first(where: { $0.method.rawValue == request.method && $0.pathParameters(for: path) != nil }) {
            let runtime = (try? await requestContext(request, database: database, mail: context.mail, settings: context.settings, now: context.now)) ?? Request(mail: context.mail, settings: context.settings)
            return await apiResponse(api, request: request, runtime: runtime, origin: context.origin)
        }

        if pages.contains(where: { $0.routePath.description == path }) || apis.contains(where: { $0.pathParameters(for: path) != nil }) || path == RobinAssets.runtimePath || path.hasPrefix("/assets/robin-") || path.hasPrefix("/_web/") {
            let methods = apis.filter { $0.pathParameters(for: path) != nil }.map { $0.method.rawValue }
            let allow = (methods + (pages.contains(where: { $0.routePath.description == path }) ? ["GET", "HEAD"] : [])).uniqued().sorted().joined(separator: ", ")
            return .init(405, ["Allow: \(allow.isEmpty ? "GET, HEAD" : allow)"], "Method not allowed")
        }
        return .text(404, "Not found")
    }

    private static func requestContext(_ incoming: IncomingRequest, database: AccountDatabase, mail: Mail, settings: Settings, now: @escaping @Sendable () -> Date) async throws -> Request {
        let session = cookie("robin_session", in: incoming.headers["cookie"])
        let accountID: String
        if let session { accountID = try await database.accountID(forSession: TokenCrypto.digest(session), now: now()) ?? "" }
        else { accountID = "" }
        let member = MemberRequest(accountID: accountID, mail: mail, settings: settings, database: database)
        let auth = RequestAuth(database: database, browserToken: cookie("robin_challenge", in: incoming.headers["cookie"]), now: now)
        let query = Dictionary(grouping: incoming.queryItems, by: \.name).mapValues { $0.compactMap(\.value) }
        return Request(auth: auth, mail: member.mail, settings: member.settings, member: member, method: incoming.method, path: incoming.path, queryParameters: query)
    }

    private static func loadValues(page: any Page, request: Request) async throws -> [String: any Sendable] {
        let loaders = Mirror(reflecting: page).children.compactMap { $0.value as? any AnyLoaded }
        var values: [String: any Sendable] = [:]
        for loader in loaders {
            let (key, value) = try await loader.loadAny(for: request)
            values[key] = value
        }
        return values
    }

    private static func render(page: any Page, request: Request, site: Metadata, theme: Theme, origin: URL, context: RenderContext) async throws -> String {
        let values = try await loadValues(page: page, request: request)
        return LoadedScope.$values.withValue(values) {
            DocumentRenderer.html(page: page, site: site, theme: theme, origin: origin, context: context)
        }
    }

    private static func beginMagicLink(_ input: CredentialInput, purpose: String, auth: Auth, database: AccountDatabase, request: Request, origin: URL, now: Date) async throws -> HTTPResponse {
        guard let afterRequest = auth.afterRequestPath, let confirmation = auth.confirmationPath else { return .text(503, "Email sign-in is not configured") }
        let displayEmail = input.email.description.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedEmail = displayEmail.lowercased()
        let shouldSend: Bool
        if purpose == "sign-up" {
            shouldSend = true
        } else {
            shouldSend = try await database.hasAccount(email: normalizedEmail)
        }
        if shouldSend {
            let token = TokenCrypto.randomToken()
            try await database.createMagicLink(purpose: purpose, normalizedEmail: normalizedEmail, displayEmail: displayEmail, tokenDigest: TokenCrypto.digest(token), expiresAt: now.addingTimeInterval(900))
            var components = URLComponents(url: origin.appending(path: String(confirmation.dropFirst())), resolvingAgainstBaseURL: false)
            components?.queryItems = [URLQueryItem(name: "token", value: token)]
            guard let link = components?.url else { throw RobinError.io("Could not construct an authentication link") }
            let subject = purpose == "sign-up" ? "Verify your Fieldnotes email" : "Sign in to Fieldnotes"
            try await request.mail.send(to: input.email, subject: subject,
                text: "Use this one-time link within 15 minutes:\n\n\(link.absoluteString)\n",
                html: "<p>Use this one-time link within 15 minutes.</p><p><a href=\"\(Text.escape(link.absoluteString))\">Continue to Fieldnotes</a></p>")
        }
        return .init(303, ["Location: \(afterRequest)", "Cache-Control: no-store", "Referrer-Policy: no-referrer"], "")
    }

    private static func confirmMagicLink(auth: Auth, database: AccountDatabase, request: Request, origin: URL) async throws -> HTTPResponse {
        guard let afterRequest = auth.afterRequestPath, let afterVerification = auth.afterVerificationPath else { return .text(503, "Email sign-in is not configured") }
        let challenge = try await request.auth.emailChallenge()
        guard challenge.isValid else {
            return .init(303, ["Location: \(afterRequest)", "Cache-Control: no-store", "Referrer-Policy: no-referrer", clearChallengeCookie(secure: origin.scheme == "https")], "")
        }
        let session = TokenCrypto.randomToken()
        guard try await request.auth.redeem(challenge, sessionToken: session) != nil else {
            return .init(303, ["Location: \(afterRequest)", "Cache-Control: no-store", "Referrer-Policy: no-referrer", clearChallengeCookie(secure: origin.scheme == "https")], "")
        }
        let sessionCookie = "Set-Cookie: robin_session=\(session); Path=/; Max-Age=2592000; HttpOnly; SameSite=Lax" + (origin.scheme == "https" ? "; Secure" : "")
        return .init(303, ["Location: \(afterVerification)", "Cache-Control: no-store", "Referrer-Policy: no-referrer", sessionCookie, clearChallengeCookie(secure: origin.scheme == "https")], "")
    }

    private static func apiResponse(_ api: APIRoute, request: IncomingRequest, runtime: Request, origin: URL) async -> HTTPResponse {
        guard api.access == .anonymous || !runtime.member.accountID.isEmpty else { return apiError(.init(status: 401, code: "unauthenticated", message: "Sign in is required.")) }
        if api.access == .signedIn && api.method != .get {
            let supplied = request.headers["x-csrf-token"]
            let browser = cookie("robin_csrf", in: request.headers["cookie"])
            guard let supplied, let browser, secureEqual(supplied, browser), RequestOrigin.matches(request.headers["origin"], siteOrigin: origin) else {
                return apiError(.init(status: 403, code: "csrf_failed", message: "The request could not be verified."))
            }
        }
        if !request.body.isEmpty, request.headers["content-type"]?.lowercased().hasPrefix("application/json") != true {
            return apiError(.init(status: 415, code: "unsupported_media_type", message: "Send a JSON request body."))
        }
        do {
            let parameters = api.pathParameters(for: request.path) ?? [:]
            let apiRequest = Request(auth: runtime.auth, mail: runtime.mail, settings: runtime.settings, member: runtime.member, method: runtime.method, path: runtime.path, pathParameters: parameters, queryParameters: runtime.queryParameters)
            let data = try await api.invoke(request.body, request: apiRequest)
            return .init(200, ["Content-Type: application/json; charset=utf-8", "Cache-Control: no-store"], String(decoding: data, as: UTF8.self))
        } catch let error as APIError {
            return apiError(error)
        } catch {
            return apiError(.init(status: 500, code: "internal_error", message: "The request could not be completed."))
        }
    }

    private static func apiError(_ error: APIError) -> HTTPResponse {
        let detail = APIErrorDetail(code: error.code, message: error.message, fields: error.fields,
            requestID: RequestLogContext.currentID ?? UUID().uuidString.lowercased())
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try? encoder.encode(APIErrorEnvelope(error: detail))
        var headers = ["Content-Type: application/json; charset=utf-8", "Cache-Control: no-store"]
        if error.status == 429 { headers.append("Retry-After: 60") }
        return .init(error.status, headers, data.map { String(decoding: $0, as: UTF8.self) } ?? "{\"error\":{\"code\":\"internal_error\"}}")
    }

    private static func parseForm(_ body: Data) throws -> [String: String] {
        guard body.count <= 65_536, let encoded = String(data: body, encoding: .utf8),
              let items = URLComponents(string: "http://localhost/?" + encoded.replacingOccurrences(of: "+", with: "%20"))?.queryItems else { throw FormParseError.invalid }
        var values: [String: String] = [:]
        for item in items {
            guard values[item.name] == nil, let value = item.value else { throw FormParseError.invalid }
            values[item.name] = value
        }
        return values
    }

    private static func cookie(_ name: String, in header: String?) -> String? {
        header?.split(separator: ";").compactMap { pair in
            let parts = pair.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
            return parts.count == 2 && parts[0] == name ? String(parts[1]) : nil
        }.first
    }

    private static func uniqueQueryValue(_ name: String, in items: [URLQueryItem]) -> String? {
        let matches = items.filter { $0.name == name }
        return matches.count == 1 ? matches[0].value : nil
    }

    private static func rateLimitKey(_ value: String, purpose: String) -> String {
        "\(purpose):\(TokenCrypto.digest(value).map { String(format: "%02x", $0) }.joined())"
    }

    private static func csrfCookie(_ value: String, secure: Bool) -> String {
        "Set-Cookie: robin_csrf=\(value); Path=/; SameSite=Lax; HttpOnly" + (secure ? "; Secure" : "")
    }

    private static func challengeCookie(_ value: String, secure: Bool) -> String {
        "Set-Cookie: robin_challenge=\(value); Path=/; Max-Age=300; SameSite=Lax; HttpOnly" + (secure ? "; Secure" : "")
    }

    private static func clearChallengeCookie(secure: Bool) -> String {
        "Set-Cookie: robin_challenge=; Path=/; Max-Age=0; SameSite=Lax; HttpOnly" + (secure ? "; Secure" : "")
    }

    private static func clearSessionCookie(secure: Bool) -> String {
        "Set-Cookie: robin_session=; Path=/; Max-Age=0; SameSite=Lax; HttpOnly" + (secure ? "; Secure" : "")
    }

    private static func secureEqual(_ left: String, _ right: String) -> Bool {
        let a = Array(left.utf8), b = Array(right.utf8)
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    private static func sendAll(_ socket: Int32, data: Data) {
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            var sent = 0
            while sent < bytes.count {
                #if os(Linux)
                let count = send(socket, base.advanced(by: sent), bytes.count - sent, Int32(MSG_NOSIGNAL))
                #else
                let count = send(socket, base.advanced(by: sent), bytes.count - sent, 0)
                #endif
                if count <= 0 { return }
                sent += count
            }
        }
    }

    private static func preventSIGPIPE(_ socket: Int32) {
        #if !os(Linux)
        var enabled: Int32 = 1
        _ = setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
        #endif
    }

    private static func setReadTimeout(_ socket: Int32) {
        var timeout = timeval(tv_sec: 30, tv_usec: 0)
        _ = setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    }

    private static func routeTemplate(_ request: IncomingRequest, context: ResponseContext) -> String {
        if let route = context.apis.first(where: { $0.pathParameters(for: request.path) != nil }) { return route.path }
        if let page = context.pages.first(where: { $0.routePath.description == request.path }) { return page.routePath.description }
        if let marker = request.path.range(of: "/_actions/"), ActionRegistry.shared.action(at: request.path) != nil {
            return String(request.path[..<marker.lowerBound]) + "/_actions/{action}"
        }
        if request.path.hasPrefix("/_web/actions/") { return "/_web/actions/{name}" }
        if ["/_web/health/live", "/_web/health/ready", "/_web/mailbox"].contains(request.path) { return request.path }
        if request.path == context.auth.confirmationPath { return request.path }
        return "unmatched"
    }

    private static func statusText(_ status: Int) -> String {
        switch status {
        case 200: "OK"; case 302: "Found"; case 303: "See Other"; case 308: "Permanent Redirect"; case 400: "Bad Request"; case 401: "Unauthorized"; case 403: "Forbidden"; case 404: "Not Found"; case 405: "Method Not Allowed"; case 413: "Content Too Large"; case 415: "Unsupported Media Type"; case 422: "Unprocessable Content"; case 429: "Too Many Requests"; case 500: "Internal Server Error"; case 503: "Service Unavailable"; default: "Error"
        }
    }
}

private actor RequestWorkerLimit {
    private var available: Int
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    private let maximum: Int

    init(maximum: Int) { available = maximum; self.maximum = maximum }

    func acquire() async {
        if available > 0 { available -= 1; return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        if waiters.isEmpty { available += 1 }
        else { waiters.removeFirst().resume() }
        if available == maximum && waiters.isEmpty {
            let ready = idleWaiters
            idleWaiters.removeAll()
            ready.forEach { $0.resume() }
        }
    }

    func waitForIdle() async {
        if available == maximum && waiters.isEmpty { return }
        await withCheckedContinuation { idleWaiters.append($0) }
    }
}

private final class ServerStopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    func stop() { lock.lock(); stopped = true; lock.unlock() }
    var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
}

private struct ResponseContext: @unchecked Sendable {
    let pages: [any Page]
    let metadata: Metadata
    let theme: Theme
    let apis: [APIRoute]
    let auth: Auth
    let database: AccountDatabase
    let origin: URL
    let mail: Mail
    let settings: Settings
    let developmentMailboxEnabled: Bool
    let now: @Sendable () -> Date
}

private struct IncomingRequest {
    let method: String
    let path: String
    let headers: [String: String]
    let body: Data
    let failureStatus: Int?
    var queryItems: [URLQueryItem] = []
}

private struct HTTPResponse {
    let status: Int
    let headers: [String]
    let body: String
    init(_ status: Int, _ headers: [String], _ body: String) { self.status = status; self.headers = headers; self.body = body }
    static func text(_ status: Int, _ body: String) -> HTTPResponse { .init(status, ["Content-Type: text/plain; charset=utf-8", "Cache-Control: no-store"], body) }
    static func html(_ status: Int, _ body: String) -> HTTPResponse { .init(status, ["Content-Type: text/html; charset=utf-8", "Cache-Control: no-store"], body) }
    static func json(_ status: Int, _ body: String) -> HTTPResponse { .init(status, ["Content-Type: application/json; charset=utf-8", "Cache-Control: no-store"], body) }
}

private struct APIErrorDetail: Encodable {
    let code: String
    let message: String
    let fields: [String: String]?
    let requestID: String
    enum CodingKeys: String, CodingKey { case code, message, fields; case requestID = "request_id" }
}

private struct APIErrorEnvelope: Encodable { let error: APIErrorDetail }

private enum FormParseError: Error { case invalid, tooLarge }

private extension Array where Element == String {
    func uniqued() -> [String] { reduce(into: []) { if !$0.contains($1) { $0.append($1) } } }
}
