import KinofinKit
import KinofinModels
import SwiftUI

/// What Get Info says of one copy of a title: a few tags, then its file, its picture and every track, as rows.
enum MediaFacts {
    struct Row: Equatable, Identifiable {
        let label: String
        let value: String
        /// "Default", beside the track a file starts with.
        var note: String?
        /// A path: set under its label, across the row.
        var long = false
        var id: String { "\(label)/\(value)" }
    }

    struct Section: Equatable, Identifiable {
        let title: String
        let rows: [Row]
        var id: String { title }
    }

    /// "4K", "Dolby Vision", "HEVC", "Dolby TrueHD 7.1", "MKV", "4.4 GB": the copy at a glance.
    static func tags(_ copy: PlayableCopy) -> [String] {
        let streams = copy.source.mediaStreams
        let video = streams.first { $0.type == .video }
        let audio = streams.first { $0.type == .audio && $0.isDefault == true } ?? streams.first { $0.type == .audio }
        let range = video.flatMap(MediaWording.dynamicRange)
        return [
            copy.quality.replacingOccurrences(of: " HDR", with: ""), range == "SDR" ? nil : range,
            MediaWording.codec(video?.codec),
            audio.flatMap(MediaWording.sound), kind(copy.source), copy.source.size.map(DownloadManifest.size),
        ].compactMap { $0 }
    }

    static func sections(_ copy: PlayableCopy, added: Date?, runtime: Int64?) -> [Section] {
        let source = copy.source
        let streams = source.mediaStreams
        var file = [Row(label: "Server", value: copy.serverName)]
        // The path ends in the file's name, and the tags above say its kind: neither gets a row of its own.
        if let path = source.path, !path.isEmpty { file.append(Row(label: "Location", value: path, long: true)) }
        if let bytes = source.size { file.append(Row(label: "Size", value: DownloadManifest.size(bytes))) }
        if let ticks = source.runTimeTicks ?? runtime, ticks > 0 { file.append(Row(label: "Duration", value: EpisodeLabels.runtime(ticks: ticks))) }
        if let rate = source.bitrate, rate > 0 { file.append(Row(label: "Bit Rate", value: KeepUpOffer.bitrateLabel(rate))) }
        if let added {
            // Day first, as a release date is written on a request's page.
            file.append(Row(label: "Date Added", value: RequestsRules.releaseDay(added, month: .wide, year: true, timeZone: .current)))
        }
        var sections = [Section(title: "File", rows: file)]

        if let video = streams.first(where: { $0.type == .video }) {
            var rows: [Row] = []
            if let name = MediaWording.codec(video.codec) { rows.append(Row(label: "Codec", value: [name, video.profile].compactMap { $0 }.joined(separator: ", "))) }
            if let width = video.width, let height = video.height { rows.append(Row(label: "Resolution", value: "\(width) × \(height)")) }
            if let ratio = video.aspectRatio, !ratio.isEmpty { rows.append(Row(label: "Aspect Ratio", value: ratio)) }
            if let rate = video.averageFrameRate ?? video.realFrameRate, rate > 0 { rows.append(Row(label: "Frame Rate", value: frameRate(rate))) }
            if let range = MediaWording.dynamicRange(video) { rows.append(Row(label: "Dynamic Range", value: range)) }
            if let depth = video.bitDepth { rows.append(Row(label: "Bit Depth", value: "\(depth)-bit")) }
            if let space = colorSpace(video.colorSpace) { rows.append(Row(label: "Color Space", value: space)) }
            if let rate = video.bitRate, rate > 0 { rows.append(Row(label: "Bit Rate", value: KeepUpOffer.bitrateLabel(rate))) }
            if !rows.isEmpty { sections.append(Section(title: "Video", rows: rows)) }
        }
        for (title, type) in [("Audio", StreamKind.audio), ("Subtitles", .subtitle)] {
            let tracks = streams.filter { $0.type == type }
            let rows = tracks.map { track in
                Row(
                    label: TrackLabels.label(track, among: tracks), value: type == .audio ? audioDetail(track) : subtitleDetail(track),
                    note: track.isDefault == true ? "Default" : nil)
            }
            if !rows.isEmpty { sections.append(Section(title: title, rows: rows)) }
        }
        return sections
    }

    /// The last part of a server's path, whichever way its slashes lean.
    static func fileName(_ path: String) -> String {
        path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path
    }

    /// "MKV": the file's own extension, else the first of the container's names (a server lists "mov,mp4,m4a").
    static func kind(_ source: MediaSource) -> String? {
        let name = source.path.map(fileName) ?? ""
        if let dot = name.lastIndex(of: "."), name.distance(from: dot, to: name.endIndex) <= 6 {
            return String(name[name.index(after: dot)...]).uppercased()
        }
        return source.container?.split(separator: ",").first.map { $0.uppercased() }
    }

    /// "23.976 fps", "24 fps", "59.94 fps".
    static func frameRate(_ rate: Double) -> String {
        "\(rate.formatted(.number.precision(.fractionLength(0...3)).grouping(.never))) fps"
    }

    static func colorSpace(_ name: String?) -> String? {
        guard let name, !name.isEmpty else { return nil }
        return switch name.lowercased() {
        case "bt2020nc", "bt2020c", "bt2020": "BT.2020"
        case "bt709": "BT.709"
        case "smpte170m", "bt470bg": "BT.601"
        default: name
        }
    }

    /// "Dolby TrueHD 7.1, 4.1 Mbps".
    static func audioDetail(_ track: MediaStream) -> String {
        [MediaWording.sound(track), track.bitRate.flatMap { $0 > 0 ? KeepUpOffer.bitrateLabel($0) : nil }].compactMap { $0 }.joined(separator: ", ")
    }

    /// "PGS", "SRT, External".
    static func subtitleDetail(_ track: MediaStream) -> String {
        [MediaWording.codec(track.codec), track.isExternal == true ? "External" : nil].compactMap { $0 }
            .joined(separator: ", ")
    }
}

/// Get Info (⌘I, or a title's menu): a sheet on the file behind a title, as the TV app's is. Which copy, then its
/// file, its picture and every audio and subtitle track. Done, Return or Esc closes it.
///
/// It was a column at the window's right with nothing on it to close it, 280 pt wide: room for a quality, a server
/// and a list of languages (owner, 2026-12-02: "looks kinda weird? can't close either").
struct InfoSheet: View {
    let item: MergedItem
    @Environment(LibraryModel.self) private var library
    @Environment(\.dismiss) private var dismiss
    /// The copy the sheet is about, when the title has more than one.
    @State private var picked: String?

    var body: some View {
        // The title's page, when it's open or was pointed at, already has the answer: nothing is asked twice.
        let model = library.detail(item)
        let copy = model.copies.first { $0.id == picked } ?? model.selected ?? model.copies.first
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text(item.title)
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(2)
                    .accessibilityAddTraits(.isHeader)
                if let copy {
                    HStack(spacing: 6) {
                        ForEach(MediaFacts.tags(copy), id: \.self) { Tag(text: $0) }
                    }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 4)
            Form {
                if let copy {
                    if model.copies.count > 1 {
                        Picker("Copy", selection: Binding(get: { copy.id }, set: { picked = $0 })) {
                            ForEach(model.copies) { Text("\($0.serverName), \($0.quality)").tag($0.id) }
                        }
                    }
                    let added = model.merged.copies.first { $0.serverID == copy.serverID }?.item.dateCreated
                    ForEach(MediaFacts.sections(copy, added: added, runtime: model.item.runTimeTicks)) { section in
                        Section(section.title) { ForEach(section.rows) { FactRow(row: $0) } }
                    }
                } else if model.loaded {
                    Section { ForEach(Self.general(model, library: library)) { FactRow(row: $0) } }
                } else {
                    // The file's rows, redacted, until the servers answer.
                    Section("File") {
                        ForEach(["Server", "Size", "Duration", "Bit Rate", "Date Added"], id: \.self) { LabeledContent($0, value: "Placeholder") }
                    }
                    .redacted(reason: .placeholder)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(20)
        }
        .frame(width: 520, height: 620)
        .onExitCommand { dismiss() }
        .task(id: model.id) { if !model.loaded { await model.load() } }
    }

    /// A title with no file of its own (a show), or none on a server that answers: where it is and when it came.
    static func general(_ model: TitlePage, library: LibraryModel) -> [MediaFacts.Row] {
        var rows: [MediaFacts.Row] = []
        let servers = model.merged.copies.compactMap { copy in library.accounts.first { $0.serverID == copy.serverID }?.serverName }
        var seen = Set<String>()
        let names = servers.filter { seen.insert($0).inserted }
        if !names.isEmpty { rows.append(.init(label: names.count == 1 ? "Server" : "Servers", value: names.formatted(.list(type: .and)))) }
        if model.isShow, !model.episodes.isEmpty {
            rows.append(.init(label: "Seasons", value: String(model.seasons.filter { $0 > 0 }.count)))
            rows.append(.init(label: "Episodes", value: String(model.episodes.count)))
        }
        if let added = model.merged.copies.compactMap(\.item.dateCreated).min() {
            rows.append(.init(label: "Date Added", value: RequestsRules.releaseDay(added, month: .wide, year: true, timeZone: .current)))
        }
        return rows
    }

    private struct Tag: View {
        let text: String

        var body: some View {
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .frame(height: 20)
                .background(Palette.fill, in: .capsule)
        }
    }

    private struct FactRow: View {
        let row: MediaFacts.Row

        var body: some View {
            if row.long {
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.label)
                    Text(row.value)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .contextMenu {
                    Button("Copy") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(row.value, forType: .string)
                    }
                }
            } else {
                LabeledContent(row.label) {
                    HStack(spacing: 8) {
                        if let note = row.note {
                            Text(note)
                                .font(.system(size: 10, weight: .medium))
                                .padding(.horizontal, 6)
                                .frame(height: 16)
                                .background(Palette.fill, in: .capsule)
                        }
                        Text(row.value).textSelection(.enabled).multilineTextAlignment(.trailing)
                    }
                }
            }
        }
    }
}
