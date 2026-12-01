import Foundation

private struct ExportRoute: Codable {
    let path: String
    let method: String?
    let delivery: String
    let reason: String?
}

private struct ExportManifest: Codable {
    let version: Int
    let files: [String]
}

/// Writes deterministic HTML for routes without request-time dependencies.
public enum SiteExporter {
    /// Exports eligible pages and a machine-readable inventory from the command-line arguments.
    public static func export<Site: Website>(_ site: Site, arguments: [String]) throws {
        try export(site, arguments: arguments, environment: RuntimeEnvironment.load())
    }

    static func export<Site: Website>(_ site: Site, arguments: [String], environment: [String: String]) throws {
        (site as? any GeneratedWebsiteIndex)?.registerRobinDeclarations()
        try site.validate()
        try RouteValidator.validate(site.pages.pages)
        try APIRoute.validate(site.apiRoutes, pages: site.pages.pages)
        var output: URL?
        var requestedPath: String?
        var index = 0
        while index < arguments.count {
            switch arguments[index] {
            case "--output":
                index += 1
                guard arguments.indices.contains(index) else { throw RobinError.io("--output requires a directory") }
                output = URL(fileURLWithPath: arguments[index], relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath)).standardizedFileURL
            case "--route":
                index += 1
                guard arguments.indices.contains(index) else { throw RobinError.io("--route requires a path") }
                requestedPath = arguments[index]
            default: throw RobinError.io("Unknown export option: \(arguments[index])")
            }
            index += 1
        }
        guard let output else { throw RobinError.io("Use swift run Fieldnotes export --output <directory>") }
        let origin = try parseOrigin(environment["PUBLIC_ORIGIN"] ?? "http://127.0.0.1:8080", setting: "PUBLIC_ORIGIN")
        let liveOrigin = try environment["LIVE_ORIGIN"].map { try parseOrigin($0, setting: "LIVE_ORIGIN") }
        var routes = site.pages.pages.map { page -> ExportRoute in
            let path = page.routePath.description
            let reason = reason(for: page)
            return ExportRoute(path: path, method: "GET", delivery: reason == nil ? "static" : "live", reason: reason)
        }
        routes.append(contentsOf: site.apiRoutes.map { api in
            ExportRoute(path: api.path, method: api.method.rawValue, delivery: "live", reason: "JSON API routes are served dynamically")
        })
        routes.append(contentsOf: [
            ExportRoute(path: "/_web/health/live", method: "GET", delivery: "live", reason: "health endpoint is request-time"),
            ExportRoute(path: "/_web/health/ready", method: "GET", delivery: "live", reason: "health endpoint is request-time"),
            ExportRoute(path: RobinAssets.runtimePath, method: "GET", delivery: "asset", reason: nil),
        ])
        if let requestedPath, let route = routes.first(where: { $0.path == requestedPath }), route.delivery == "live" {
            throw RobinError.io("Cannot export \(requestedPath): \(route.reason ?? "the route needs request-time rendering")")
        }
        let selected = routes.filter { $0.delivery == "static" && (requestedPath == nil || $0.path == requestedPath) }
        guard !selected.isEmpty else { throw RobinError.io("No exportable route matched the request") }
        let liveRoutes = Set(routes.filter { $0.delivery == "live" && $0.method == "GET" }.map(\.path))
        let parent = output.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        let stage = parent.appending(path: ".\(output.lastPathComponent).robin-stage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stage) }
        var files: [String] = []
        let asset = stage.appending(path: String(RobinAssets.runtimePath.dropFirst()))
        try FileManager.default.createDirectory(at: asset.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(RobinAssets.runtimeScript.utf8).write(to: asset, options: .atomic)
        files.append(String(RobinAssets.runtimePath.dropFirst()))
        for route in selected {
            guard let page = site.pages.pages.first(where: { $0.routePath.description == route.path }) else { continue }
            let relative = route.path == "/" ? "index.html" : String(route.path.dropFirst()) + "/index.html"
            let destination = stage.appending(path: relative)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            let context = RenderContext(liveOrigin: liveOrigin, liveRoutes: liveRoutes)
            let html = DocumentRenderer.html(page: page, site: site.metadata, theme: site.theme, origin: origin, context: context)
            try Data(html.utf8).write(to: destination, options: .atomic)
            files.append(relative)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(routes).write(to: stage.appending(path: "routes.json"), options: .atomic)
        files.append("routes.json")
        try encoder.encode(ExportManifest(version: 1, files: files.sorted())).write(to: stage.appending(path: ".robin-export.json"), options: .atomic)
        if FileManager.default.fileExists(atPath: output.path) {
            let manifestURL = output.appending(path: ".robin-export.json")
            guard let data = try? Data(contentsOf: manifestURL), let prior = try? JSONDecoder().decode(ExportManifest.self, from: data), prior.version == 1 else {
                throw RobinError.io("Refusing to overwrite a directory without Robin's export manifest")
            }
            let names = try FileManager.default.contentsOfDirectory(atPath: output.path)
            let known = Set(prior.files + [".robin-export.json"])
            let unrelated = names.filter { name in !known.contains(name) && !prior.files.contains(where: { $0.hasPrefix(name + "/") }) }
            guard unrelated.isEmpty else { throw RobinError.io("Refusing to overwrite unrelated files: \(unrelated.sorted().joined(separator: ", "))") }
            try FileManager.default.removeItem(at: output)
        }
        try FileManager.default.moveItem(at: stage, to: output)
        print("Exported \(selected.count) pages to \(output.path)")
    }

    private static func parseOrigin(_ value: String, setting: String) throws -> URL {
        guard let origin = URL(string: value), ["http", "https"].contains(origin.scheme?.lowercased() ?? ""),
              origin.host != nil, origin.user == nil, origin.password == nil,
              origin.path.isEmpty || origin.path == "/", origin.query == nil, origin.fragment == nil else {
            throw RobinError.io("\(setting) must be an absolute HTTP or HTTPS origin without a path, credentials, query, or fragment")
        }
        return origin
    }

    private static func reason(for page: any Page) -> String? {
        if page.routeAccess == .signedIn { return "the page requires a signed-in account" }
        if Mirror(reflecting: page).children.contains(where: { $0.value is any AnyLoaded }) {
            return "the page reads request-scoped data"
        }
        if case let .requestTime(reason) = page.staticExportBehavior { return reason }
        return nil
    }
}
