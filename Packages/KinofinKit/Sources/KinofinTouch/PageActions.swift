#if os(iOS)
import KinofinKit
import KinofinModels
import SwiftUI

enum TitlePageAction {
    case play, episode(String), season(Int), favorite, extra(String)
    /// What Play starts with, picked beforehand: a copy (nil, Automatic), a track by its number, -1 for no subtitles.
    case source(String?), audio(Int), subtitle(Int)
    /// An episode's menu: Play On a device or on this one, or from its start.
    case episodeOn(String, RemoteTarget), episodeHere(String), episodeFromStart(String)
    case menu(ItemMenuEntry), playlist(String), newPlaylist(String)
}
#endif
