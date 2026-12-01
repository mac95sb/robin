enum RouteValidator {
    static func validate(_ pages: [any Page]) throws {
        var registered = Set<String>()
        for page in pages {
            let path = page.routePath.description
            guard path.hasPrefix("/"), !path.contains("?"), !path.contains("#"), !path.contains("//"),
                  path.split(separator: "/").allSatisfy({ $0 != "." && $0 != ".." }) else {
                throw RobinError.invalidRoute("Invalid absolute route path '\(path)'")
            }
            guard !path.hasPrefix("/_web/") && path != "/api/guides" else {
                throw RobinError.invalidRoute("Route '\(path)' is reserved by Robin")
            }
            let canonical = path == "/" ? "/" : String(path.dropLastWhile { $0 == "/" })
            guard registered.insert(canonical).inserted else { throw RobinError.invalidRoute("Duplicate route '\(canonical)'") }
        }
    }
}

private extension String {
    func dropLastWhile(_ predicate: (Character) -> Bool) -> String {
        var result = self
        while let last = result.last, predicate(last) { result.removeLast() }
        return result
    }
}
