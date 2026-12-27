import Foundation

public enum DownloadResponse {
    public enum Rejection: Equatable, Sendable {
        case wait(DownloadWait)
        case stop(DownloadFailure)
    }

    public static func rejection(status: Int) -> Rejection? {
        switch status {
        case 200, 206: nil
        case 401: .stop(.signIn)
        case 403: .stop(.forbidden)
        case 404: .stop(.gone)
        case _ where HTTPStatus.isTemporary(status): .wait(.unreachable)
        default: .stop(.cantDownload)
        }
    }

    /// A response can be checked before writing, or with the assembled file's byte count.
    public static func rejection(response: HTTPURLResponse?, bytes: Int64? = nil) -> Rejection? {
        guard let response else { return .stop(.cantDownload) }
        if let rejection = rejection(status: response.statusCode) { return rejection }
        let mime = response.mimeType?.lowercased() ?? ""
        // A captive portal or proxy sign-in page can disappear when the network changes.
        if mime == "text/html" { return .wait(.unreachable) }
        if mime.hasPrefix("text/") || mime.contains("json") || mime.contains("xml") { return .stop(.cantDownload) }
        guard let bytes else { return nil }

        let expected: Int64?
        if response.statusCode == 206 {
            guard let range = response.value(forHTTPHeaderField: "Content-Range"), range.lowercased().hasPrefix("bytes "),
                let total = range.split(separator: "/").last.flatMap({ Int64($0) })
            else { return .stop(.cantDownload) }
            expected = total
        } else {
            expected = response.expectedContentLength >= 0 ? response.expectedContentLength : nil
        }
        return isWholeFile(bytes: bytes, expected: expected) ? nil : .stop(.cantDownload)
    }

    static func isWholeFile(bytes: Int64, expected: Int64?) -> Bool {
        bytes > 0 && (expected.map { bytes == $0 } ?? true)
    }
}
