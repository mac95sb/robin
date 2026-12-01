import Foundation

/// Renders page metadata, structured data, and body markup for a public origin.
public enum DocumentRenderer {
    public static func html(page: any Page, site: Metadata, theme: Theme, origin: URL, context: RenderContext = .init()) -> String {
        let overlay = page.metadata
        let title = overlay.title ?? site.title ?? site.siteName ?? "Website"
        let documentTitle: String
        if overlay.title != nil, let siteName = site.siteName, case let .pageThenSite(separator) = site.titlePattern {
            let suffix = separator + siteName
            documentTitle = title.hasSuffix(suffix) ? title : title + suffix
        } else { documentTitle = title }

        let description: String? = inherited(.description, overlay.description, site.description, page: overlay)
        let canonicalURL = inherited(.canonicalURL, overlay.canonicalURL, site.canonicalURL, page: overlay)
            ?? origin.appending(path: page.routePath.description == "/" ? "" : String(page.routePath.description.dropFirst()))
        let image: URL? = inherited(.image, overlay.image, site.image, page: overlay)
        let imageAlt: String? = inherited(.imageAlt, overlay.imageAlt, site.imageAlt, page: overlay)
        let publisher: Publisher? = inherited(.publisher, overlay.publisher, site.publisher, page: overlay)
        let author: Author? = inherited(.author, overlay.author, site.author, page: overlay)
        let datePublished: String? = inherited(.datePublished, overlay.datePublished, site.datePublished, page: overlay)
        let dateModified: String? = inherited(.dateModified, overlay.dateModified, site.dateModified, page: overlay)
        let robots: Robots? = inherited(.robots, overlay.robots, site.robots, page: overlay)
        let language = overlay.language ?? site.language ?? "en"
        let canonical = canonicalURL.absoluteString

        var head = "<meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"><title>\(Text.escape(documentTitle))</title>"
        head += "<link rel=\"canonical\" href=\"\(Text.escape(canonical))\"><meta property=\"og:title\" content=\"\(Text.escape(documentTitle))\"><meta property=\"og:type\" content=\"\((overlay.openGraphType ?? site.openGraphType) == .article ? "article" : "website")\">"
        if let description {
            head += "<meta name=\"description\" content=\"\(Text.escape(description))\"><meta property=\"og:description\" content=\"\(Text.escape(description))\">"
        }
        if let image {
            head += "<meta property=\"og:image\" content=\"\(Text.escape(image.absoluteString))\">"
            if let imageAlt { head += "<meta property=\"og:image:alt\" content=\"\(Text.escape(imageAlt))\">" }
        }
        if robots == .noIndex { head += "<meta name=\"robots\" content=\"noindex, nofollow\">" }
        head += "<script src=\"https://cdn.jsdelivr.net/npm/@tailwindcss/browser@4\"></script><style type=\"text/tailwindcss\">\(stylesheet(theme))</style><noscript><style>.robin-enhancement{display:none}</style></noscript>"
        let schemas = overlay.structuredData.isEmpty ? site.structuredData : overlay.structuredData
        for item in schemas {
            if let json = structuredData(item, siteName: site.siteName, title: title, description: description, canonical: canonical, image: image, imageAlt: imageAlt, publisher: publisher, author: author, datePublished: datePublished, dateModified: dateModified) {
                head += "<script type=\"application/ld+json\">\(json)</script>"
            }
        }
        head += "<script src=\"\(RobinAssets.runtimePath)\" defer></script>"
        return "<!doctype html><html lang=\"\(Text.escape(language))\"><head>\(head)</head><body>\(page.render(into: context))</body></html>"
    }

    private static func inherited<Value>(_ field: MetadataField, _ pageValue: Value?, _ siteValue: Value?, page: Metadata) -> Value? {
        page.clearing.contains(field) ? nil : (pageValue ?? siteValue)
    }

    private static func stylesheet(_ theme: Theme) -> String {
        let colors = theme.colors
        func color(_ value: AdaptiveColor, _ lightFallback: String, _ darkFallback: String) -> (String, String) {
            (safeColor(value.light, lightFallback), safeColor(value.dark, darkFallback))
        }
        let canvas = color(colors.canvas, "#FFFFFF", "#171717")
        let surface = color(colors.surface, "#F5F5F5", "#262626")
        let ink = color(colors.ink, "#171717", "#FAFAFA")
        let muted = color(colors.muted, "#525252", "#D4D4D4")
        let border = color(colors.border, "#737373", "#A3A3A3")
        let accent = color(colors.accent, "#1E40AF", "#93C5FD")
        let onAccent = color(colors.onAccent, "#FFFFFF", "#171717")
        func variables(_ appearance: Int) -> String {
            let values = [canvas, surface, ink, muted, border, accent, onAccent].map { appearance == 0 ? $0.0 : $0.1 }
            return "--canvas:\(values[0]);--surface:\(values[1]);--ink:\(values[2]);--muted:\(values[3]);--border:\(values[4]);--accent:\(values[5]);--on-accent:\(values[6]);"
        }
        return """
        @theme {
          --color-canvas: var(--canvas);
          --color-surface: var(--surface);
          --color-ink: var(--ink);
          --color-muted: var(--muted);
          --color-border: var(--border);
          --color-accent: var(--accent);
          --color-on-accent: var(--on-accent);
          --font-display: system-ui, sans-serif;
          --font-body: system-ui, sans-serif;
        }
        @utility robin-state-xl { font-size: 1.25rem; }
        @utility robin-state-four-xl { font-size: 2.25rem; }
        @layer base {
          :root { color-scheme: light dark; \(variables(0)) }
          @media (prefers-color-scheme: dark) { :root { \(variables(1)) } }
          body { font: 1rem system-ui; margin: auto; max-width: 70rem; padding: 1rem; background: var(--canvas); color: var(--ink); }
          a { color: var(--accent); }
          :focus-visible { outline: 3px solid var(--accent); outline-offset: 3px; }
          label { display: block; margin-block: 1rem; }
          button, input, textarea { font: inherit; }
          textarea { min-height: 8rem; }
        }
        @layer components {
          .robin-navigation { display: flex; flex-wrap: wrap; align-items: center; gap: 0.75rem; margin-block: 1rem; }
          .robin-link + .robin-link { margin-inline-start: 0.75rem; }
          .prose { max-width: 65ch; line-height: 1.75; }
          .prose p { margin-block: 1.25em; }
          .prose h2, .prose h3 { line-height: 1.2; }
        }
        """
    }

    private static func safeColor(_ value: String, _ fallback: String) -> String {
        value.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) == nil ? fallback : value
    }

    private static func structuredData(_ item: StructuredData, siteName: String?, title: String, description: String?, canonical: String, image: URL?, imageAlt: String?, publisher: Publisher?, author: Author?, datePublished: String?, dateModified: String?) -> String? {
        var object: [String: Any] = ["@context": "https://schema.org"]
        switch item {
        case .webSite:
            object["@type"] = "WebSite"
            object["name"] = siteName ?? title
            object["url"] = canonical
            if let description { object["description"] = description }
            if let publisher { object["publisher"] = identity(publisher) }
        case let .article(headline, section):
            object["@type"] = "Article"
            object["headline"] = headline ?? title
            object["url"] = canonical
            if let description { object["description"] = description }
            if let section { object["articleSection"] = section }
            if let image { object["image"] = image.absoluteString }
            if let imageAlt { object["imageAlt"] = imageAlt }
            if let publisher { object["publisher"] = identity(publisher) }
            if let author { object["author"] = identity(author) }
            if let datePublished { object["datePublished"] = datePublished }
            if let dateModified { object["dateModified"] = dateModified }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), let json = String(data: data, encoding: .utf8) else { return nil }
        return json.replacingOccurrences(of: "<", with: "\\u003c").replacingOccurrences(of: ">", with: "\\u003e").replacingOccurrences(of: "&", with: "\\u0026").replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }

    private static func identity(_ value: Publisher) -> [String: String] {
        switch value {
        case let .organization(name): ["@type": "Organization", "name": name]
        case let .person(name): ["@type": "Person", "name": name]
        }
    }

    private static func identity(_ value: Author) -> [String: String] {
        switch value {
        case let .organization(name): ["@type": "Organization", "name": name]
        case let .person(name): ["@type": "Person", "name": name]
        }
    }
}
