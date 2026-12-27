// Adapted from Loupe, the maintainer's own earlier app.
import Foundation
import KinofinKit

public final class FakeKeychain: KeychainAccess, @unchecked Sendable {
    private let lock = NSLock()
    private var _items: [String: Data] = [:]
    private var _operations: [String] = []
    private var _readFailure: KeychainError?
    private var _addSucceeds = true

    public init() {}

    /// When set, `read` fails with it while an item exists.
    public var readFailure: KeychainError? {
        get { lock.withLock { _readFailure } }
        set { lock.withLock { _readFailure = newValue } }
    }
    public var addSucceeds: Bool {
        get { lock.withLock { _addSucceeds } }
        set { lock.withLock { _addSucceeds = newValue } }
    }
    public var operations: [String] { lock.withLock { _operations } }
    /// Keyed "<service>|<account>".
    public var items: [String: Data] { lock.withLock { _items } }

    public func read(service: String, account: String) -> Result<Data, KeychainError> {
        lock.withLock {
            _operations.append("read")
            guard let data = _items["\(service)|\(account)"] else { return .failure(.notFound) }
            if let failure = _readFailure { return .failure(failure) }
            return .success(data)
        }
    }

    public func add(service: String, account: String, data: Data) -> Bool {
        lock.withLock {
            _operations.append("add")
            guard _addSucceeds else { return false }
            _items["\(service)|\(account)"] = data
            return true
        }
    }

    public func delete(service: String, account: String) {
        lock.withLock {
            _operations.append("delete")
            _items["\(service)|\(account)"] = nil
        }
    }

    public func deleteAll(service: String) {
        lock.withLock { _items = _items.filter { !$0.key.hasPrefix("\(service)|") } }
    }
}
