import KinofinKit
import KinofinModels
import SwiftUI

/// The sidebar's Libraries row: each server's libraries, as the server has them. One opens its titles.
struct LibrariesView: View {
    @Environment(LibraryModel.self) private var library

    var body: some View {
        let libraries = library.libraries
        List {
            ForEach(libraries.sections) { section in
                Section {
                    ForEach(section.libraries, id: \.self) { copy in
                        NavigationLink(value: LibraryModel.Route.grid(.library(copy))) {
                            Label(copy.item.name, systemImage: ServerLibraries.symbol(copy.item.collectionType))
                        }
                    }
                    .listRowInsets(.horizontal, ListPage.inset)
                } header: {
                    if let title = section.title { Text(title).padding(.leading, ListPage.inset) }
                }
            }
            if let note = libraries.note {
                Text(note).font(.system(size: 11)).foregroundStyle(.secondary).listRowSeparator(.hidden)
                    .listRowInsets(.horizontal, ListPage.inset)
            }
        }
        .modifier(ListPage())
        .safeAreaInset(edge: .top) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Libraries").font(.system(size: 26, weight: .bold)).accessibilityAddTraits(.isHeader)
                ServersAwayLine()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 40).padding(.vertical, 8)
        }
        .task { await library.refreshHome(unlessFresh: true) }
    }
}

/// A page that is a list, this one and Playlists, on the other pages' background.
struct ListPage: ViewModifier {
    /// Rows start under the page's title, 40 pt in: a list has 8 of its own.
    static let inset: CGFloat = 32

    func body(content: Content) -> some View {
        content.listStyle(.plain).scrollContentBackground(.hidden).background(Palette.window)
    }
}
