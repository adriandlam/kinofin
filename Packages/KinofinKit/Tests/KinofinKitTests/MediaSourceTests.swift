import Foundation
import Testing

@testable import KinofinKit

/// The Quality menu goes by it: not said, the account may, and no quality that would work is missing.
@Test(arguments: [("", true), (#","SupportsTranscoding":true"#, true), (#","SupportsTranscoding":false"#, false)])
func whetherAFilmMayBeConverted(said: String, may: Bool) throws {
    let source = try JSONDecoder().decode(MediaSource.self, from: Data(#"{"Id":"m1"\#(said)}"#.utf8))
    #expect(source.supportsTranscoding == may)
}

/// mpv reads an MP4 with more room than any other file.
@Test func whatIsAnMP4() {
    let files = ["mov,mp4,m4a,3gp,3g2,mj2", "MP4", "mkv", "matroska,webm", "ts", nil]
    #expect(files.map { MediaSource(id: "m1", container: $0).isMP4 } == [true, true, false, false, false, false])
}
