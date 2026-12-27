import AppKit
import SwiftUI
import Testing

@testable import KinofinUI

@MainActor @Test func faceColourIsStable() {
    // FNV-1a of "u1" is 71477235; 71477235 % 10 = 5, so the sixth colour after blue: green.
    #expect(ProfileFace.colorIndex(for: "u1", owner: "me") == 6)
    #expect(ProfileFace.colorIndex(for: "u1", owner: "me") == ProfileFace.colorIndex(for: "u1", owner: "me"))
    #expect(ProfileFace.color(for: "u1", owner: "me") == ProfileFace.color(for: "u1", owner: "me"))
}

/// Blue is yours: the person this Mac was set up with, and anyone before anyone is (first run). Everyone else gets
/// one of the other colours, never blue (owner, 2026-12-05: "default should be the blue one").
@Test func blueIsTheOwners() {
    #expect(ProfileFace.palette[0] == .systemBlue)
    #expect(ProfileFace.colorIndex(for: "robin", owner: "Robin") == 0)
    #expect(ProfileFace.colorIndex(for: "anyone", owner: nil) == 0)
    for name in ["u1", "alex", "sam", "jo", "family", "kids", "guest", "x", "yy", "zzz"] {
        #expect(ProfileFace.colorIndex(for: name, owner: "robin") != 0, "\(name)")
    }
}

@MainActor @Test func faceRenders() throws {
    try renderBoth(ProfileFace(name: "u1", size: 104).padding(8), "profile-face")
    try renderBoth(HStack(spacing: 12) { ProfileFace(name: "u1", size: 24); ProfileFace(name: "u1", size: 64) }.padding(8), "profile-face-sizes")
}

/// One person, one colour: the face is keyed by the name, so the password step (the name as typed), Signed In and the
/// sidebar (the server's spelling) and a second server (another user ID) all draw the same circle.
@Test func faceColourFollowsTheName() {
    #expect(ProfileFace.colorIndex(for: "Morgan", owner: "me") == ProfileFace.colorIndex(for: "morgan", owner: "me"))
    #expect(ProfileFace.colorIndex(for: " MORGAN ", owner: "me") == ProfileFace.colorIndex(for: "morgan", owner: "me"))
    let face = ProfileFace(name: "Morgan", size: 64)
    #expect(face.name == "Morgan")
}
