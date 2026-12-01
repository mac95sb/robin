import Foundation

enum RuntimeEnvironment {
    static func load(
        process: [String: String] = ProcessInfo.processInfo.environment,
        directory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    ) throws -> [String: String] {
        let configuredPath = process["ROBIN_ENV_FILE"]
        let file = URL(fileURLWithPath: configuredPath ?? ".env", relativeTo: directory).standardizedFileURL
        var values: [String: String] = [:]

        if FileManager.default.fileExists(atPath: file.path) {
            do {
                values = try parse(String(contentsOf: file, encoding: .utf8), source: file.lastPathComponent)
            } catch let error as RobinError {
                throw error
            } catch {
                throw RobinError.io("Could not read environment file \(file.lastPathComponent)")
            }
        } else if configuredPath != nil {
            throw RobinError.io("ROBIN_ENV_FILE does not point to a readable file")
        }

        for (key, value) in process { values[key] = value }
        return values
    }

    static func parse(_ source: String, source name: String = ".env") throws -> [String: String] {
        var values: [String: String] = [:]
        for (offset, rawLine) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("export ") { line.removeFirst("export ".count) }
            guard let separator = line.firstIndex(of: "=") else {
                throw RobinError.io("Invalid entry in \(name) on line \(offset + 1)")
            }

            let key = String(line[..<separator]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
            guard key.range(of: #"^[A-Za-z_][A-Za-z0-9_]*$"#, options: .regularExpression) != nil,
                  values[key] == nil,
                  let decoded = decode(value) else {
                throw RobinError.io("Invalid or duplicate entry in \(name) on line \(offset + 1)")
            }
            values[key] = decoded
        }
        return values
    }

    private static func decode(_ value: String) -> String? {
        guard let first = value.first, first == "\"" || first == "'" else {
            let end = value.indices.first { index in
                value[index] == "#" && index > value.startIndex && value[value.index(before: index)].isWhitespace
            } ?? value.endIndex
            return value[..<end].trimmingCharacters(in: .whitespaces)
        }
        guard value.count >= 2 else { return nil }
        var closingQuote: String.Index?
        var quoteEscaped = false
        for index in value.indices.dropFirst() {
            let character = value[index]
            if quoteEscaped {
                quoteEscaped = false
            } else if character == "\\" && first == "\"" {
                quoteEscaped = true
            } else if character == first {
                closingQuote = index
                break
            }
        }
        guard let closingQuote else { return nil }
        let trailing = value[value.index(after: closingQuote)...].trimmingCharacters(in: .whitespaces)
        guard trailing.isEmpty || trailing.hasPrefix("#") else { return nil }
        let content = value[value.index(after: value.startIndex)..<closingQuote]
        guard first == "\"" else { return String(content) }

        var result = ""
        var escaped = false
        for character in content {
            if escaped {
                switch character {
                case "n": result.append("\n")
                case "r": result.append("\r")
                case "t": result.append("\t")
                default: result.append(character)
                }
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else {
                result.append(character)
            }
        }
        guard !escaped else { return nil }
        return result
    }
}
