import Foundation

enum MarkdownParser {
    static func render(_ source: String, context: RenderContext = .init()) -> String {
        let lines = source.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var output: [String] = []
        var paragraph: [String] = []
        var list: [String] = []
        var code: [String]?
        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            output.append("<p>\(inline(paragraph.joined(separator: " "), context: context))</p>")
            paragraph.removeAll()
        }
        func flushList() {
            guard !list.isEmpty else { return }
            output.append("<ul>" + list.map { "<li>\(inline($0, context: context))</li>" }.joined() + "</ul>")
            list.removeAll()
        }
        for line in lines {
            if line.hasPrefix("```") {
                flushParagraph(); flushList()
                if let completedCode = code {
                    output.append("<pre><code>\(Text.escape(completedCode.joined(separator: "\n")))</code></pre>")
                    code = nil
                } else { code = [] }
                continue
            }
            if code != nil { code?.append(line); continue }
            if line.isEmpty { flushParagraph(); flushList(); continue }
            if line.hasPrefix("### ") || line.hasPrefix("## ") || line.hasPrefix("# ") {
                flushParagraph(); flushList()
                let level = min(line.prefix(while: { $0 == "#" }).count, 6)
                output.append("<h\(level)>\(inline(String(line.dropFirst(level + 1)), context: context))</h\(level)>")
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                flushParagraph(); list.append(String(line.dropFirst(2)))
            } else {
                flushList(); paragraph.append(line)
            }
        }
        if let code { output.append("<pre><code>\(Text.escape(code.joined(separator: "\n")))</code></pre>") }
        flushParagraph(); flushList()
        return output.joined()
    }

    private static func inline(_ source: String, context: RenderContext) -> String {
        let pattern = #"\[([^\]]+)\]\(([^)]+)\)"#
        var output = Text.escape(source)
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let matches = regex.matches(in: source, range: NSRange(source.startIndex..., in: source))
            for match in matches.reversed() {
                guard let fullRange = Range(match.range, in: output),
                      let labelRange = Range(match.range(at: 1), in: source),
                      let urlRange = Range(match.range(at: 2), in: source) else { continue }
                let target = String(source[urlRange])
                guard safeLink(target) else { continue }
                let replacement = "<a href=\"\(Text.escape(context.exportLink(target)))\">\(Text.escape(String(source[labelRange])))</a>"
                output.replaceSubrange(fullRange, with: replacement)
            }
        }
        output = replacing(#"\*\*(.+?)\*\*"#, in: output, with: "<strong>$1</strong>")
        output = replacing(#"(?<!\*)\*([^*]+)\*(?!\*)"#, in: output, with: "<em>$1</em>")
        return output
    }

    static func firstUnsafeLink(in source: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"\[[^\]]+\]\(([^)]+)\)"#) else { return nil }
        let matches = regex.matches(in: source, range: NSRange(source.startIndex..., in: source))
        for match in matches {
            guard let range = Range(match.range(at: 1), in: source) else { continue }
            let target = String(source[range])
            if !safeLink(target) { return target }
        }
        return nil
    }

    private static func safeLink(_ value: String) -> Bool {
        guard let components = URLComponents(string: value), let scheme = components.scheme else { return !value.hasPrefix("//") }
        return ["http", "https", "mailto"].contains(scheme.lowercased())
    }

    private static func replacing(_ pattern: String, in source: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return source }
        return regex.stringByReplacingMatches(in: source, range: NSRange(source.startIndex..., in: source), withTemplate: template)
    }
}
