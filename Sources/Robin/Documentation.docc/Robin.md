# ``Robin``

Robin is a Swift framework for server-rendered websites, static publishing, and small web applications. It includes typed pages and forms, JSON routes, Markdown rendering, request-scoped loaders, SQLite account sets, and email-link sign-in.

> Important: Robin v1.0.0 is not ready for production. Several acceptance gates remain open, including a real SMTP provider check, accessibility review, and a fresh HTTPS Linux deployment. See the release-readiness table in the repository README before relying on the framework for private data.

## Create a website

Register pages from a ``Website`` and provide an executable entry point:

```swift
import Robin

@main
struct Example: Website {
    let metadata = Metadata(siteName: "Example", title: "Example")

    var pages: some Routes {
        HomePage()
    }
}

struct HomePage: Page {
    static let path = "/"

    var body: some Component {
        Main {
            Heading("Hello, Robin")
        }
    }
}
```

Run `swift run` to start a loopback preview. Set `PORT`, `HOST`, `PUBLIC_ORIGIN`, and `DATA_DIR` for the local server. The site stores its SQLite database outside `.build` with owner-only file permissions.

## Pages, forms, and actions

Robin renders native links and forms. The request handler requires the session-bound token to match the host-only, SameSite cookie; a concrete `Origin` must also match the site origin. Embedded browsers that omit `Origin` or serialize an opaque origin as `null` can still submit the native form with the matching token. Contact and authentication forms do not rely on JavaScript. Robin applies `Field` validation, preserves submitted values on a 422 response, redirects after a successful POST, and rejects repeated mutation fields.

## API index

Start with ``Website`` and ``Page`` to register a site. Compose page bodies from ``Component`` values using ``ViewBuilder``. Use ``State`` with ``Binding`` for browser state and typed style modifiers. Submit changes with ``Form`` and a page ``Action``. Use ``MarkdownCollection`` and ``Metadata`` for publishing, ``APIRoute`` for JSON endpoints, and ``AccountSet`` for member-owned data.

The generated Swift API index also includes ``Request``, ``Loaded``, ``Auth``, ``AccountDatabase``, ``SiteExporter``, and ``SMTPEmailSender``.

Use `@Loaded` for values read before rendering. The current server resolves each declared loader for the current request and provides its value through a task-local render scope. `AccountSet` reads and writes are scoped to the account resolved from a verified session. Account-set inserts are unique and idempotent.

The Fieldnotes build plugin uses SwiftSyntax to index static actions in page declarations. It generates typed references to those properties and registers the Swift property name before the server or exporter evaluates routes. This keeps the direct `Form(Self.markRead, values: ...)` spelling and produces `/dashboard/_actions/markRead` without an explicit name. A private or file-private action property, duplicate action input on one page, or missing app entry point produces a build diagnostic. Form inputs use `Codable` models and `@Field` rules; `FormFields` projects values through typed key paths, so field access needs no generated declarations. Robin finds `@Loaded` wrappers on each page instance and resolves them into that request's task-local scope, including wrappers stored in private properties.

## Markdown collections and publishing validation

Declare a `FrontMatter` type for the fields used by a Markdown collection. Implement `validate()` when the page needs required text or other content-specific rules:

```swift
struct GuideFields: FrontMatter {
    let slug: String
    let title: String
    let summary: String

    func validate() throws {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RobinError.io("Guide title and summary are required")
        }
    }
}

let guides = MarkdownCollection<GuideFields>("Content/Guides", id: \.slug, bundle: .module)
```

The `RobinContentPlugin` attached by the Fieldnotes manifest validates `Content/Guides/*.md` during SwiftPM builds. It checks YAML mapping syntax, required string fields, slug syntax and uniqueness, and unsafe link schemes, and prints path/line diagnostics. Markdown files are declared as build inputs so additions and edits rerun the check. Also call `try guides.validate()` from `Website.validate()` for the runtime parser's full UTF-8, YAML decoding, and custom `FrontMatter.validate()` checks; Robin invokes the website hook before serving and before static export. The reader and build plugin use Yams, so quoted values, multiline scalars, and collections follow standard YAML decoding. A collection reads its files when initialized, so create a new collection when a test or tool needs to observe edits.

## Document metadata

`Metadata` values inherit from the site unless a page supplies an override. Optional fields such as description, canonical URL, image and alt text, publisher, author, robots, and publication dates can be cleared explicitly with `clearing: [.description]`. A missing page canonical URL is derived from the configured origin and registered route. `StructuredData.article(headline:section:)` overlays its headline and section on the resolved article; the headline defaults to the page title, while the document title keeps its site suffix. Organization and Person identities are emitted as typed Schema.org objects. JSON-LD uses absolute canonical and image URLs and escapes script-sensitive characters.

## Theme colors

`ThemeColors` supplies adaptive light and dark values for canvas, surface, ink, muted ink, border, accent, and on-accent. The defaults follow Robin's v1 palette; a site can override individual values, as Fieldnotes does for its green accent.

| Token | Light | Dark |
| --- | --- | --- |
| Canvas | `#FFFFFF` | `#171717` |
| Surface | `#F5F5F5` | `#262626` |
| Ink | `#171717` | `#FAFAFA` |
| Muted | `#525252` | `#D4D4D4` |
| Border | `#737373` | `#A3A3A3` |
| Accent | `#1E40AF` | `#93C5FD` |
| On-accent | `#FFFFFF` | `#171717` |

The typed color modifiers emit names such as `text-muted` and `bg-surface`. Robin accepts six-digit hexadecimal colors and falls back to the corresponding default when a value is malformed, so a theme value cannot inject CSS. The versioned fixture at `Tests/RobinTests/Fixtures/theme-v1.css` records these defaults. Robin includes the Tailwind browser CDN and a small `text/tailwindcss` theme block in each rendered document; static exports include the same markup. This keeps setup to SwiftPM and lets the template use Tailwind utilities immediately. The CDN compiles styles in the browser, requires an internet connection, and Tailwind documents this mode for development rather than production. A production CSS pipeline is future work.

## Native browser components

Use browser APIs directly when their built-in keyboard and focus behavior fits the page. A popover uses the HTML popover API, so the trigger works without Robin JavaScript. Robin anchors the popover below its trigger, keeps it within the viewport, and recalculates its position after resizing. A dialog uses `HTMLDialogElement.showModal()`; its trigger is hidden until Robin's runtime can open the dialog. The browser supplies Escape handling, modal focus behavior, light dismissal for `popover="auto"`, and `method="dialog"` closing. Robin dialogs also close when the reader clicks the backdrop outside the dialog surface.

``LucideIcon`` provides a small inline SVG set for buttons and toggles. The SVG is decorative, so give the containing control an accessible text label. Fieldnotes uses a labeled icon button for its About dialog and a popover for the mobile navigation; the menu links remain native links.

```swift
PopoverTrigger("How we choose topics", target: "guide-principles")
Popover("guide-principles") {
    Paragraph("Each guide focuses on one useful practice.")
}

Disclosure("What happens next?") {
    Paragraph("The browser opens and closes this detail without JavaScript.")
}

DialogTrigger("About this site", target: "about")
Dialog("about", title: "About this site") {
    Stack {
        Paragraph("A short note about the project.")
        DialogClose("Done")
    }
}

PopoverTrigger("Open navigation", target: "site-menu", icon: .menu)
Popover("site-menu") {
    Navigation(label: "Mobile menu") {
        Link("Home", to: HomePage.self)
    }
}
```

``Link`` also accepts a component builder, which makes a whole card one link while keeping the content semantic:

```swift
Link(to: GuidePage(guide: guide)) {
    Article {
        Heading(guide.fields.title, level: 2)
        Paragraph(guide.fields.summary)
    }
}
```

## Browser state

Use `@State` for a value owned by a component and pass its projected `Binding` to a child that changes it. Use `.local(_:)` to restore a value from browser storage after navigation:

```swift
struct SiteLayout<Content: Component>: Component {
    @State(storage: .local("site.darkAppearance")) private var darkAppearance = false
    let content: Content

    var body: some Component {
        Stack {
            Toggle("Dark appearance", isOn: $darkAppearance, controlsColorScheme: true)
            content
        }
    }
}
```

Robin emits the finite state operations used by built-in controls. With scripting blocked, pages still render their default state and native links and forms continue to work; enhancement-only controls are disabled.

Use an ordinary `@State` property for a page-local example, such as Fieldnotes' unread-only filter. Use ``StateStorage/local(_:)`` for a preference that should survive navigation and reloads. The color-scheme toggle follows the system preference until the reader chooses a theme.

## Typed JSON APIs

Register routes through `Website.apiRoutes`. Handlers receive a typed body and the request context, including path and query values. Path segments may use `{name}` placeholders. Use `Request.query(_:as:)` for a single scalar query parameter; repeated or malformed scalar values return a validation error.

```swift
struct Greeting: Codable, Sendable {
    let name: String
}

let greeting = APIRoute(.post, path: "/api/greeting") { (input: Greeting, _: Request) in
    ["message": "Hello, \(input.name)"]
}
```

Successful API responses are direct JSON values. Framework failures use an `error` envelope. Signed-in routes check the session on every request, and authenticated mutations check the CSRF header and origin. CORS headers are not emitted by default. The route inventory is written to `routes.json` by static export.

## Identity and data

`Auth.magicLinks(afterRequest:confirmation:afterVerification:)` enables the built-in sign-up, sign-in, confirm, and sign-out forms. The development server sends a short-lived link to an in-process mailbox at `/_web/mailbox`; that route is available only when `WEB_ENV=development` and `HOST` is loopback. Opening a link stages a browser-bound challenge. Confirmation requires a separate POST, and account creation, proof consumption, and session issuance happen in one SQLite transaction. Link and session tokens are stored as SHA-256 digests.

`SiteServer(website:now:)` accepts a sendable date provider for deterministic expiry, session, and rate-limit behavior. The default provider reads the current system time. Tests can supply a fixed date and advance it between requests.

The local email limiter allows five requests per address per 15 minutes. Contact actions may declare `.contact`, which allows five accepted actions per address per hour. These address-based buckets are persisted. The server has no per-IP limits or recurring cleanup job; startup cleanup is bounded. `SiteServer(website:now:)` accepts an injectable date provider for deterministic tests. `WEB_ENV=production` requires an HTTPS `PUBLIC_ORIGIN`, a Base64 `WEB_SECRET` with at least 32 bytes, `MAIL_FROM`, `EDITOR_EMAIL`, and `SMTP_HOST`. Robin accepts only STARTTLS or implicit TLS, verifies the relay certificate and hostname, and sends optional AUTH credentials only after TLS is active. A contact delivery failure returns a recoverable page containing the submitted draft; Robin does not retry because the relay may have accepted the message before the connection failed. The in-memory development inbox is available only on loopback and is cleared when the process restarts.

The public `Mail` service accepts an explicit sender and a `MailTransport`. `SMTPEmailSender` can be configured with `SMTPConfiguration` for a direct SMTP connection. It supports STARTTLS, implicit TLS, and unauthenticated plaintext for loopback relays; it refuses SMTP AUTH over plaintext. Messages include a plain-text and HTML alternative, a distinct Reply-To when supplied, and a bounded subject header.

## Export and operations

Run `swift run Fieldnotes export --output <directory>` from the Fieldnotes package. The exporter writes deterministic public pages, the browser runtime, and a machine-readable route inventory without opening SQLite or reading mail settings. It classifies built-in components by their rendering dependencies. A custom component stays live until it conforms to ``StaticExportProviding`` and declares deterministic output. Forms, flash notices, authenticated pages, loaders, and APIs stay live with a reason in the inventory. An explicit `--route` for a live page fails.

Set `PUBLIC_ORIGIN` to the canonical origin used in page metadata. For split hosting, set `LIVE_ORIGIN` to the app origin; links made with `Link` and Markdown links that target a live page become absolute URLs to that origin. Without `LIVE_ORIGIN`, links remain same-origin for a host that serves both static files and live routes. Static pages link to Tailwind's browser CDN.

The server exposes JSON liveness and readiness at `/_web/health/live` and `/_web/health/ready`. Readiness checks the database. SIGTERM and SIGINT stop new accepts and drain the bounded worker pool. `AccountDatabase.backup(to:)` uses SQLite's online backup API; `AccountDatabase.restore(archiveAt:to:)` validates and stages a restore, then invalidates browser proofs. See <doc:Operations> for Linux deployment, backup, and restore steps. Do not expose the preview server directly to the internet.
