import Foundation
import SwiftParser
import SwiftSyntax
import Yams

@main
struct RobinBuildTool {
    static func main() {
        guard CommandLine.arguments.count >= 4 else {
            fail("RobinBuildTool expects a Markdown directory, output marker, generated source, and Swift source files")
        }
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let marker = URL(fileURLWithPath: CommandLine.arguments[2])
        let generated = URL(fileURLWithPath: CommandLine.arguments[3])
        let sources = CommandLine.arguments.dropFirst(4).map { URL(fileURLWithPath: $0) }
        do {
            try validate(directory)
            let index = try SwiftSourceIndex.generate(from: sources)
            try FileManager.default.createDirectory(at: generated.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(index.utf8).write(to: generated, options: .atomic)
            try FileManager.default.createDirectory(at: marker.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("validated\n".utf8).write(to: marker, options: .atomic)
        } catch {
            fail(error.localizedDescription)
        }
    }

    private static func validate(_ directory: URL) throws {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "md" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        var errors: [String] = []
        var slugs: [String: String] = [:]

        for file in files {
            let source = try String(contentsOf: file, encoding: .utf8)
            let lines = source.components(separatedBy: .newlines)
            guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else {
                errors.append(diagnostic(file, line: 1, "front matter must start and end with ---"))
                continue
            }

            var fieldLines: [String: Int] = [:]
            for (index, line) in lines[1..<end].enumerated() {
                let lineNumber = index + 2
                guard let first = line.first, !first.isWhitespace,
                      let separator = line.firstIndex(of: ":") else { continue }
                let key = String(line[..<separator]).trimmingCharacters(in: .whitespaces)
                guard !key.isEmpty else { continue }
                if fieldLines[key] != nil {
                    errors.append(diagnostic(file, line: lineNumber, "front-matter key '\(key)' is duplicated"))
                } else {
                    fieldLines[key] = lineNumber
                }
            }

            let yaml = lines[1..<end].joined(separator: "\n")
            let fields: [String: Any]
            do {
                guard let decoded = try Yams.load(yaml: yaml) as? [String: Any] else {
                    errors.append(diagnostic(file, line: 2, "front matter must be a YAML mapping"))
                    continue
                }
                fields = decoded
            } catch {
                errors.append(diagnostic(file, line: 2, "invalid YAML front matter: \(error.localizedDescription)"))
                continue
            }

            for key in ["slug", "title", "summary", "section"] {
                guard let value = fields[key] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    errors.append(diagnostic(file, line: fieldLines[key] ?? 1, "required field '\(key)' is missing, empty, or not a string"))
                    continue
                }
            }
            if let headline = fields["headline"], !(headline is String) {
                errors.append(diagnostic(file, line: fieldLines["headline"] ?? 1, "optional field 'headline' must be a string"))
            } else if let headline = fields["headline"] as? String, headline.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                errors.append(diagnostic(file, line: fieldLines["headline"] ?? 1, "optional field 'headline' must not be empty when present"))
            }
            if let slug = fields["slug"] as? String {
                let line = fieldLines["slug"] ?? 1
                if !isSlug(slug) {
                    errors.append(diagnostic(file, line: line, "slug must use lowercase ASCII words or digits separated by single hyphens"))
                } else {
                    if let first = slugs[slug] {
                        errors.append(diagnostic(file, line: line, "duplicate slug '\(slug)' also appears in \(first)"))
                    } else {
                        slugs[slug] = file.lastPathComponent
                    }
                }
            }
            for (index, line) in lines.enumerated() {
                for target in markdownLinks(in: line) where !isSafeLink(target) {
                    errors.append(diagnostic(file, line: index + 1, "unsafe Markdown link target '\(target)'"))
                }
            }
        }

        if !errors.isEmpty { throw ContentValidationFailure(message: errors.joined(separator: "\n")) }
    }

    private static func isSlug(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard let first = bytes.first, let last = bytes.last, first != 45, last != 45 else { return false }
        var previousHyphen = false
        for byte in bytes {
            if byte == 45 {
                if previousHyphen { return false }
                previousHyphen = true
            } else if (97...122).contains(byte) || (48...57).contains(byte) {
                previousHyphen = false
            } else {
                return false
            }
        }
        return !bytes.isEmpty
    }

    private static func markdownLinks(in line: String) -> [String] {
        guard let expression = try? NSRegularExpression(pattern: #"\]\(([^)]+)\)"#) else { return [] }
        let range = NSRange(line.startIndex..<line.endIndex, in: line)
        return expression.matches(in: line, range: range).compactMap { match in
            guard let targetRange = Range(match.range(at: 1), in: line) else { return nil }
            return String(line[targetRange])
        }
    }

    private static func isSafeLink(_ target: String) -> Bool {
        let value = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return false }
        guard let colon = value.firstIndex(of: ":") else { return true }
        let scheme = value[..<colon].lowercased()
        return ["http", "https", "mailto"].contains(scheme)
    }

    private static func diagnostic(_ file: URL, line: Int, _ message: String) -> String {
        "\(file.path):\(line):1: error: \(message)"
    }

    private static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        exit(1)
    }
}

private struct IndexedAction {
    let owner: String
    let property: String
    let input: String
    let file: String
    let line: Int
}

private struct PageRecord {
    var nestedTypes = Set<String>()
    var actions: [IndexedAction] = []
}

private enum SwiftSourceIndex {
    static func generate(from files: [URL]) throws -> String {
        let visitor = IndexVisitor()
        for file in files.sorted(by: { $0.path < $1.path }) {
            let source = try String(contentsOf: file, encoding: .utf8)
            let tree = Parser.parse(source: source)
            visitor.scan(tree, file: file)
        }
        guard visitor.websiteTypes.count == 1, let website = visitor.websiteTypes.first else {
            throw SourceIndexFailure(message: "RobinContentPlugin: expected one @main type conforming to Website; found \(visitor.websiteTypes.count)")
        }
        if !visitor.errors.isEmpty { throw SourceIndexFailure(message: visitor.errors.joined(separator: "\n")) }

        let actions = visitor.pages.values.flatMap(\.actions).sorted {
            ($0.owner, $0.property) < ($1.owner, $1.property)
        }
        var lines = ["import Foundation", "import Robin", "", "extension \(website): GeneratedWebsiteIndex {", "    func registerRobinDeclarations() {"]
        for action in actions {
            let property = quoted(action.property)
            lines.append("        GeneratedActionRegistry.register(owner: \(action.owner).self, input: \(action.input).self, propertyName: \(property))")
            lines.append("        _ = \(action.owner).\(action.property)")
        }
        lines += ["    }", "}", ""]
        return lines.joined(separator: "\n")
    }

    private static func quoted(_ value: String) -> String {
        let data = try! JSONSerialization.data(withJSONObject: [value], options: [.fragmentsAllowed])
        let array = String(data: data, encoding: .utf8)!
        return String(array.dropFirst().dropLast())
    }
}

private final class IndexVisitor: SyntaxVisitor {
    private var typeStack: [String] = []
    private var pageStack: [String] = []
    private var isPageStack: [Bool] = []
    private var isWebsiteStack: [Bool] = []
    var pages: [String: PageRecord] = [:]
    var websiteTypes: [String] = []
    var errors: [String] = []

    init() { super.init(viewMode: .sourceAccurate) }

    func scan(_ source: SourceFileSyntax, file: URL) {
        currentFile = file
        converter = SourceLocationConverter(fileName: file.path, tree: source)
        walk(source)
        currentFile = nil
        converter = nil
    }

    private var currentFile: URL?
    private var converter: SourceLocationConverter?

    override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
        let name = node.name.text
        let qualified = (typeStack + [name]).joined(separator: ".")
        let conformances = node.inheritanceClause?.inheritedTypes.map { $0.type.trimmedDescription } ?? []
        let isPage = conformances.contains("Page")
        let isWebsite = conformances.contains("Website") && node.attributes.contains { element in
            guard let attribute = element.as(AttributeSyntax.self) else { return false }
            return attribute.attributeName.trimmedDescription == "main"
        }
        if isPage { pages[qualified] = PageRecord() }
        if !isPage, let owner = pageStack.last { pages[owner]?.nestedTypes.insert(name) }
        if isWebsite { websiteTypes.append(qualified) }
        typeStack.append(name)
        pageStack.append(isPage ? qualified : pageStack.last ?? "")
        isPageStack.append(isPage)
        isWebsiteStack.append(isWebsite)
        return .visitChildren
    }

    override func visitPost(_ node: StructDeclSyntax) {
        _ = isWebsiteStack.popLast()
        let wasPage = isPageStack.popLast() ?? false
        _ = pageStack.popLast()
        _ = typeStack.popLast()
        if wasPage, pageStack.isEmpty { pageStack = [] }
    }

    override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
        guard let owner = pageStack.last, !owner.isEmpty,
              node.modifiers.contains(where: { $0.name.text == "static" }) else { return .visitChildren }
        let isPrivate = node.modifiers.contains { ["private", "fileprivate"].contains($0.name.text) }
        for binding in node.bindings {
            guard let property = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text,
                  let call = binding.initializer?.value.as(FunctionCallExprSyntax.self),
                  call.calledExpression.trimmedDescription == "action",
                  let expression = call.arguments.first?.expression.trimmedDescription,
                  expression.hasSuffix(".self") else { continue }
            let rawInput = String(expression.dropLast(5))
            let inputName = rawInput.split(separator: ".").last.map(String.init) ?? rawInput
            let input = rawInput == inputName && pages[owner]?.nestedTypes.contains(inputName) == true
                ? owner + "." + inputName
                : rawInput
            let line = converter?.location(for: node.positionAfterSkippingLeadingTrivia).line ?? 1
            let file = currentFile?.path ?? "<source>"
            if isPrivate {
                errors.append("\(file):\(line):1: error: action property '\(property)' must be visible to the module source index")
            }
            guard var record = pages[owner] else { continue }
            if record.actions.contains(where: { $0.input == input }) {
                errors.append("\(file):\(line):1: error: page '\(owner)' has more than one static action for input '\(input)'")
            } else {
                record.actions.append(.init(owner: owner, property: property, input: input, file: file, line: line))
                pages[owner] = record
            }
        }
        return .visitChildren
    }
}

private struct SourceIndexFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private struct ContentValidationFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
