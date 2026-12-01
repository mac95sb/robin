import Foundation
import Testing
@testable import Robin

private struct FormDecoderFixture: FormInput {
    @Field(.email) var email: EmailAddress
    @Field(.trimmed, .length(1...3)) var message: String
    init() {}
}

private struct EchoBody: Codable, Sendable { let value: String }
private struct GuideLookup: Codable, Sendable { let slug: String; let page: Int }
private struct LoadedText: LoadedValue, Equatable {
    let value: String
    static let empty = Self(value: "")
}
private struct MarkdownFields: FrontMatter {
    let slug: Slug
    let title: String

    func validate() throws {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RobinError.io("title must not be empty")
        }
    }
}
private struct RichMarkdownFields: FrontMatter {
    let slug: Slug
    let title: String
    let summary: String
    let tags: [String]
}

@Test func textEscapesHTMLCharacters() {
    #expect(Text("<script>alert('x')</script>").render() == "&lt;script&gt;alert(&#39;x&#39;)&lt;/script&gt;")
}

@Test func nativeDialogAndPopoverComponentsUseBrowserHTMLAPIs() {
    let dialog = Dialog("details-dialog", title: "Details & choices") {
        Stack {
            Paragraph("Dialog contents")
            DialogClose()
        }
    }.render()
    #expect(dialog.contains("<dialog id=\"details-dialog\" aria-labelledby=\"details-dialog-title\" data-robin-dialog-dismiss"))
    #expect(dialog.contains("<h2 id=\"details-dialog-title\">Details &amp; choices</h2>"))
    #expect(dialog.contains("<form method=\"dialog\""))
    #expect(DialogTrigger("More details", target: "details-dialog").render().contains("data-robin-dialog-open=\"details-dialog\""))

    let popover = Popover("reading-help") { Paragraph("A short note") }.render()
    #expect(popover.contains("id=\"reading-help\" popover=\"auto\" data-robin-popover"))
    #expect(popover.contains("position-area:bottom span-right"))
    #expect(PopoverTrigger("Reading help", target: "reading-help").render().contains("data-robin-popover-trigger=\"reading-help\""))
    #expect(PopoverTrigger("Reading help", target: "reading-help").render().contains("popovertarget=\"reading-help\" popovertargetaction=\"toggle\""))
    #expect(PopoverTrigger("Open navigation", target: "site-menu", icon: .menu).render().contains("aria-label=\"Open navigation\""))
    #expect(DialogTrigger("About", target: "about", icon: .info).render().contains("aria-label=\"About\""))
    #expect(PopoverTrigger("Close help", target: "reading-help", action: .hide).render().contains("popovertargetaction=\"hide\""))
    #expect(Disclosure("More context", initiallyOpen: true) { Text("Details") }.render().contains("<details class=\"robin-disclosure\" open><summary>More context</summary>Details</details>"))
    #expect(LucideIcon(.info).render().contains("<circle cx=\"12\" cy=\"12\" r=\"10\"/>"))
    #expect(RobinAssets.runtimeScript.contains("dialog.showModal()"))
    #expect(RobinAssets.runtimeScript.contains("dialog.close()"))
    #expect(RobinAssets.runtimeScript.contains("getBoundingClientRect()"))
    #expect(RobinAssets.runtimeScript.contains("localStorage.setItem(storageKey,String(value))"))
}

@Test func requestOriginPolicyAllowsOpaqueNativeFormsButRejectsForeignOrigins() {
    let site = URL(string: "https://fieldnotes.example")!
    #expect(RequestOrigin.matchesWhenPresent(nil, siteOrigin: site))
    #expect(RequestOrigin.matchesWhenPresent("null", siteOrigin: site))
    #expect(RequestOrigin.matchesWhenPresent("https://fieldnotes.example", siteOrigin: site))
    #expect(!RequestOrigin.matchesWhenPresent("https://attacker.example", siteOrigin: site))
    #expect(!RequestOrigin.matchesWhenPresent("https://fieldnotes.example:444", siteOrigin: site))
    #expect(!RequestOrigin.matches(nil, siteOrigin: site))
    #expect(!RequestOrigin.matches("null", siteOrigin: site))
}

@Test func documentMetadataInheritsClearsAndBuildsArticleData() throws {
    struct MetadataPage: Page {
        static let path = "/article"
        let metadata = Metadata(
            title: "Article",
            structuredData: [.article(headline: "</script>", section: "Field guide")],
            clearing: [.description, .imageAlt]
        )
        var body: some Component { Text("Article") }
    }

    let site = Metadata(
        siteName: "Example",
        title: "Example",
        description: "Inherited description",
        language: "en-GB",
        canonicalURL: URL(string: "https://example.test/articles")!,
        image: URL(string: "https://example.test/cover.png")!,
        imageAlt: "Cover image",
        publisher: .organization("Example Press"),
        author: .person("A. Writer"),
        datePublished: "2026-11-19",
        dateModified: "2026-11-20"
    )
    let html = DocumentRenderer.html(
        page: MetadataPage(), site: site, theme: Theme(),
        origin: URL(string: "https://origin.test")!
    )
    #expect(html.contains("<html lang=\"en-GB\">"))
    #expect(html.contains("https://example.test/articles"))
    #expect(html.contains("https://example.test/cover.png"))
    #expect(!html.contains("og:image:alt"))
    #expect(!html.contains("name=\"description\""))

    let start = try #require(html.range(of: "<script type=\"application/ld+json\">"))
    let end = try #require(html.range(of: "</script>", range: start.upperBound..<html.endIndex))
    let payload = String(html[start.upperBound..<end.lowerBound])
    let object = try #require(try JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
    #expect(object["headline"] as? String == "</script>")
    #expect(object["description"] == nil)
    #expect(object["datePublished"] as? String == "2026-11-19")
    #expect(object["dateModified"] as? String == "2026-11-20")
    #expect((object["publisher"] as? [String: String])?["@type"] == "Organization")
    #expect((object["author"] as? [String: String])?["@type"] == "Person")
}

@Test func exportedArticlesPreserveInheritedAndOptionalMetadataSafely() throws {
    struct FallbackPage: Page {
        static let path = "/fallback"
        let metadata = Metadata(title: "A useful article", structuredData: [.article(headline: nil, section: nil)])
        var body: some Component { Text("<script>not executable</script>") }
    }
    struct SensitivePage: Page {
        static let path = "/sensitive"
        let metadata = Metadata(title: "Safe document title", structuredData: [.article(headline: "</script><script>alert(1)", section: nil)])
        var body: some Component { Text("<img src=x onerror=alert(1)>") }
    }
    struct MetadataSite: Website {
        let metadata = Metadata(siteName: "Example", description: "An inherited site description.", publisher: .organization("Example Press"))
        var pages: some Routes { FallbackPage(); SensitivePage() }
    }

    let output = FileManager.default.temporaryDirectory.appending(path: "robin-metadata-export-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: output) }
    try SiteExporter.export(MetadataSite(), arguments: ["--output", output.path], environment: ["PUBLIC_ORIGIN": "https://example.test"])

    func schema(in html: String) throws -> [String: Any] {
        guard let start = html.range(of: "<script type=\"application/ld+json\">"),
              let end = html.range(of: "</script>", range: start.upperBound..<html.endIndex),
              let object = try JSONSerialization.jsonObject(with: Data(html[start.upperBound..<end.lowerBound].utf8)) as? [String: Any] else {
            throw RobinError.io("The exported page contains invalid JSON-LD")
        }
        return object
    }

    let fallback = try String(contentsOf: output.appending(path: "fallback/index.html"), encoding: .utf8)
    #expect(fallback.contains("<title>A useful article · Example</title>"))
    #expect(fallback.contains("<meta name=\"description\" content=\"An inherited site description.\">"))
    let fallbackSchema = try schema(in: fallback)
    #expect(fallbackSchema["headline"] as? String == "A useful article")
    #expect(fallbackSchema["description"] as? String == "An inherited site description.")
    #expect(fallbackSchema["articleSection"] == nil)
    #expect(fallbackSchema["image"] == nil)
    #expect((fallbackSchema["publisher"] as? [String: String])?["name"] == "Example Press")
    #expect(fallback.contains("&lt;script&gt;not executable&lt;/script&gt;"))
    #expect(!fallback.contains("<script>not executable</script>"))

    let sensitive = try String(contentsOf: output.appending(path: "sensitive/index.html"), encoding: .utf8)
    #expect(sensitive.contains("<title>Safe document title · Example</title>"))
    #expect(sensitive.contains("\\u003c\\/script\\u003e\\u003cscript\\u003ealert(1)"))
    #expect(sensitive.contains("&lt;img src=x onerror=alert(1)&gt;"))
    #expect(try schema(in: sensitive)["headline"] as? String == "</script><script>alert(1)")
}

@Test func slugRejectsUnsafeAndNonCanonicalValues() throws {
    #expect(throws: RobinError.self) { try Slug("../private") }
    #expect(try Slug("quiet-forms").description == "quiet-forms")
}

@Test func modifiersMergeClassesAndEscapeAttributes() {
    let link = Link("Read", to: "/guides")
        .foreground(.accent)
        .underline(on: .hover)
    #expect(link.render().contains("class=\"hover:underline robin-link text-accent\""))
    #expect(!link.render().contains("class=\"hover:underline text-accent\" class="))
}

@Test func adaptiveThemeEmitsTypedPaletteTokensAndRejectsUnsafeColors() throws {
    struct PalettePage: Page {
        static let path = "/palette"
        var body: some Component { Paragraph("Palette").foreground(.muted).background(.surface) }
    }
    let theme = Theme(colors: .init(accent: .adaptive(light: "#185D42", dark: "#9DE2B9")))
    let html = DocumentRenderer.html(page: PalettePage(), site: Metadata(), theme: theme, origin: URL(string: "https://example.test")!)
    let fixtureURL = try #require(Bundle.module.url(forResource: "theme-v1", withExtension: "css", subdirectory: "Fixtures"))
    let fixture = try String(contentsOf: fixtureURL, encoding: .utf8)
    let defaultHTML = DocumentRenderer.html(page: PalettePage(), site: Metadata(), theme: Theme(), origin: URL(string: "https://example.test")!)
    for token in fixture.split(whereSeparator: \.isNewline).map(String.init) where token.hasPrefix("--") {
        #expect(defaultHTML.contains(token))
    }
    #expect(html.contains("--canvas:#FFFFFF;--surface:#F5F5F5;--ink:#171717;--muted:#525252;--border:#737373;--accent:#185D42;--on-accent:#FFFFFF;"))
    #expect(html.contains("--canvas:#171717;--surface:#262626;--ink:#FAFAFA;--muted:#D4D4D4;--border:#A3A3A3;--accent:#9DE2B9;--on-accent:#171717;"))
    #expect(html.contains("<p class=\"bg-surface text-muted\">Palette</p>"))

    let unsafeTheme = Theme(colors: .init(accent: .adaptive(light: "#000000; background:red", dark: "red")))
    let safeHTML = DocumentRenderer.html(page: PalettePage(), site: Metadata(), theme: unsafeTheme, origin: URL(string: "https://example.test")!)
    #expect(safeHTML.contains("--accent:#1E40AF;"))
    #expect(safeHTML.contains("--accent:#93C5FD;"))
    #expect(!safeHTML.contains("background:red"))
}

@Test func markdownEscapesHtmlAndRendersCommonInlineSyntax() {
    let markdown = Markdown("A **strong** word, *emphasis*, and [link](https://example.test). <script>")
    let html = markdown.render()
    #expect(html.contains("<strong>strong</strong>"))
    #expect(html.contains("<em>emphasis</em>"))
    #expect(html.contains("<a href=\"https://example.test\">link</a>"))
    #expect(html.contains("&lt;script&gt;"))
}

@Test func markdownCollectionValidatesFilesAndReloadsFromDisk() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "robin-guides-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let first = directory.appending(path: "b.md")
    try "---\nslug: beta\ntitle: Beta\n---\nA [safe link](https://example.test).".write(to: first, atomically: true, encoding: .utf8)
    let second = directory.appending(path: "a.md")
    try "---\nslug: alpha\ntitle: Alpha\n---\nA guide.".write(to: second, atomically: true, encoding: .utf8)

    let collection = MarkdownCollection<MarkdownFields>(directoryURL: directory, id: \.slug)
    try collection.validate()
    #expect(collection.documents.map { $0.fields.slug.description } == ["alpha", "beta"])

    let third = directory.appending(path: "c.md")
    try "---\nslug: gamma\ntitle: Gamma\n---\nThird guide.".write(to: third, atomically: true, encoding: .utf8)
    let rebuilt = MarkdownCollection<MarkdownFields>(directoryURL: directory, id: \.slug)
    try rebuilt.validate()
    #expect(rebuilt.documents.map { $0.fields.slug.description } == ["alpha", "beta", "gamma"])

    try "---\nslug: beta\ntitle: Revised beta\n---\nUpdated guide.".write(to: first, atomically: true, encoding: .utf8)
    try FileManager.default.removeItem(at: second)
    let edited = MarkdownCollection<MarkdownFields>(directoryURL: directory, id: \.slug)
    try edited.validate()
    #expect(edited.documents.map { $0.fields.slug.description } == ["beta", "gamma"])
    #expect(edited.documents.first?.fields.title == "Revised beta")
}

@Test func markdownCollectionDecodesStandardYAMLFrontMatter() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "robin-yaml-guides-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let source = """
    ---
    slug: yaml-guide
    title: "A title: with punctuation"
    summary: >-
      A folded summary
      keeps its words together.
    tags: [forms, accessible]
    ---
    Body.
    """
    try source.write(to: directory.appending(path: "yaml.md"), atomically: true, encoding: .utf8)

    let collection = MarkdownCollection<RichMarkdownFields>(directoryURL: directory, id: \.slug)
    try collection.validate()
    let fields = try #require(collection.documents.first?.fields)
    #expect(fields.title == "A title: with punctuation")
    #expect(fields.summary == "A folded summary keeps its words together.")
    #expect(fields.tags == ["forms", "accessible"])
}

@Test(arguments: [
    ("bad-front-matter.md", "missing required field"),
    ("unsafe-link.md", "unsafe link target"),
])
func markdownCollectionReportsInvalidFiles(_ file: String, _ expected: String) throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "robin-invalid-guides-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let content = file == "unsafe-link.md"
        ? "---\nslug: unsafe\ntitle: Unsafe\n---\n[bad](javascript:alert(1))"
        : "---\nslug: missing-title\n---\nBody"
    try content.write(to: directory.appending(path: file), atomically: true, encoding: .utf8)
    let collection = MarkdownCollection<MarkdownFields>(directoryURL: directory, id: \.slug)
    #expect(throws: MarkdownContentError.self) { try collection.validate() }
    do {
        try collection.validate()
    } catch {
        #expect(error.localizedDescription.contains(file))
        #expect(error.localizedDescription.contains(expected))
    }
}

@Test func markdownCollectionReportsBothDuplicateFiles() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "robin-duplicate-guides-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    for file in ["one.md", "two.md"] {
        try "---\nslug: repeated\ntitle: \(file)\n---\nBody".write(to: directory.appending(path: file), atomically: true, encoding: .utf8)
    }
    let collection = MarkdownCollection<MarkdownFields>(directoryURL: directory, id: \.slug)
    #expect(throws: MarkdownContentError.self) { try collection.validate() }
    do {
        try collection.validate()
    } catch {
        #expect(error.localizedDescription.contains("one.md"))
        #expect(error.localizedDescription.contains("two.md"))
    }
}

@Test func markdownCollectionRejectsBlankRequiredText() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "robin-empty-field-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    try "---\nslug: blank-title\ntitle: '   '\n---\nBody".write(to: directory.appending(path: "blank.md"), atomically: true, encoding: .utf8)
    let collection = MarkdownCollection<MarkdownFields>(directoryURL: directory, id: \.slug)
    #expect(throws: MarkdownContentError.self) { try collection.validate() }
    do {
        try collection.validate()
    } catch {
        #expect(error.localizedDescription.contains("blank.md"))
        #expect(error.localizedDescription.contains("title must not be empty"))
    }
}

@Test func routeRegistrationRejectsDuplicatesAndReservedPaths() throws {
    struct FirstPage: Page { static let path = "/same"; var body: some Component { Text("one") } }
    struct SecondPage: Page { static let path = "/same/"; var body: some Component { Text("two") } }
    struct ReservedPage: Page { static let path = "/_web/health/live"; var body: some Component { Text("reserved") } }
    #expect(throws: RobinError.self) { try RouteValidator.validate([FirstPage(), SecondPage()]) }
    #expect(throws: RobinError.self) { try RouteValidator.validate([ReservedPage()]) }
}

@Test func accountSetsAreIsolatedIdempotentConcurrentAndPersistent() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "robin-accounts-" + UUID().uuidString + ".sqlite")
    defer { try? FileManager.default.removeItem(at: url) }
    let first = try AccountDatabase(at: url)
    try await first.createAccount(id: "account-a")
    try await first.createAccount(id: "account-b")
    let set = AccountSet<Slug>("read-guides")
    let a = MemberRequest(accountID: "account-a", database: first)
    let b = MemberRequest(accountID: "account-b", database: first)
    let slug = try Slug("quiet-forms")
    try await a[set].insert(slug)
    try await a[set].insert(slug)
    try await withThrowingTaskGroup(of: Void.self) { group in
        for _ in 0..<8 { group.addTask { try await a[set].insert(slug) } }
        try await group.waitForAll()
    }
    try await b[set].insert(try Slug("other-guide"))
    #expect(try await a[set].values() == [slug])
    #expect(try await b[set].values() == [Slug("other-guide")])

    let reopened = try AccountDatabase(at: url)
    let afterRestart = MemberRequest(accountID: "account-a", database: reopened)
    #expect(try await afterRestart[set].values() == [slug])
}

@Test func loadedValuesStayIsolatedAcrossOverlappingRequests() async throws {
    let values = try await withThrowingTaskGroup(of: LoadedText.self, returning: [LoadedText].self) { group in
        for route in ["/first", "/second"] {
            group.addTask {
                let loaded = Loaded<LoadedText> { request in
                    try await Task.sleep(for: .milliseconds(10))
                    return LoadedText(value: request.path)
                }
                let (identifier, value) = try await loaded.loadAny(for: Request(path: route))
                return LoadedScope.$values.withValue([identifier: value]) { loaded.wrappedValue }
            }
        }
        var results: [LoadedText] = []
        for try await value in group { results.append(value) }
        return results
    }

    #expect(Set(values.map(\.value)) == ["/first", "/second"])
}

@Test func exporterClassifiesComponentsAndRoutesLiveLinksForSplitHosting() throws {
    struct AboutPage: Page {
        static let path = "/about"
        var body: some Component {
            Stack {
                Heading("About")
                Link("Open the app", to: AppPage.self)
                Markdown("[Contact](/app?source=guide#start)")
            }
        }
    }
    struct CustomPageBody: Component {
        func render(into context: RenderContext) -> String { "<p>Custom output</p>" }
    }
    struct AppPage: Page {
        static let path = "/app"
        var body: some Component { CustomPageBody() }
    }
    struct ExportSite: Website {
        let metadata = Metadata(siteName: "Example", title: "Example")
        var pages: some Routes { AboutPage(); AppPage() }
    }

    let output = FileManager.default.temporaryDirectory.appending(path: "robin-split-export-\(UUID().uuidString)")
    let dataDirectory = output.appending(path: "must-not-be-created")
    defer { try? FileManager.default.removeItem(at: output) }
    try SiteExporter.export(ExportSite(), arguments: ["--output", output.path], environment: [
        "PUBLIC_ORIGIN": "https://static.example",
        "LIVE_ORIGIN": "https://app.example",
        "DATA_DIR": dataDirectory.path,
    ])

    let page = try String(contentsOf: output.appending(path: "about/index.html"), encoding: .utf8)
    #expect(page.contains("href=\"https://app.example/app\">Open the app</a>"))
    #expect(page.contains("href=\"https://app.example/app?source=guide#start\">Contact</a>"))
    #expect(page.contains("<link rel=\"canonical\" href=\"https://static.example/about\">"))
    let inventory = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: output.appending(path: "routes.json"))) as? [[String: Any]])
    let about = try #require(inventory.first { $0["path"] as? String == "/about" })
    let app = try #require(inventory.first { $0["path"] as? String == "/app" })
    #expect(about["delivery"] as? String == "static")
    #expect(app["delivery"] as? String == "live")
    #expect((app["reason"] as? String)?.contains("custom component") == true)
    #expect(!FileManager.default.fileExists(atPath: dataDirectory.path))
    #expect(throws: RobinError.self) {
        try SiteExporter.export(ExportSite(), arguments: ["--output", output.path, "--route", "/app"], environment: [
            "PUBLIC_ORIGIN": "https://static.example",
            "LIVE_ORIGIN": "https://app.example",
        ])
    }
}

@Test func formDecoderTrimsBeforeCheckingUTF16Length() throws {
    let form = try FormInputDecoder.decode(FormDecoderFixture.self, values: ["email": "reader@example.test", "message": "  ok  "])
    #expect(form.email.description == "reader@example.test")
    #expect(form.message == "ok")
}

@Test func formDecoderRejectsInvalidEmailAndUnexpectedFields() {
    do {
        _ = try FormInputDecoder.decode(FormDecoderFixture.self, values: ["email": "bad", "message": "ok", "extra": "no"])
        Issue.record("The decoder accepted invalid and undeclared values")
    } catch let error as FormInputError {
        #expect(error.fields["email"] != nil)
        #expect(error.fields["extra"] != nil)
    } catch {
        Issue.record("Unexpected decoding error: \(error)")
    }
}

@Test func typedAPIRouteDecodesRequestsAndEncodesSuccess() async throws {
    let route = APIRoute(.post, path: "/api/echo") { (body: EchoBody, _: Request) in body }
    let response = try await route.invoke(Data(#"{"value":"hello"}"#.utf8), request: Request())
    #expect(String(decoding: response, as: UTF8.self) == #"{"value":"hello"}"#)
}

@Test func typedAPIRouteRejectsMalformedJSONWithValidationError() async {
    let route = APIRoute(.post, path: "/api/echo") { (_: EchoBody, _: Request) in "ok" }
    do {
        _ = try await route.invoke(Data("not-json".utf8), request: Request())
        Issue.record("The route accepted malformed JSON")
    } catch let error as APIError {
        #expect(error.status == 422)
        #expect(error.code == "invalid_body")
    } catch {
        Issue.record("Unexpected API decoding error: \(error)")
    }
}

@Test func typedAPIRouteReceivesPathAndQueryParameters() async throws {
    let route = APIRoute(.get, path: "/api/guides/{slug}") { (_: EmptyInput, request: Request) in
        GuideLookup(slug: request.pathParameters["slug"] ?? "", page: try request.query("page", as: Int.self) ?? 1)
    }
    let parameters = try #require(route.pathParameters(for: "/api/guides/quiet-forms"))
    let response = try await route.invoke(Data(), request: Request(path: "/api/guides/quiet-forms", pathParameters: parameters, queryParameters: ["page": ["2"]]))
    #expect(String(decoding: response, as: UTF8.self) == #"{"page":2,"slug":"quiet-forms"}"#)
}

@Test func typedAPIRejectsRepeatedQueryScalars() throws {
    #expect(throws: APIError.self) { try Request(queryParameters: ["page": ["1", "2"]]).query("page", as: Int.self) }
}

@Test func apiRegistrationRejectsMethodAndPageConflicts() throws {
    struct PageCollision: Page {
        static let path = "/api/conflict"
        var body: some Component { Text("page") }
    }
    let duplicate = APIRoute(.get, path: "/api/items") { (_: EmptyInput, _: Request) in "ok" }
    let collision = APIRoute(.post, path: "/api/conflict") { (_: EmptyInput, _: Request) in "ok" }
    #expect(throws: RobinError.self) { try APIRoute.validate([duplicate, duplicate], pages: []) }
    #expect(throws: RobinError.self) { try APIRoute.validate([collision], pages: [PageCollision()]) }
}

@Test func actionRegistrationRejectsDuplicateTargets() {
    struct ActionPage: Page {
        static let path = "/actions"
        var body: some Component { Text("actions") }
    }
    let registry = ActionRegistry()
    let action = RegisteredAction(path: "/actions/_actions/example") { _, _ in Redirect(to: ActionPage.self) }
    registry.register(action)
    registry.register(action)
    #expect(throws: RobinError.self) { try registry.validate(against: [ActionPage()]) }
}

@Test func magicLinkRedemptionIsSingleUseAndCreatesPersistentSession() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "robin-auth-" + UUID().uuidString + ".sqlite")
    defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + "-wal")); try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + "-shm")) }
    let database = try AccountDatabase(at: url)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let proof = TokenCrypto.randomToken()
    let browser = TokenCrypto.randomToken()
    let session = TokenCrypto.randomToken()
    try await database.createMagicLink(purpose: "sign-up", normalizedEmail: "reader@example.test", displayEmail: "Reader@example.test", tokenDigest: TokenCrypto.digest(proof), expiresAt: now.addingTimeInterval(900))
    #expect(try await database.stageMagicLink(tokenDigest: TokenCrypto.digest(proof), browserDigest: TokenCrypto.digest(browser), challengeID: "challenge-one", now: now, expiresAt: now.addingTimeInterval(600)))
    let challenge = try #require(try await database.challenge(browserDigest: TokenCrypto.digest(browser), now: now))
    let account = try #require(try await database.redeemChallenge(id: "challenge-one", browserDigest: TokenCrypto.digest(browser), sessionDigest: TokenCrypto.digest(session), now: now, sessionExpiresAt: now.addingTimeInterval(30 * 86_400)))
    #expect(challenge.isValid)
    #expect(try await database.hasAccount(email: "reader@example.test"))
    #expect(try await database.accountID(forSession: TokenCrypto.digest(session), now: now) == account)
    #expect(try await database.redeemChallenge(id: "challenge-one", browserDigest: TokenCrypto.digest(browser), sessionDigest: TokenCrypto.digest(TokenCrypto.randomToken()), now: now, sessionExpiresAt: now.addingTimeInterval(30 * 86_400)) == nil)

    let reopened = try AccountDatabase(at: url)
    #expect(try await reopened.accountID(forSession: TokenCrypto.digest(session), now: now) == account)
}

@Test func magicLinksExpireAndUnknownSignInCannotCreateAnAccount() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "robin-expiry-" + UUID().uuidString + ".sqlite")
    defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + "-wal")); try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + "-shm")) }
    let database = try AccountDatabase(at: url)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let token = TokenCrypto.randomToken()
    let browser = TokenCrypto.randomToken()
    try await database.createMagicLink(purpose: "sign-in", normalizedEmail: "nobody@example.test", displayEmail: "nobody@example.test", tokenDigest: TokenCrypto.digest(token), expiresAt: now.addingTimeInterval(900))
    #expect(try await database.stageMagicLink(tokenDigest: TokenCrypto.digest(token), browserDigest: TokenCrypto.digest(browser), challengeID: "expired-challenge", now: now, expiresAt: now.addingTimeInterval(600)))
    #expect(try await database.challenge(browserDigest: TokenCrypto.digest(browser), now: now.addingTimeInterval(601)) == nil)
    #expect(try await database.redeemChallenge(id: "expired-challenge", browserDigest: TokenCrypto.digest(browser), sessionDigest: TokenCrypto.digest(TokenCrypto.randomToken()), now: now.addingTimeInterval(601), sessionExpiresAt: now.addingTimeInterval(30 * 86_400)) == nil)
    #expect(!(try await database.hasAccount(email: "nobody@example.test")))
}

@Test func requestAuthenticationUsesInjectedClockForChallengeAndRedemption() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "robin-injected-clock-" + UUID().uuidString + ".sqlite")
    defer { try? FileManager.default.removeItem(at: url) }
    let database = try AccountDatabase(at: url)
    let instant = Date(timeIntervalSince1970: 1_800_000_000)
    let proof = TokenCrypto.randomToken()
    let browser = TokenCrypto.randomToken()
    try await database.createMagicLink(purpose: "sign-up", normalizedEmail: "clock@example.test", displayEmail: "clock@example.test", tokenDigest: TokenCrypto.digest(proof), expiresAt: instant.addingTimeInterval(900))
    try #require(await database.stageMagicLink(tokenDigest: TokenCrypto.digest(proof), browserDigest: TokenCrypto.digest(browser), challengeID: "clock", now: instant, expiresAt: instant.addingTimeInterval(600)))

    let current = RequestAuth(database: database, browserToken: browser, now: { instant })
    let challenge = try await current.emailChallenge()
    #expect(challenge.isValid)
    let expired = RequestAuth(database: database, browserToken: browser, now: { instant.addingTimeInterval(601) })
    #expect(try await expired.redeem(challenge, sessionToken: TokenCrypto.randomToken()) == nil)
    #expect(!(try await expired.emailChallenge()).isValid)
}

@Test func rateLimitIsAtomicAndResetsAfterItsWindow() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "robin-rate-" + UUID().uuidString + ".sqlite")
    defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + "-wal")); try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + "-shm")) }
    let database = try AccountDatabase(at: url)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    for _ in 0..<5 { #expect(try await database.consumeRateLimit(key: "test", now: now, interval: 60, maximum: 5)) }
    #expect(!(try await database.consumeRateLimit(key: "test", now: now, interval: 60, maximum: 5)))
    #expect(try await database.consumeRateLimit(key: "test", now: now.addingTimeInterval(61), interval: 60, maximum: 5))
}

@Test func concurrentChallengeRedemptionCreatesOnlyOneSession() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "robin-redemption-race-" + UUID().uuidString + ".sqlite")
    defer { try? FileManager.default.removeItem(at: url); try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + "-wal")); try? FileManager.default.removeItem(at: URL(fileURLWithPath: url.path + "-shm")) }
    let database = try AccountDatabase(at: url)
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let proof = TokenCrypto.randomToken()
    let browser = TokenCrypto.randomToken()
    try await database.createMagicLink(purpose: "sign-up", normalizedEmail: "race@example.test", displayEmail: "race@example.test", tokenDigest: TokenCrypto.digest(proof), expiresAt: now.addingTimeInterval(900))
    try #require(await database.stageMagicLink(tokenDigest: TokenCrypto.digest(proof), browserDigest: TokenCrypto.digest(browser), challengeID: "race", now: now, expiresAt: now.addingTimeInterval(300)))
    let sessions = try await withThrowingTaskGroup(of: String?.self, returning: [String?].self) { group in
        for _ in 0..<8 {
            group.addTask {
                try await database.redeemChallenge(id: "race", browserDigest: TokenCrypto.digest(browser), sessionDigest: TokenCrypto.digest(TokenCrypto.randomToken()), now: now, sessionExpiresAt: now.addingTimeInterval(30 * 86_400))
            }
        }
        var results: [String?] = []
        for try await result in group { results.append(result) }
        return results
    }
    #expect(sessions.compactMap { $0 }.count == 1)
}

@Test func archiveRestoreKeepsDataAndInvalidatesBrowserProofs() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "robin-archive-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appending(path: "source/robin.sqlite")
    let archive = root.appending(path: "archive")
    let target = root.appending(path: "restored/robin.sqlite")
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let database = try AccountDatabase(at: source)
    let signupToken = TokenCrypto.randomToken()
    let signupBrowser = TokenCrypto.randomToken()
    let session = TokenCrypto.randomToken()
    try await database.createMagicLink(purpose: "sign-up", normalizedEmail: "restore@example.test", displayEmail: "restore@example.test", tokenDigest: TokenCrypto.digest(signupToken), expiresAt: now.addingTimeInterval(900))
    try #require(await database.stageMagicLink(tokenDigest: TokenCrypto.digest(signupToken), browserDigest: TokenCrypto.digest(signupBrowser), challengeID: "signup", now: now, expiresAt: now.addingTimeInterval(300)))
    let accountID = try #require(await database.redeemChallenge(id: "signup", browserDigest: TokenCrypto.digest(signupBrowser), sessionDigest: TokenCrypto.digest(session), now: now, sessionExpiresAt: now.addingTimeInterval(86_400)))
    let set = AccountSet<Slug>("read-guides")
    let member = MemberRequest(accountID: accountID, database: database)
    let firstGuide = try Slug("quiet-forms")
    try await member[set].insert(firstGuide)
    let pendingToken = TokenCrypto.randomToken()
    let pendingBrowser = TokenCrypto.randomToken()
    try await database.createMagicLink(purpose: "sign-in", normalizedEmail: "restore@example.test", displayEmail: "restore@example.test", tokenDigest: TokenCrypto.digest(pendingToken), expiresAt: now.addingTimeInterval(900))
    try #require(await database.stageMagicLink(tokenDigest: TokenCrypto.digest(pendingToken), browserDigest: TokenCrypto.digest(pendingBrowser), challengeID: "pending", now: now, expiresAt: now.addingTimeInterval(300)))
    try await database.backup(to: archive)
    try await member[set].insert(try Slug("later-guide"))

    try AccountDatabase.restore(archiveAt: archive, to: target)
    let restored = try AccountDatabase(at: target)
    let restoredMember = MemberRequest(accountID: accountID, database: restored)
    #expect(try await restoredMember[set].values() == [firstGuide])
    #expect(try await restored.accountID(forSession: TokenCrypto.digest(session), now: now) == nil)
    #expect(try await restored.challenge(browserDigest: TokenCrypto.digest(pendingBrowser), now: now) == nil)
    #expect(!(try await restored.stageMagicLink(tokenDigest: TokenCrypto.digest(pendingToken), browserDigest: TokenCrypto.digest(pendingBrowser), challengeID: "after-restore", now: now, expiresAt: now.addingTimeInterval(300))))
}

@Test func backupDuringAccountWritesProducesARestorableSnapshot() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "robin-live-backup-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let databaseURL = root.appending(path: "source/robin.sqlite")
    let archiveURL = root.appending(path: "archive")
    let restoredURL = root.appending(path: "restored/robin.sqlite")
    let database = try AccountDatabase(at: databaseURL)
    try await database.createAccount(id: "backup-account")
    let set = AccountSet<Slug>("read-guides")
    let member = MemberRequest(accountID: "backup-account", database: database)

    try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask {
            for index in 0..<64 {
                try await member[set].insert(try Slug("guide-\(index)"))
            }
        }
        group.addTask {
            try await Task.sleep(for: .milliseconds(5))
            try await database.backup(to: archiveURL)
        }
        try await group.waitForAll()
    }

    try AccountDatabase.restore(archiveAt: archiveURL, to: restoredURL)
    let restored = try AccountDatabase(at: restoredURL)
    let values = try await MemberRequest(accountID: "backup-account", database: restored)[set].values()
    let possibleValues = Set(try (0..<64).map { try Slug("guide-\($0)") })
    #expect(values.isSubset(of: possibleValues))
    #expect(values.count <= possibleValues.count)
}
