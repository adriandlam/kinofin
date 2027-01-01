# Kinofin

Kinofin is a native Jellyfin client for iPhone, iPad and Mac. If you run more than one server, it shows them as one library. It is in beta.

<p align="center">
  <img src="web/assets/shots/home-phone.webp" width="32%" alt="Home on an iPhone: a featured film and Continue Watching">
  <img src="web/assets/shots/show-phone.webp" width="32%" alt="A show’s downloads on an iPhone: two episodes saved and one coming in">
  <img src="web/assets/shots/downloads-phone.webp" width="32%" alt="Downloads on an iPhone, with the size of each film">
</p>

The films in the pictures are open films made with Blender, used under Creative Commons Attribution and Attribution-ShareAlike licences ([credits](https://kinofin.com/credits)).

## Download

On iPhone and iPad, Kinofin is a beta on TestFlight. [kinofin.com/download](https://kinofin.com/download) has the link, or says when it comes. It needs iOS 26 or iPadOS 26.

The Mac app comes next, as `Kinofin.dmg` on [GitHub Releases](https://github.com/adriandlam/kinofin/releases). Until then you can [build it yourself](#build-from-source). It needs macOS 26 and Apple silicon.

You need a Jellyfin server running 10.10 or later. The automatic tests run against 10.10.7, 10.11.11, 12.0 and 12.4. Seerr and Trakt are optional. [Using Kinofin](docs/using-kinofin.md) covers signing in, links, Shortcuts and playback settings.

## What it does

- One library from several Jellyfin servers. A title on more than one server is listed once. Kinofin picks the copy to play, and you can pick another, for a film or an episode.
- Every library with video in it: movies, TV shows, home videos and music videos.
- Live TV from your server's tuner or channel list, with what's on now and next.
- A Home you arrange: choose its rows and their order, add a library, collection, genre or Trakt list, and hide the libraries you don't want to see.
- Two players: AVPlayer for HDR and AirPlay, and mpv for files the server would otherwise convert. Kinofin picks one for each title, and on the Mac you can choose.
- Downloads, with a set number of unwatched episodes kept per show. iPhone, iPad and Mac play them offline, and iPhone and iPad can wait for Wi-Fi to fetch them.
- Seerr requests, signed in with an account or an API key.
- Trakt scrobbling, and your Trakt watchlist, lists and ratings. So far only invited people can sign in to Trakt.
- Your iPhone as a remote for Kinofin on a Mac or iPad, and for Jellyfin's own app on a TV or in a browser. Playback moves between devices through Jellyfin.
- Skipping intros, credits and recaps when your server marks them, and trickplay thumbnails while you scrub.

## What it doesn't do

Kinofin doesn't record live TV. It has no music, audiobooks, SyncPlay or Chromecast, and it doesn't connect to Plex or Emby; none of these are planned. There is no TV app to download yet; one for Android TV and Fire TV is being built in [`android`](android). For now the app is in English only and dark only. The [roadmap](docs/roadmap.md) has the full list and what is planned.

## Build from source

You need a Mac with Apple silicon, Xcode 27 (Xcode 26 can't compile it) and XcodeGen (`brew install xcodegen`). [CONTRIBUTING.md](CONTRIBUTING.md) covers device builds, signing and Trakt setup.

```sh
make run SIGN_IDENTITY=-   # builds the Mac app as Kinofin Dev and opens it
make build-ios-sim         # builds the iPhone and iPad app for the simulator
make test
```

## Privacy

Kinofin connects to your Jellyfin servers, and to Seerr and Trakt if you sign in to them. On the Mac it also gets new versions from GitHub, by itself only if you say yes. Credentials stay in the device Keychain. Kinofin has no account of its own and no ads, analytics, tracking or crash-reporting SDK. After a crash it asks whether to email a report to support@kinofin.com. On iPhone and iPad, most settings sync through your own iCloud account; sign-ins and server addresses never do.

## Support

Report bugs or request features in [GitHub Issues](https://github.com/adriandlam/kinofin/issues), or email support@kinofin.com. For private security reports, see [SECURITY.md](SECURITY.md).

## License

Kinofin is free software under [GPL-3.0-or-later](LICENSE). See [Licensing](docs/licensing.md) for the bundled libraries and MPVKit pin.

Kinofin is an independent project, not affiliated with or endorsed by Jellyfin, Seerr, Trakt, TMDB or Apple.

Thanks to [Jellyfin](https://jellyfin.org), [Seerr](https://seerr.dev), [Trakt](https://trakt.tv), [mpv](https://mpv.io), [FFmpeg](https://ffmpeg.org), [MPVKit](https://github.com/mpvkit/MPVKit) and [Sparkle](https://sparkle-project.org).
