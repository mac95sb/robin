import Foundation

struct RegisteredAction: Sendable {
    let path: String
    let rateLimit: RateLimit?
    let invoke: @Sendable ([String: String], Request) async throws -> Redirect

    init(path: String, rateLimit: RateLimit? = nil, invoke: @escaping @Sendable ([String: String], Request) async throws -> Redirect) {
        self.path = path
        self.rateLimit = rateLimit
        self.invoke = invoke
    }
}

final class ActionRegistry: @unchecked Sendable {
    static let shared = ActionRegistry()
    private let lock = NSLock()
    private var actions: [String: RegisteredAction] = [:]
    private var duplicatePaths = Set<String>()

    func register(_ action: RegisteredAction) {
        lock.lock(); defer { lock.unlock() }
        if actions[action.path] != nil { duplicatePaths.insert(action.path) }
        actions[action.path] = action
    }

    func action(at path: String) -> RegisteredAction? {
        lock.lock(); defer { lock.unlock() }
        return actions[path]
    }

    func validate(against pages: [any Page]) throws {
        lock.lock(); defer { lock.unlock() }
            if let duplicate = duplicatePaths.sorted().first { throw RobinError.invalidRoute("Duplicate action target '\(duplicate)'") }
        let pagePaths = Set(pages.map { $0.routePath.description })
        for path in actions.keys.sorted() {
            guard let ownerEnd = path.range(of: "/_actions/") else { throw RobinError.invalidRoute("Invalid action target '\(path)'") }
            let ownerPath = String(path[..<ownerEnd.lowerBound])
            let owner = ownerPath.isEmpty ? "/" : ownerPath
            guard pagePaths.contains(owner) else { throw RobinError.invalidRoute("Action '\(path)' has no registered page owner") }
            guard !pagePaths.contains(path) else { throw RobinError.invalidRoute("Action '\(path)' conflicts with a page route") }
        }
    }
}

private protocol FormFieldDescriptor {
    var fieldRules: [FieldRule] { get }
}

extension Field: FormFieldDescriptor {
    fileprivate var fieldRules: [FieldRule] { rules }
}

struct FormInputError: Error, Sendable {
    let fields: [String: String]
}

enum FormInputDecoder {
    static func decode<Input: FormInput>(_ type: Input.Type, values: [String: String]) throws -> Input {
        let schema = Dictionary(uniqueKeysWithValues: Mirror(reflecting: Input()).children.compactMap { child -> (String, [FieldRule])? in
            guard let label = child.label, label.hasPrefix("_"), let field = child.value as? any FormFieldDescriptor else { return nil }
            return (String(label.dropFirst()), field.fieldRules)
        })
        var errors: [String: String] = [:]
        for key in values.keys where schema[key] == nil { errors[key] = "This field is not accepted." }
        var normalized = values
        for (name, rules) in schema {
            guard var value = normalized[name] else { continue }
            for rule in rules {
                switch rule {
                case .trimmed:
                    value = value.trimmingCharacters(in: .whitespacesAndNewlines)
                case .email:
                    do { _ = try EmailAddress(value) }
                    catch { errors[name] = "Enter a valid email address." }
                case let .length(range):
                    let length = (value as NSString).length
                    if !range.contains(length) { errors[name] = "Use between \(range.lowerBound) and \(range.upperBound) characters." }
                case let .member(collection):
                    if !collection.contains(value) { errors[name] = "Choose a currently published item." }
                }
            }
            normalized[name] = value
        }
        for (name, rules) in schema where !rules.isEmpty && normalized[name] == nil {
            errors[name] = "This field is required."
        }
        guard errors.isEmpty else { throw FormInputError(fields: errors) }
        let data = try JSONSerialization.data(withJSONObject: normalized, options: [.fragmentsAllowed, .sortedKeys])
        do { return try JSONDecoder().decode(Input.self, from: data) }
        catch { throw FormInputError(fields: ["form": "The submitted values could not be read."]) }
    }
}

actor FlashStore {
    static let shared = FlashStore()
    private var notices: [String: (String, Date)] = [:]

    func create(_ text: String) -> String {
        let key = UUID().uuidString.lowercased()
        notices[key] = (text, .now.addingTimeInterval(300))
        if notices.count > 500 { notices = notices.filter { $0.value.1 > .now } }
        return key
    }

    func consume(_ key: String?) -> String? {
        guard let key, let entry = notices.removeValue(forKey: key), entry.1 > .now else { return nil }
        return entry.0
    }
}
