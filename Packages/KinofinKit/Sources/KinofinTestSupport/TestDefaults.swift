import Foundation
import Synchronization

/// A defaults suite of a test's own, held in memory, in place of `UserDefaults(suiteName:)`. The same name gives the
/// same one, so a test may still open it twice to read back what it saved.
public func testDefaults(suiteName: String) -> UserDefaults? {
    suites.withLock { suites in
        let suite = suites[suiteName] ?? TestDefaults(suiteName: suiteName)
        suites[suiteName] = suite
        return suite
    }
}

private let suites = Mutex<[String: TestDefaults]>([:])

/// What `testDefaults` gives; open for a test that counts what is saved. In memory because every app on the Mac saves its
/// settings through one service, cfprefsd. One run of the models' tests alone sent it 1,200 suites as it ended, and a
/// hundred thousand files lay in ~/Library/Preferences by 2026-12-20. On 2026-12-25 the service ran out of the 512 files
/// it may open, very probably because of them, and no app could save a setting any more.
// ponytail: tells no key-value observer, and @AppStorage is one. No test has one on a suite of its own; the first that
// does needs willChangeValue and didChangeValue round the write.
open class TestDefaults: UserDefaults {
    private let name: String?
    private let saved = Locked<[String: Any]>([:])
    private let registered = Locked<[String: Any]>([:])

    override public init?(suiteName name: String?) {
        self.name = name
        super.init(suiteName: nil)
    }

    override open func object(forKey key: String) -> Any? { saved.value[key] ?? registered.value[key] }

    override open func set(_ value: Any?, forKey key: String) {
        // Into a property list and back, as through a file: what one can't hold ends the test run as it ends the app.
        saved.value[key] = value.map {
            try! PropertyListSerialization.propertyList(
                from: PropertyListSerialization.data(fromPropertyList: $0, format: .binary, options: 0), format: nil)
        }
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: self)
    }

    override open func removeObject(forKey key: String) { set(nil, forKey: key) }
    override open func register(defaults: [String: Any]) { registered.value.merge(defaults) { $1 } }
    override open func persistentDomain(forName other: String) -> [String: Any]? { other == name ? saved.value : nil }
    override open func removePersistentDomain(forName other: String) { if other == name { saved.value = [:] } }
    override open func dictionaryRepresentation() -> [String: Any] { registered.value.merging(saved.value) { $1 } }
}
