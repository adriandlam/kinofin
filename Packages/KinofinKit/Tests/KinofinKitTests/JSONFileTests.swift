import Foundation
import KinofinKit
import KinofinTestSupport
import Testing

@Suite struct JSONFileTests {
    @Test func roundTrip() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "nested/value.json")
        let file = JSONFile<[Int]>(url)
        #expect(file.save([1, 2]))
        #expect(JSONFile<[Int]>(url).load() == [1, 2])
    }

    @Test func missingFile() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = JSONFile<[Int]>(folder.appending(path: "value.json"))
        #expect(file.load() == nil)
    }

    @Test func damagedFileIsKeptAfterSaving() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "value.json")
        let backup = url.appendingPathExtension("unreadable")
        let damaged = Data("[1,".utf8)
        try damaged.write(to: url)
        try Data("older copy".utf8).write(to: backup)

        let file = JSONFile<[Int]>(url)
        #expect(file.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(try Data(contentsOf: backup) == damaged)
        #expect(file.save([2]))
        #expect(file.load() == [2])
        #expect(try Data(contentsOf: backup) == damaged)
    }

    /// A file that won't open isn't damaged: iOS refuses every one until the phone is first unlocked after a restart. It
    /// stays where it is, and nothing is written over it.
    @Test func aFileThatWontOpenIsLeftAlone() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "value.json")
        let file = JSONFile<[Int]>(url)
        #expect(file.save([1, 2]))
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        #expect(file.load() == nil)
        #expect(!file.save([3]))
        #expect(!FileManager.default.fileExists(atPath: url.appendingPathExtension("unreadable").path))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        #expect(file.load() == [1, 2])
    }

    @Test func saveFailsWhenParentIsAFile() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let parent = folder.appending(path: "parent")
        try Data().write(to: parent)
        let file = JSONFile<[Int]>(parent.appending(path: "value.json"))
        #expect(!file.save([1]))
    }

    @Test func saveKeepsOriginalWhenItCannotBeSetAside() throws {
        let folder = try scratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "value.json")
        let damaged = Data("[1,".utf8)
        try damaged.write(to: url)
        try FileManager.default.createDirectory(
            at: url.appendingPathExtension("unreadable"), withIntermediateDirectories: false)

        let file = JSONFile<[Int]>(url)
        #expect(file.load() == nil)
        #expect(!file.save([1]))
        #expect(try Data(contentsOf: url) == damaged)
    }
}
