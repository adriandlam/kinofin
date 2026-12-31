#if os(iOS) && DEBUG
import KinofinModels
import KinofinWidgetsKit
import SwiftUI

struct AwayGalleryView: View {
    static let names: Set<String> = [
        "live-activity", "live-activity-paused", "live-activity-channel", "dynamic-island", "controls",
    ]
    let name: String
    private var state: AwayPlayback {
        if name == "live-activity-channel" {
            return AwayPlayback(
                deviceID: "gallery", title: "Harbour News", detail: "On Den", position: 0, duration: 0, paused: false,
                sampledAt: .now, canSeek: false, isEndless: true)
        }
        return AwayPlayback(
            deviceID: "gallery", title: "Harbour Lights", detail: "S4, E7 on Living Room",
            position: 1940, duration: 3180, paused: name == "live-activity-paused", sampledAt: .now)
    }
    var body: some View {
        ZStack {
            Color(red: 0.105, green: 0.14, blue: 0.20).ignoresSafeArea()
            if name == "controls" { controls.padding(16) }
            else if name == "dynamic-island" {
                VStack(spacing: 32) {
                    HStack {
                        RemoteArtwork(state).frame(width: 24, height: 24)
                        Spacer().frame(width: 120)
                        Image(systemName: "pause.fill")
                    }.padding(8).background(.black, in: .capsule)
                    RemoteArtwork(state).frame(width: 24, height: 24).padding(8).background(.black, in: .circle)
                    RemoteActivityCard(state).background(.black, in: .rect(cornerRadius: 40))
                    Spacer()
                }.padding(12)
            } else {
                VStack { Spacer(); RemoteActivityCard(state).background(Color(white: 0.13), in: .rect(cornerRadius: 26))
                    .overlay { RoundedRectangle(cornerRadius: 26).stroke(.white.opacity(0.2), lineWidth: 0.5) }; Spacer().frame(height: 80) }.padding(12)
            }
        }.foregroundStyle(.white).preferredColorScheme(.dark)
    }
    private var controls: some View {
        VStack(alignment: .leading, spacing: 24) {
            RemoteControlPreview().padding(.leading, 12)
            Text("Kinofin").font(.headline).padding(.top, 16)
            VStack(spacing: 0) {
                // As App-iOS/KinofinShortcuts.swift declares them.
                row("Resume Watching", "play.circle")
                Divider(); row("Play…", "play.fill")
                Divider(); row("Open…", "film")
                Divider(); row("Pause Device", "pause.fill")
            }.padding(.horizontal, 20).background(Color(white: 0.13), in: .rect(cornerRadius: 28))
            Text("Say them to Siri, run them from Spotlight or put them in a Shortcut.").font(.footnote).foregroundStyle(.secondary)
            Spacer()
        }.padding(.top, 16)
    }
    private func row(_ title: String, _ symbol: String) -> some View {
        Label(title, systemImage: symbol).frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
    }
}
#endif
