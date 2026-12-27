import Foundation

public enum Fixture {
    /// The bytes of `Fixtures/<name>`. A missing fixture is a bug in the test, so it stops the run.
    public static func data(_ name: String) -> Data {
        guard let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"),
            let data = try? Data(contentsOf: url)
        else { fatalError("Missing fixture: \(name)") }
        return data
    }
}

/// A new, not yet created directory path under the system temporary directory for each call.
public func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "kinofin-tests-\(UUID().uuidString)")
}

/// A new, empty scratch folder for one test, removed by the caller.
public func scratchFolder() throws -> URL {
    let folder = temporaryDirectory()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}

/// `Fixtures/<name>` written to a scratch folder of its own, for players that need a file URL.
public func fixtureFile(_ name: String) throws -> URL {
    let file = try scratchFolder().appending(path: name)
    try Fixture.data(name).write(to: file)
    return file
}

extension Fixture {
    /// Seerr's answers for what Request can ask for: an admin, 1080p and 4K Radarr, a 1080p Sonarr. Nil for any other
    /// path, so a test's own routes answer the rest.
    public static func seerrServices(_ request: URLRequest) -> (Int, Data)? {
        switch request.url?.path ?? "" {
        case "/api/v1/auth/me": (200, data("seerr-me.json"))
        case "/api/v1/service/radarr": (200, data("seerr-radarr.json"))
        case "/api/v1/service/radarr/0": (200, data("seerr-radarr-0.json"))
        case "/api/v1/service/radarr/1": (200, data("seerr-radarr-1.json"))
        case "/api/v1/service/sonarr": (200, data("seerr-sonarr.json"))
        case "/api/v1/service/sonarr/0": (200, data("seerr-sonarr-0.json"))
        default: nil
        }
    }
}

/// A server at jellyfin.example.com answering each path from `routes`, 404 otherwise.
public func server(_ routes: [String: (Int, Data)]) -> FakeTransport {
    FakeTransport { request in routes[request.url?.path ?? ""] ?? (404, Data()) }
}

public let standardRoutes: [String: (Int, Data)] = [
    "/System/Info/Public": (200, Fixture.data("public-info.json")),
    "/Users/Public": (200, Fixture.data("public-users.json")),
    "/QuickConnect/Enabled": (200, Data("true".utf8)),
    "/Users/AuthenticateByName": (200, Fixture.data("auth.json")),
]

extension Fixture {
    /// `Fixtures/downloads/<name>` copied to a scratch folder: a Downloads root as one of today's engines left it on
    /// disk (`Fixtures/downloads/README.txt`). The caller removes it.
    public static func downloads(_ name: String) throws -> URL {
        guard let source = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures/downloads")
        else { fatalError("Missing downloads fixture: \(name)") }
        let root = temporaryDirectory()
        try FileManager.default.copyItem(at: source, to: root)
        return root
    }
}
