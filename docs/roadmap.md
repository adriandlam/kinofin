# Roadmap

What comes after 0.1.0, in rough order, and what Kinofin will not do. Vote and reaction counts are from 2026-12-01.

## Next

1. **SSO.** Signing in through the Jellyfin SSO plugin is in 0.1.0 and still experimental.
2. **Untouched sound for HDR films.** For now the server converts their TrueHD and DTS sound.
3. **The Mac level with the iPhone.** Settings sync: the Mac app has the code but not the iCloud entitlement.
4. **Small things people ask for.** 1080p downloads, subtitles after a skip back, and a language filter.
5. **Making collections in the app.**
6. **More playback under mpv.** On iPhone and iPad, mpv plays every SDR file AVPlayer can't open. On the Mac, AVPlayer
   stays the default; mpv plays a title only when AVPlayer would need the server to convert it at a loss (styled ASS
   subtitles, converted video, multichannel TrueHD or DTS, a show's audio delay), or when you ask for it. Still to do:
   - HDR under mpv. Automatic won't pick mpv for an HDR copy until EDR has been checked on a real display.
   - Picture in Picture under mpv on the Mac. iPhone and iPad have it.
   - Atmos passthrough, waiting on mpv PR #18801.
   - Dolby Vision profile 7 FEL. mpv applies the second layer since MPVKit 1.1.1; nobody has looked at it on a real
     display.
7. **Two subtitles at once** (Jellyfin Desktop #482, 47 thumbs up) and, on the Mac, their position (Plezy #689, #2174).
   iPhone and iPad have position.
8. **A layout for iPhone Duo, and a Continue Watching widget.**
9. **Other languages.** The app is in English only for now.
10. **Live TV.** Watching is there, with what is on now and next. Recording isn't decided.
11. **A TV app** for Android TV, Fire TV and Apple TV. The Android one is started, in `android/`.

## Later

- **Display refresh-rate matching.** No AVDisplayManager on macOS, so the app has to switch the display mode
  itself. ProMotion displays adapt on their own.
- **Mini player** (Infuse's forum). Float on Top, requested in the same threads, is in 0.1.0.
- **The rest of the command bar's actions in Spotlight and Shortcuts.** They go through App Intents. Play, Open and
  Resume Watching are in 0.1.0; they still bring the app forward to play.
- **A watchlist and watch history.** These are top features.jellyfin.org items (1,309 and 837 votes), but each
  needs server support first. The one above them, Remove from Continue Watching (1,747 votes), is in 0.1.0: it
  clears the title's resume position, which is all the server allows.
- **Small requests.** Player screenshots (Jellyfin Desktop #532) and, on the Mac, the mouse's Forward button.
- **Theme music on detail pages** (Plezy #791).
- **Light appearance.** 0.1.0 is dark only. A light version needs its own pass over the hero, shelves and
  player chrome rather than flipped greys.

## Not planned

- Music and audiobooks.
- Watch Together (SyncPlay) and SharePlay.
- Chromecast. AirPlay covers casting.
- Plex and Emby support.
- Metadata editing and server administration. That stays in Jellyfin's web UI.
- Trackers other than Trakt, and importing Trakt watch history: the Jellyfin Trakt plugin syncs history on the
  server.
