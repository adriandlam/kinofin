import Foundation

/// Why a download failed, a line in the log, as its row says it in a few words and nothing kept which. Never the title,
/// nor the address.
package struct DownloadLog {
    private static let log = KinofinLog(category: "downloads")
    /// A server that is off fails its whole queue, again and again: each way it fails is said once, until bytes come.
    private var said: [String: Set<String>] = [:]
    private var started: [String: String] = [:]

    package init() {}

    package mutating func moves(_ download: Download) { said[download.manifest.serverID] = nil }

    /// Who carries a transfer that starts, and what the phone is on: a download over cellular under Wi-Fi Only couldn't
    /// be told from a report. An error as far as the log goes, as a report has only those, and only the last twenty: so
    /// not for each episode of a season, only when it is another way.
    package mutating func starts(_ download: Download, byApp: Bool, wifiOnly: Bool, on network: NetworkUnderneath?) {
        let line = Self.line(byApp: byApp, wifiOnly: wifiOnly, on: network)
        guard started.updateValue(line, forKey: download.manifest.serverID) != line else { return }
        Self.log.error("\(line, privacy: .public)")
    }

    static func line(byApp: Bool, wifiOnly: Bool, on network: NetworkUnderneath?) -> String {
        let type =
            switch network?.type {
            case .wifi: "Wi-Fi"
            case .wiredEthernet: "Ethernet"
            case .cellular: "cellular"
            default: "no network"
            }
        let facts = [
            byApp ? "by the app" : "by the system", wifiOnly ? "Wi-Fi only" : "any network", "now on \(type)",
            network?.isMetered == true ? "metered" : nil, network?.hasVPN == true ? "VPN on" : "no VPN",
        ]
        return "Started: " + facts.compactMap { $0 }.joined(separator: ", ")
    }

    /// `download`: as its transfer left it. `fromPart`: whether that went on from one.
    package mutating func ended(_ download: Download, _ transfer: URLSessionTask?, fromPart: Bool) {
        let status = (transfer?.response as? HTTPURLResponse)?.statusCode
        guard let line = Self.line(download, status: status, fromPart: fromPart),
            said[download.manifest.serverID, default: []].insert(line).inserted
        else { return }
        Self.log.error("\(line, privacy: .public)")
    }

    /// nil for one that is done, or goes on.
    static func line(_ download: Download, status: Int?, fromPart: Bool) -> String? {
        let kind: any Sendable
        switch download.state {
        case .stopped(let failure): kind = failure
        case .waiting(let wait): kind = wait
        default: return nil
        }
        var facts = [
            // Its case's name, without the bytes that "space" carries.
            String("\(kind)".prefix { $0 != "(" }), download.manifest.convertedBitrate == nil ? "original" : "smaller",
        ]
        if fromPart { facts.append("from a part") }
        if let status { facts.append("status \(status)") }
        return "Failed: " + facts.joined(separator: ", ")
    }
}
