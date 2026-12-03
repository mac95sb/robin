# Robin

Robin is a SwiftPM framework for server-rendered websites, static publishing, and small web apps. The public product and module are named `Robin`. The companion starter is Fieldnotes in the `robin-template` repository.

## Build and document

```sh
swift test
swift package --allow-writing-to-package-directory generate-documentation --target Robin
```

Use the [DocC guide](Sources/Robin/Documentation.docc/Robin.md) for page, form, API, metadata, identity, and export examples. The [operations guide](Sources/Robin/Documentation.docc/Operations.md) covers Linux hosting, health checks, SMTP, project-local `.env` settings, backups, and restore.

Robin's SwiftPM build plugin validates Fieldnotes-style Markdown and uses SwiftSyntax to index page actions. It does not compile Tailwind. Documents use Tailwind's browser CDN and Robin's inline theme rules; the CDN requires internet access and Tailwind recommends it for development, not production. A production stylesheet system remains future work.

Robin uses [SQLite.swift](https://github.com/stephencelis/SQLite.swift) for typed SQL bindings, serialized connections, transactions, and SQLite’s online backup API. The framework no longer imports or maintains its own SQLite C module; SQLite.swift supplies its platform-specific SQLite integration. SQLite.swift is MIT licensed and its upstream license remains with the SwiftPM dependency.

## Licenses

Robin is MIT licensed. SwiftPM dependencies keep their upstream license files and notices; the resolved dependency versions are recorded in `Package.resolved`. Tailwind is loaded from its [browser CDN](https://tailwindcss.com/docs/installation/play-cdn); Robin does not redistribute its source or binaries.

Robin's small inline icon set follows [Lucide](https://github.com/lucide-icons/lucide). Lucide is ISC licensed; its `info`, `moon`, and `sun` icons include Feather-derived portions under MIT. The `menu` drawing follows Lucide's ISC-licensed icon. License notices for these embedded paths:

```text
ISC License
Copyright (c) 2026 Lucide Icons and Contributors

Permission to use, copy, modify, and/or distribute this software for any
purpose with or without fee is hereby granted, provided that the above
copyright notice and this permission notice appear in all copies.

THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.

The info, moon, and sun icons are derived from the Feather project:

The MIT License (MIT)
Copyright (c) 2013-present Cole Bemis

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Tests

Run `swift test` in each package. Robin's 52 framework tests cover HTML rendering, native dialogs and popovers, page and action registration, Markdown collections, metadata, typed JSON APIs, form validation, request-local loading, account isolation, concurrent and persistent SQLite writes, authentication expiry and replay, backup and restore, SMTP behavior, and project-local environment files. The compiled DocC example is tested too.

Fieldnotes' 14 tests check the example app as a consumer: its page and API registrations, five quick tips and four Markdown guides, separate tips and guide sections, ordinary-link card navigation, native contact form and typed action, stored and page-local state, metadata defaults, escaped content, and the 13-page static export.

## Release readiness

Robin is a local v1.0.0 candidate. It is not ready for release until every gate passes.

| Gate | Status | Open evidence |
|---|---|---|
| V01 Package and distribution | Partial | A fresh copy at `/private/tmp/robin-fieldnotes-template-clean-20261121/app` built and ran with `swift run` on Darwin ARM64, macOS 27.2, Swift 6.4.2, using the current sibling Robin checkout. Its homepage and five-item tips API returned HTTP 200. On Dec 1, the configured Robin `origin` was reachable but points at the older `6ba96cc` baseline, not this local framework commit (`934c1af`); the configured template `origin` does not exist on Forgejo. Neither remote has a 1.0.0 tag. A versioned external consumer therefore remains unverified; do not publish or tag until the remote repositories and candidate source are reconciled and all other gates pass. |
| V02 Authoring and registration | Verified | All Fieldnotes pages compile with direct `Self.markRead`, inferred forms, and a private loader. A first-request action POST resolves its owner and returns 401 before any page GET. Duplicate route and action checks report the conflict; form/API invalid fields return useful errors. Tests confirm separate page state, form values, and concurrent loader contexts stay isolated. |
| V03 Publishing | Verified | Standard YAML guides add, edit, and remove through rebuilds; invalid YAML and duplicate slugs produce file-specific errors. Tests cover routes and both guide collections, escaped Markdown, inherited and fallback JSON-LD, omitted optionals, and script-sensitive text. The sample pages match between live HTTP and export. |
| V04 API routes | Verified | Current live HTTP requests returned 200 for `GET /api/tips` with five entries, `GET /api/guides` with four entries, and both health routes. The broader acceptance run covers signed-out 401, signed-in writes, field validation 422, malformed JSON 422, unsupported media 415, CSRF and foreign-origin 403, oversized-body 413, 405, and 404. The default emits no CORS headers; APIs remain live routes in static export. |
| V05 Static and live delivery | Verified | The current template's `swift run Fieldnotes export` completed on macOS and Ubuntu without database or mail settings and exported 13 pages, including the tip index, tip details, guide index, and Markdown articles. API routes remain live rather than becoming HTML files. The broader acceptance run also checks split-origin links, deterministic output, protected-route rejection, canonical 308, 405 with Allow, bodyless HEAD, and byte-for-byte live/export equality for exportable pages. |
| V06 UI and CSS | Verified | Robin anchors native popovers beneath their triggers, clamps them to the viewport, and dismisses native dialogs on backdrop clicks. In the ChatGPT browser, the 939 × 756 desktop view showed the topic popover 8 px below its trigger; the About icon sits in the footer, and clicking outside its modal closed it and returned focus. At 390 × 844, the compact header had no horizontal overflow and its menu displayed all six navigation links in a vertical list. The stored dark-appearance `@State` was toggled, survived a page change and reload in both directions, and was restored to dark. With an isolated temporary account, the page-local unread filter hid a read guide, then reset after navigating away and back while the saved reading history remained. VoiceOver spoke the guide links and their names, the expanded topic button, and the dialog’s Done button; Tab and Enter opened and closed the dialog, returning focus to its trigger. A live guide renders as links and article text without client-side JavaScript; native contact POST/redirect behavior without JavaScript is recorded under V07. |
| V07 Forms and mail | Verified | On the latest clean copy, a URL-encoded contact request with no JavaScript executed performed GET 200 → POST 303 → GET 200, displayed the one-time notice, and placed the message in the local development inbox. The ChatGPT browser verifies native email validation. Earlier browser checks also verified From/To/Reply-To. HTTP checks cover retained validation errors, whitespace, duplicate fields, CSRF, 65,536-byte limit, and the five-per-hour rate limit. Local authenticated STARTTLS and implicit-TLS relay tests cover trust, rejection, timeout, ambiguous delivery, and response limits. |
| V08 Identity | Verified | On the latest clean copy, HTTP sign-up delivered a link to the local inbox; the link GET redirected to a confirmation page without signing in, confirmation POST returned 303, and the dashboard then returned 200. Replaying the link showed the expired/used page and a fresh cookie jar remained signed out (dashboard 302). Existing tests cover expiry with injected time, concurrent redemption, rollback, sign-out/sign-in, cookie flags, generic unknown-address acknowledgements, foreign-origin rejection, redacted logs, and production inbox isolation. |
| V09 Data and concurrency | Verified | On the current isolated HTTP instance, two accounts marked different guides; each dashboard showed only its own history, and two concurrent duplicate POSTs left one set entry. After stopping and restarting that process with the same temporary database, both accounts signed in again and retained their separate reading histories. The regression suite also covers cancelled-write rollback, overlapping request-loader isolation, 500-row bounded cleanup, readiness, migration rollback, unsupported-schema rejection, online backup during writes, and restore with proof invalidation. Cross-host restore is tracked under V10. |
| V10 Operations | Partial | On Dec 1, a fresh Ubuntu 24.04 ARM64 Docker scratch build and dependency resolution passed all 14 Fieldnotes tests; a fresh Ubuntu 24.04 x86-64 Docker scratch build and dependency resolution passed all 52 Robin tests. Earlier evidence: Robin and Fieldnotes pass on Ubuntu 24.04 ARM64 with 52 and 14 tests. Optimized Linux checks served the homepage, a tip, a guide, the tips API, and both health routes with HTTP 200; static export produced 13 pages. Earlier checks cover systemd 255 restart, native contact submission, HTTPS proxy, and backup/restore. A synthetic account backup moved between two Ubuntu containers and its reading data restored correctly; this is not a second physical host. Real provider SMTP delivery, upgrade rollback, and restore onto a physical independent host remain unverified. Production sender/origin setup is also unverified. |
| V11 Docs and compatibility | Partial | On Dec 1, DocC generated the API and operations guides warning-free after correcting two `@Step` directive warnings in the tutorial. The docs example tests pass as part of Robin's 52-test suite. Robin's 52 tests pass on macOS 27.2; Fieldnotes' 14 tests pass on macOS 27.2 and Ubuntu 24.04 ARM64. The host is macOS 27.2, so runtime behavior on the documented macOS 14 minimum remains unverified. A clean, versioned external consumer has not been checked because the configured template repository is missing and the available Robin remote is not the local candidate. |

Publish and tag only after every other release gate passes. Do not deploy a public service without separate authorization.

## Post-1.0.0 ideas

These are future projects, not v1.0.0 release requirements.

- [ ] **WASM-powered Robin inspector for the portfolio.** After Robin 1.0.0 is released, explore a WebAssembly build of Robin's compiler/renderer and integrate it into the portfolio site as an interactive “dev mode.” A toggle would reveal hover targets for page elements and components. Hovering a target would show the corresponding Swift Robin source; a Play action would compile/render it with the WASM builder and display the generated HTML, CSS, JavaScript, and other relevant output. Design a source-to-render mapping that works for nested components, and define a sandbox and clear limits for compiling or running user-visible examples in the browser. Keep this separate from the Robin 1.0.0 release scope.
