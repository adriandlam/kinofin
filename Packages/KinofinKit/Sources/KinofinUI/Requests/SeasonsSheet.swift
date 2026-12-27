import KinofinKit
import KinofinModels
import SwiftUI

/// A show's Request: every season, or the ones ticked, and in which quality, on which server and with which profile
/// when there's a choice, so it is still one step.
struct SeasonsSheet: View {
    let selection: RequestSeasonsSelection
    private var model: RequestPageModel { selection.page }
    @State private var quality: RequestQuality
    @State private var selectedProfiles: [Bool: Int]
    /// One of Seerr's other servers picked for 1080p (false) or 4K (true), and its profile; this request's only, as
    /// what's remembered is the default server's.
    @State private var targets: [Bool: RequestTarget]
    @Environment(LibraryModel.self) private var library
    @State private var all = true
    @State private var chosen: Set<Int> = []
    @Environment(\.dismiss) private var dismiss

    init(selection: RequestSeasonsSelection) {
        self.selection = selection
        _quality = State(initialValue: selection.quality)
        var profiles = selection.page.profiles
        var targets: [Bool: RequestTarget] = [:]
        if let target = selection.target {
            if target.server != nil { targets[selection.quality == .uhd] = target }
            else if let profile = target.profile { profiles[selection.quality == .uhd] = profile }
        }
        _selectedProfiles = State(initialValue: profiles)
        _targets = State(initialValue: targets)
    }

    /// An open quality's rows under Quality: the servers it can go to, the one picked (Seerr's default unless one of
    /// its others is; both goes to the defaults), a lone server's name, and whether its profile is a choice.
    private struct Destination: Identifiable {
        let quality: RequestQuality
        let servers: [SeerrQualityServer]
        let picked: SeerrQualityServer
        let named: String?
        let choosesProfile: Bool
        var id: RequestQuality { quality }
        var additional: Bool { picked.serverID != servers.first?.serverID }
        var rows: Int { (servers.count > 1 || named != nil ? 1 : 0) + (choosesProfile ? 1 : 0) }
    }

    private func destinations(_ open: [RequestChoice]) -> [Destination] {
        [RequestQuality.hd, .uhd].compactMap { quality in
            let target = self.quality == .both ? nil : targets[quality == .uhd]
            guard open.contains(where: { $0.quality == quality }),
                let picked = RequestRules.server(quality, options: model.options, target: target) else { return nil }
            let servers = RequestRules.servers(quality, options: model.options)
            let name = servers.count == 1 ? picked.name : nil
            return Destination(quality: quality, servers: servers, picked: picked, named: name == quality.title ? nil : name,
                choosesProfile: model.options?.choosesProfile == true && picked.profiles.count > 1)
        }
    }

    var body: some View {
        let open = model.choices.filter(\.open)
        let available = RequestPagePresentation.seasons(model.title, quality: quality).filter { $0.taken == nil }.map(\.number)
        let destinations = destinations(open)
        let listsProfiles = destinations.contains(where: \.choosesProfile)
        let qualityRows = (open.count > 1 ? open.count : 0) + destinations.map(\.rows).reduce(0, +)
        VStack(alignment: .leading, spacing: 0) {
            Form {
                if qualityRows > 0 {
                    Section("Quality") {
                        if open.count > 1 {
                            Picker("Quality", selection: $quality) {
                                ForEach(open) { choice in
                                    // The profile is said once: by its own menu below, when it can be chosen.
                                    Text(choice.quality.title + (listsProfiles ? "" : choice.detail.map { ", " + $0 } ?? "")).tag(choice.quality)
                                }
                            }
                            .pickerStyle(.radioGroup)
                            .labelsHidden()
                        }
                        ForEach(destinations) { destination in
                            let quality = destination.quality
                            let server = destination.picked
                            if destination.servers.count > 1 {
                                Picker("\(quality.title) Server", selection: Binding(
                                    get: { server.serverID },
                                    set: { id in targets[quality == .uhd] = id == destination.servers[0].serverID ? nil : RequestTarget(server: id) })) {
                                    ForEach(Array(destination.servers.enumerated()), id: \.element.serverID) { index, other in
                                        Text(RequestRules.serverName(other, type: model.title.mediaType, additional: index > 0) ?? "Default").tag(other.serverID)
                                    }
                                }
                                // Both goes to Seerr's default servers.
                                .disabled(self.quality == .both)
                            } else if let name = destination.named {
                                LabeledContent("\(quality.title) Server", value: name)
                            }
                            if destination.choosesProfile {
                                Picker("\(quality.title) Profile", selection: Binding(
                                    get: {
                                        (destination.additional ? targets[quality == .uhd]?.profile : selectedProfiles[quality == .uhd]) ?? server.profileID
                                    },
                                    set: { id in
                                        if destination.additional {
                                            targets[quality == .uhd] = RequestTarget(server: server.serverID, profile: id)
                                        } else {
                                            selectedProfiles[quality == .uhd] = id
                                        }
                                    })) {
                                    ForEach(server.profiles) { Text($0.name).tag($0.id) }
                                }
                            }
                        }
                    }
                }
                Section {
                    Toggle("All Seasons", isOn: $all)
                    ForEach(model.title.seasons, id: \.self) { season in
                        Toggle("Season \(season)", isOn: Binding(
                            get: { available.contains(season) && (all || chosen.contains(season)) },
                            set: { on in
                                if all { all = false; chosen = Set(available) }
                                if on { chosen.insert(season) } else { chosen.remove(season) }
                            }))
                            .disabled(!available.contains(season))
                    }
                } header: {
                    Text("Request \(model.title.title)")
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(model.title.seasons.count < 8)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Request") {
                    let seasons = all ? available : available.filter(chosen.contains)
                    // One of Seerr's other servers with its profile, else the profile picked on the default; both
                    // goes to the defaults.
                    let target = quality == .both ? nil : targets[quality == .uhd] ?? selectedProfiles[quality == .uhd].map { RequestTarget(profile: $0) }
                    dismiss()
                    Task { await library.sendRequest(model, quality: quality, to: target, seasons: seasons) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(available.isEmpty || (!all && !available.contains(where: chosen.contains)))
            }
            .padding(20)
        }
        .frame(width: 400, height: min(620, 200 + CGFloat(model.title.seasons.count + qualityRows) * 36 + (qualityRows > 0 ? 40 : 0)))
    }
}
