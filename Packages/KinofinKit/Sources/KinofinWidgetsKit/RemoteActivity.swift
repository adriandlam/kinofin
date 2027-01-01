#if os(iOS)
import ActivityKit
import AppIntents
import KinofinModels
import SwiftUI
import UIKit
import WidgetKit

public struct RemoteActivityAttributes: ActivityAttributes {
    public typealias ContentState = AwayPlayback
    public var deviceID: String
    public init(deviceID: String) { self.deviceID = deviceID }
}

public struct RemoteArtwork: View {
    let state: AwayPlayback
    public init(_ state: AwayPlayback) { self.state = state }
    public var body: some View {
        Group {
            if let data = state.artwork, let image = UIImage(data: data) { Image(uiImage: image).resizable().scaledToFill() }
            // A glyph on a lighter grey: without artwork the slot (and the Dynamic Island's minimal view) still reads.
            else {
                ZStack {
                    Color(white: 0.2)
                    Image(systemName: state.hasLength ? "film" : "tv").foregroundStyle(.secondary)
                }
            }
        }.clipped().clipShape(.rect(cornerRadius: 8)).accessibilityHidden(true)
    }
}
public struct RemoteActivityCard: View {
    let state: AwayPlayback
    public init(_ state: AwayPlayback) { self.state = state }
    public var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                RemoteArtwork(state).frame(width: 80, height: 46)
                VStack(alignment: .leading, spacing: 4) {
                    Text(state.title).font(.headline).lineLimit(1)
                    Text(state.detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            if state.hasLength {
                RemoteActivityProgress(state)
                HStack {
                    if state.paused {
                        Text(PlaybackClock.text(state.position))
                        Spacer()
                        Text("−" + PlaybackClock.text(state.duration - state.position))
                    } else {
                        Text(timerInterval: state.interval, countsDown: false)
                        Spacer()
                        HStack(spacing: 0) {
                            Text("−")
                            Text(timerInterval: state.interval, countsDown: true).fixedSize()
                        }
                    }
                }.font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            RemoteActivityButtons(state)
        }.padding(16).foregroundStyle(.white).tint(.white)
    }
}
public struct RemoteActivityProgress: View {
    let state: AwayPlayback
    public init(_ state: AwayPlayback) { self.state = state }
    public var body: some View {
        // One name in both states: the Play or Pause button beside it already says which.
        if state.paused { ProgressView(value: state.fraction).accessibilityLabel("Progress") }
        else { ProgressView(timerInterval: state.interval, countsDown: false) { EmptyView() } currentValueLabel: { EmptyView() }.accessibilityLabel("Progress") }
    }
}
public struct RemoteActivityButtons: View {
    let state: AwayPlayback
    public init(_ state: AwayPlayback) { self.state = state }
    public var body: some View {
        HStack(spacing: 28) {
            if state.skips { skip(.back) }
            if state.paused {
                Button(intent: RemoteActionIntent(.play, deviceID: state.deviceID)) { Image(systemName: "play.fill").frame(width: 52, height: 44) }
                    .disabled(!state.canPause).accessibilityLabel("Play")
            } else {
                Button(intent: PauseDeviceIntent(id: state.deviceID, name: state.deviceName ?? state.detail)) { Image(systemName: "pause.fill").frame(width: 52, height: 44) }
                    .disabled(!state.canPause).accessibilityLabel("Pause")
            }
            if state.skips { skip(.forward) }
        }.font(.title2).buttonStyle(.plain).frame(maxWidth: .infinity)
    }

    private func skip(_ command: AwayCommand) -> some View {
        let forward = command == .forward
        return Button(intent: RemoteActionIntent(command, deviceID: state.deviceID)) {
            Image(systemName: NowPlayingPresentation.stepSymbol(forward: forward, seconds: state.step))
                .frame(width: 44, height: 44)
        }
        .disabled(!state.canSeek)
        .accessibilityLabel(NowPlayingPresentation.stepLabel(forward: forward, seconds: state.step))
    }
}
public struct KinofinRemoteActivity: Widget {
    public init() {}
    public var body: some WidgetConfiguration {
        ActivityConfiguration(for: RemoteActivityAttributes.self) { context in
            RemoteActivityCard(context.state)
                .activityBackgroundTint(Color(white: 0.09))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(NowPlayingLink.url(deviceID: context.attributes.deviceID))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) { RemoteActivityCard(context.state) }
            } compactLeading: {
                RemoteArtwork(context.state).frame(width: 24, height: 24)
            } compactTrailing: {
                // A status, not a button: read as the state, not as the symbol's action.
                Image(systemName: context.state.paused ? "play.fill" : "pause.fill").foregroundStyle(.white)
                    .accessibilityLabel(context.state.paused ? "Paused" : "Playing")
            } minimal: {
                RemoteArtwork(context.state).frame(width: 24, height: 24)
            }.widgetURL(NowPlayingLink.url(deviceID: context.attributes.deviceID))
        }
    }
}
public struct KinofinRemoteControl: ControlWidget {
    public init() {}
    public var body: some ControlWidgetConfiguration {
        // WidgetKit uses this kind to identify controls people already added.
        StaticControlConfiguration(kind: "com.kinofin.remote") {
            ControlWidgetButton(action: OpenRemoteIntent()) { Label("Kinofin Remote", systemImage: "appletvremote.gen4") }
        }.displayName("Kinofin Remote").description("Open Now Playing for the device you last played on.")
    }
}
public struct RemoteControlPreview: View {
    public init() {}
    public var body: some View {
        // Control Center's round button, its name under it in two lines (`Controls.png`).
        VStack(spacing: 8) {
            Image(systemName: "appletvremote.gen4").font(.system(size: 28))
                .frame(width: 76, height: 76).background(.white.opacity(0.2), in: .circle)
            Text("Kinofin\nRemote").font(.caption).multilineTextAlignment(.center)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("Kinofin Remote")
    }
}
#endif
