import Foundation

extension JellyfinClient {
    /// The phone's explicit Smaller choice: a downloadable H.264/AAC MP4, converted by Jellyfin. It holds one audio
    /// track, the file's first unless `audioIndex` names another; in stereo, as 5.1 doesn't fit in 192 kb/s.
    public func convertedDownloadRequest(
        itemID: String, sourceID: String, bitrate: Int, audioIndex: Int?
    ) throws -> URLRequest {
        var request = try request("GET", "/Videos/\(segment(itemID))/stream.mp4", query: [
            URLQueryItem(name: "MediaSourceId", value: sourceID), URLQueryItem(name: "Static", value: "false"),
            URLQueryItem(name: "VideoCodec", value: "h264"), URLQueryItem(name: "AudioCodec", value: "aac"),
            URLQueryItem(name: "MaxWidth", value: "1280"), URLQueryItem(name: "VideoBitRate", value: String(max(bitrate - 192_000, 1))),
            URLQueryItem(name: "AudioBitRate", value: "192000"), URLQueryItem(name: "MaxAudioChannels", value: "2")]
            + (audioIndex.map { [URLQueryItem(name: "AudioStreamIndex", value: String($0))] } ?? [])
            // The server keeps a finished conversion for up to a day, and sends it again for the same film, device and
            // session, whatever language is asked for.
            + [URLQueryItem(name: "PlaySessionId", value: "\(itemID)-\(bitrate)-\(audioIndex ?? -1)")])
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        return request
    }

    /// The server's original file, as it sits on disk: never a server-converted copy.
    /// An alternate version's source id is its own item id. `ifRange` is the Last-Modified the first part came with:
    /// a server whose file has changed since sends all of it instead of the rest.
    public func downloadRequest(sourceID: String, from offset: Int64 = 0, ifRange: String? = nil) throws -> URLRequest {
        var request = try request("GET", "/Items/\(segment(sourceID))/Download")
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        if offset > 0 {
            request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
            request.setValue(ifRange, forHTTPHeaderField: "If-Range")
        }
        return request
    }
}
