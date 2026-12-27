import AVFoundation

/// A film as a server streams it, without the server: its playlist, for what AVPlayer reads there.
public final class PlaylistAsset: NSObject, AVAssetResourceLoaderDelegate, Sendable {
    private let text: Data

    /// `asked`: the one the stream was asked for with, which the list marks.
    public init(subtitles: [(name: String, language: String)], asked: String? = nil) {
        let tracks = subtitles.map { track in
            #"#EXT-X-MEDIA:TYPE=SUBTITLES,GROUP-ID="subs",NAME="\#(track.name)",DEFAULT=\#(track.name == asked ? "YES" : "NO"),"#
                + #"FORCED=NO,AUTOSELECT=YES,URI="\#(track.language).m3u8",LANGUAGE="\#(track.language)""#
        }
        let stream = #"#EXT-X-STREAM-INF:BANDWIDTH=3593000,CODECS="avc1.640028,mp4a.40.2",SUBTITLES="subs""#
        text = Data((["#EXTM3U"] + tracks + [stream, "main.m3u8"]).joined(separator: "\n").utf8)
    }

    /// Holds this one weakly: keep it for as long as the item is used.
    @MainActor public func item() -> AVPlayerItem {
        let asset = AVURLAsset(url: URL(string: "listed-film://server/master.m3u8")!)
        asset.resourceLoader.setDelegate(self, queue: .global())
        return AVPlayerItem(asset: asset)
    }

    public func resourceLoader(
        _ loader: AVAssetResourceLoader, shouldWaitForLoadingOfRequestedResource request: AVAssetResourceLoadingRequest
    ) -> Bool {
        // The film itself never comes: answered with this list, it broke down before a slow test had made its pick.
        guard request.request.url?.lastPathComponent == "master.m3u8" else { return true }
        request.contentInformationRequest?.contentType = "public.m3u-playlist"
        request.contentInformationRequest?.contentLength = Int64(text.count)
        request.dataRequest?.respond(with: text)
        request.finishLoading()
        return true
    }
}
