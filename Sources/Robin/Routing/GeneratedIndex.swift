import Foundation

/// Implemented by SwiftPM-generated app code to register declarations before requests are served.
public protocol GeneratedWebsiteIndex {
    func registerRobinDeclarations()
}

/// Names static actions by the Swift property that declares them.
public enum GeneratedActionRegistry {
    private struct Key: Hashable {
        let owner: ObjectIdentifier
        let input: ObjectIdentifier
    }

    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var names: [Key: String] = [:]
    }
    private static let storage = Storage()

    /// Records a generated action property name before its static action value is initialized.
    public static func register(owner: Any.Type, input: Any.Type, propertyName: String) {
        storage.lock.lock()
        defer { storage.lock.unlock() }
        storage.names[Key(owner: ObjectIdentifier(owner), input: ObjectIdentifier(input))] = propertyName
    }

    static func name(owner: Any.Type, input: Any.Type) -> String? {
        storage.lock.lock()
        defer { storage.lock.unlock() }
        return storage.names[Key(owner: ObjectIdentifier(owner), input: ObjectIdentifier(input))]
    }
}
