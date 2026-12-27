import KinofinKit
import KinofinModels
import MediaAccessibility
import SwiftUI

/// Settings: nine panes, each a stock grouped form whose rows are a label and a control.
/// A row is here only if people really differ on it: what one answer suits everybody is decided, not asked.
public struct SettingsView: View {
    @Bindable var app: AppModel
    /// Whether the app looks for a new version by itself; nil in a build that can't update itself.
    let checksForUpdates: Binding<Bool>?

    public init(app: AppModel, checksForUpdates: Binding<Bool>? = nil) {
        self.app = app
        self.checksForUpdates = checksForUpdates
    }

    public var body: some View {
        TabView(selection: $app.settingsPane) {
            tab(.general) { GeneralPane(app: app, checksForUpdates: checksForUpdates) }
            tab(.servers) { ServersPane(app: app) }
            tab(.home) { HomePane(app: app) }
            tab(.libraries) { LibrariesPane(app: app) }
            tab(.playback) { PlaybackPane() }
            tab(.downloads) { DownloadsPane(app: app) }
            tab(.languages) { LanguagesPane() }
            tab(.subtitles) { SubtitlesPane(app: app) }
            tab(.integrations) { IntegrationsPane(app: app) }
        }
        .frame(width: 680)  // the board's Settings window; each pane is as tall as its rows
        .preferredColorScheme(.dark)
        .environment(\.images, app.library?.images)
        // Add Server… from here: first run in miniature, over this window.
        .sheet(item: Binding(get: { app.sheetInSettings ? app.sheet.map(SheetBox.init) : nil }, set: { if $0 == nil { app.closeSheet() } })) { box in
            FirstRunView(model: box.model, accounts: app.accounts) { app.closeSheet() }
        }
        .environment(\.diagnostics) { await app.diagnosticsText() }
    }

    private func tab(_ pane: SettingsPane, @ViewBuilder _ content: () -> some View) -> some TabContent<SettingsPane> {
        Tab(pane.title, systemImage: pane.symbol, value: pane, content: content)
    }
}

public enum SettingsPane: String, CaseIterable { case general, servers, home, libraries, playback, downloads, languages, subtitles, integrations }

extension SettingsPane {
    var title: String { rawValue.capitalized }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .servers: "server.rack"
        case .home: "house"
        case .libraries: "rectangle.stack"
        case .playback: "play.circle"
        case .downloads: "arrow.down.circle"
        case .languages: "globe"
        case .subtitles: "captions.bubble"
        case .integrations: "puzzlepiece.extension"
        }
    }

    /// What is on it, for the command bar to find it by: "caption style" is Subtitles'.
    var keywords: [String] {
        switch self {
        case .general: ["poster size", "spoilers", "remote control", "device name", "artwork cache", "storage", "version", "crash reports"]
        case .servers: ["server address", "sign out", "user", "disconnect", "jellyfin"]
        case .home: ["home rows", "shelves", "hide watched", "recently added"]
        case .libraries: ["hide library", "hidden", "sidebar", "show"]
        case .playback: ["default quality", "player", "mpv", "avplayer", "skip intros", "credits", "recaps", "autoplay", "up next", "seeking", "copy", "night audio", "volume boost", "loud"]
        case .downloads: ["remove watched", "offline", "delete", "storage limit"]
        case .languages: ["audio language", "subtitle language", "sdh", "foreign"]
        case .subtitles: ["caption style", "font", "size", "color", "look"]
        case .integrations: [SeerrModel.secretKey, "trakt", "requests"]
        }
    }
}

/// Library and Storage.
struct GeneralPane: View {
    let app: AppModel
    var checksForUpdates: Binding<Bool>?
    @AppStorage(Preferences.Key.posterSize.rawValue) private var posterSize = Preferences.Default.posterSize
    @AppStorage(Preferences.Key.hideSpoilers.rawValue) private var hideSpoilers = Preferences.Default.hideSpoilers
    @AppStorage(Preferences.Key.remoteControl.rawValue) private var remoteControl = Preferences.Default.remoteControl
    @AppStorage(Preferences.Key.deviceName.rawValue) private var deviceName = Preferences.Default.deviceName
    @AppStorage(Preferences.Key.askCrashReports.rawValue) private var askCrashReports = Preferences.Default.askCrashReports
    @State private var cacheSize: Int?

    private var cacheText: String {
        cacheSize.map { DownloadManifest.size(Int64($0)) } ?? ""
    }

    var body: some View {
        Form {
            Section("Library") {
                Slider(value: $posterSize, in: SettingsChoices.posterSizes, step: SettingsChoices.posterStep) {
                    Text("Poster size")
                } minimumValueLabel: {
                    Text("Small").font(.caption).foregroundStyle(.secondary)
                } maximumValueLabel: {
                    Text("Large").font(.caption).foregroundStyle(.secondary)
                }
                Toggle("Hide spoilers", isOn: $hideSpoilers)
            }
            Section("Remote Control") {
                Toggle("Allow other devices to control Kinofin", isOn: $remoteControl)
                TextField("Device name", text: $deviceName, prompt: Text(ClientIdentity.systemName))
                    .onSubmit { app.applyDeviceName() }
            }
            Section("Storage") {
                LabeledContent("Artwork cache") {
                    HStack(spacing: 10) {
                        Text(cacheText)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                        Button("Clear") {
                            Task {
                                await app.clearArtwork()
                                cacheSize = await app.artworkCacheSize()
                            }
                        }
                        .disabled(cacheSize == 0)
                    }
                }
            }
            Section("Privacy") {
                Toggle("Ask to send crash reports", isOn: $askCrashReports)
            }
            if let checksForUpdates {
                Section("Updates") {
                    Toggle("Check for updates automatically", isOn: checksForUpdates)
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .task { cacheSize = await app.artworkCacheSize() }
        // Off: never asked, and nothing kept to ask about.
        .onChange(of: askCrashReports) { if !askCrashReports { CrashReporter.shared.discard() } }
        .onChange(of: remoteControl) { app.syncRemote() }
        // A name typed and left without Return still counts.
        .onDisappear { app.applyDeviceName() }
    }
}

/// Player and Audio (in a build with mpv), Video, Skipping, Up Next and Seeking. One value per row.
struct PlaybackPane: View {
    @AppStorage(Preferences.Key.engine.rawValue) private var engine = Preferences.Default.engine
    @AppStorage(Preferences.Key.maxBitrate.rawValue) private var maxBitrate = Preferences.Default.maxBitrate
    @AppStorage(Preferences.Key.skipIntros.rawValue) private var skipIntros = Preferences.Default.skipIntros
    @AppStorage(Preferences.Key.skipCredits.rawValue) private var skipCredits = Preferences.Default.skipCredits
    @AppStorage(Preferences.Key.skipRecaps.rawValue) private var skipRecaps = Preferences.Default.skipRecaps
    @AppStorage(Preferences.Key.autoplayNext.rawValue) private var autoplayNext = Preferences.Default.autoplayNext
    @AppStorage(Preferences.Key.countdown.rawValue) private var countdown = Preferences.Default.countdown
    @AppStorage(Preferences.Key.resumeRewind.rawValue) private var resumeRewind = Preferences.Default.resumeRewind
    @AppStorage(Preferences.Key.seekStep.rawValue) private var savedSeekStep: Int?
    @AppStorage(Preferences.Key.bigSeekStep.rawValue) private var bigSeekStep = Preferences.Default.bigSeekStep
    @AppStorage(Preferences.Key.nightAudio.rawValue) private var nightAudio = Preferences.Default.nightAudio
    @AppStorage(Preferences.Key.volumeBoost.rawValue) private var volumeBoost = Preferences.Default.volumeBoost
    var hasMPV = Engines.mpv != nil

    private var audioFooter: String {
        let what = "Night audio plays everything in stereo and evens out Dolby Digital sound."
        return switch engine {
        case .avPlayer: "Night audio and volume boost need mpv, and Player is set to AVPlayer."
        // Everything plays with mpv already, HDR too.
        case .mpv: what
        case .automatic: "\(what) With either on, SDR titles play with mpv, which has no Picture in Picture or AirPlay video on the Mac. \(SettingsChoices.audioLimits)"
        }
    }

    var body: some View {
        Form {
            if hasMPV {
                Section {
                    Picker("Player", selection: $engine) {
                        Text("Automatic").tag(EngineSetting.automatic)
                        Text("AVPlayer").tag(EngineSetting.avPlayer)
                        Text("mpv").tag(EngineSetting.mpv)
                    }
                } header: {
                    Text("Player")
                } footer: {
                    Text(Self.engineNote(engine)).foregroundStyle(.secondary)
                }
            }
            Section("Video") {
                // The Auto saved before it went (-1) shows as Original, as it plays.
                Picker("Quality", selection: Binding(get: { Quality(stored: maxBitrate).stored }, set: { maxBitrate = $0 })) {
                    Text("Original").tag(Quality.original.stored)
                    Divider()
                    ForEach(SettingsChoices.bitrates, id: \.self) { Text(SettingsChoices.qualityTitle($0 * 1_000_000)).tag($0 * 1_000_000) }
                }
            }
            if hasMPV {
                Section {
                    Group {
                        Toggle("Night audio", isOn: $nightAudio)
                        Picker("Volume boost", selection: $volumeBoost) {
                            ForEach(VolumeBoost.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                    }
                    .disabled(engine == .avPlayer)
                } header: {
                    Text("Audio")
                } footer: {
                    Text(audioFooter)
                        .foregroundStyle(.secondary)
                }
            }
            Section("Skipping") {
                Toggle("Skip intros", isOn: $skipIntros)
                Toggle("Skip credits", isOn: $skipCredits)
                Toggle("Skip recaps", isOn: $skipRecaps)
            }
            Section("Up Next") {
                Toggle("Autoplay next episode", isOn: $autoplayNext)
                seconds("Countdown", $countdown, SettingsChoices.countdowns).disabled(!autoplayNext)
            }
            Section("Seeking") {
                seconds("Rewind on resume", $resumeRewind, SettingsChoices.resumeRewinds)
                seconds("Skip interval", Binding(
                    get: {
                        _ = savedSeekStep
                        return Preferences.shared.seekStep
                    },
                    set: { savedSeekStep = $0 }
                ), SettingsChoices.seekSteps)
                seconds("Skip with Shift", $bigSeekStep, SettingsChoices.bigSeekSteps)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    nonisolated static func engineNote(_ setting: EngineSetting) -> String {
        switch setting {
        case .automatic: "Plays with mpv when the server would otherwise convert a file at a loss, and never when that would cost HDR."
        case .avPlayer: "Always plays with AVPlayer, with Picture in Picture and AirPlay."
        case .mpv: "Always plays with mpv. \(PlayerModel.mpvLimits)"
        }
    }

    private func seconds(_ title: String, _ value: Binding<Int>, _ options: [Int]) -> some View {
        Picker(title, selection: value) {
            ForEach(options, id: \.self) { n in Text(SettingsChoices.seconds(n)).tag(n) }
        }
    }
}

/// The languages a library holds most, by the codes Jellyfin writes on its tracks.
struct LanguagePicker: View {
    let title: String
    let none: String
    @Binding var selection: String
    static let codes = SettingsChoices.languageCodes

    var body: some View {
        Picker(title, selection: $selection) {
            Text(none).tag("")
            Divider()
            ForEach(SettingsChoices.sortedLanguageCodes(with: selection), id: \.self) { code in
                Text(TrackLabels.language(code)).tag(code)
            }
        }
    }
}

/// What a title starts with: the audio's language, and subtitles on or off, in which language, plain or SDH. They
/// were split over two panes, with a third switch (forced only) that was "off" said again.
struct LanguagesPane: View {
    @AppStorage(Preferences.Key.audioLanguage.rawValue) private var audioLanguage = Preferences.Default.audioLanguage
    @AppStorage(Preferences.Key.subtitleLanguage.rawValue) private var subtitleLanguage = Preferences.Default.subtitleLanguage
    @AppStorage(Preferences.Key.subtitlesOn.rawValue) private var subtitlesOn = Preferences.Default.subtitlesOn
    @AppStorage(Preferences.Key.preferAudioDescription.rawValue) private var audioDescription: Bool?
    @State private var systemAudioDescription = Preferences.systemAudioDescription
    @AppStorage(Preferences.Key.showSDH.rawValue) private var showSDH = Preferences.systemSDH
    @AppStorage(Preferences.Key.onlyForeignAudio.rawValue) private var onlyForeignAudio = Preferences.Default.onlyForeignAudio

    var body: some View {
        Form {
            Section("Audio") {
                LanguagePicker(title: "Language", none: "Original", selection: $audioLanguage)
                Toggle("Prefer audio description", isOn: Binding(
                    get: { audioDescription ?? systemAudioDescription }, set: { audioDescription = $0 }))
                    .onReceive(NotificationCenter.default.publisher(
                        for: Notification.Name(kMAAudibleMediaSettingsChangedNotification as String)
                    )) { _ in
                        systemAudioDescription = Preferences.systemAudioDescription
                    }
            }
            Section {
                Toggle("Show subtitles", isOn: $subtitlesOn)
                // Your language is the audio's: with Original there is none to compare with, and the switch rests.
                Toggle(SettingsChoices.onlyForeignTitle(audio: audioLanguage), isOn: $onlyForeignAudio)
                .disabled(!subtitlesOn || audioLanguage.isEmpty)
                LanguagePicker(title: "Language", none: "Same as Audio", selection: $subtitleLanguage).disabled(!subtitlesOn)
                Toggle("Prefer SDH", isOn: $showSDH).disabled(!subtitlesOn)
            } header: {
                Text("Subtitles")
            } footer: {
                Text(SettingsChoices.subtitlesFooter)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}
