# Contributing to Kinofin

Bug reports, fixes and small improvements are welcome. For a new feature or a change to how something behaves, open
an issue first so we can agree on it before you write code. [docs/roadmap.md](docs/roadmap.md) lists what is planned
and what Kinofin won't do.

## Set up

You need a Mac with Apple silicon, macOS 26, Xcode 27 (Xcode 26 can't compile it) and XcodeGen
(`brew install xcodegen`).

```sh
git clone https://github.com/adriandlam/kinofin.git
cd kinofin
make cert          # once: the "Kinofin Self-Signed" signing identity (or pass SIGN_IDENTITY=- to each make)
make build         # Mac app, Debug
make run           # Mac app, Release (optimized), then opens it
make build-ios-sim # iOS app for the simulator
make test          # the package's tests
```

`Kinofin.xcodeproj` is generated from `project.yml` and isn't in Git. Change `project.yml`, never the project file.
To run or debug in Xcode, run `make project` and open it.

For a second checkout, run `make worktree NAME=<name>`. It goes to `../kinofin-wt` and shares the 1.8 GB of video
libraries with this one.

You don't need a Jellyfin server for most work. The tests use fakes, `make run ARGS="-KinofinLibrary synthetic:200"`
opens the Mac app on 200 invented movies with no network or Keychain, and the iOS gallery screens (under Tests) show
sample data.

The Mac app you build is called Kinofin Dev, with "Dev" on its Dock icon. It stands beside the released Kinofin and has
its own sign-ins, settings and downloads (`~/Library/Application Support/Kinofin Dev`), so nothing you try can touch
yours. It never updates itself, and `kinofin://` links open the released app. To open a link in Kinofin Dev, write
`kinofin.debug://` instead. Only `make release-mac` and `make release-mac-signed` build the real one.

### The TV app

The app for Android TV and Fire TV is in `android/` and needs no Xcode, only a JDK and the Android SDK:

```sh
brew install openjdk@21
brew install --cask android-commandlinetools
JAVA_HOME="$(brew --prefix openjdk@21)/libexec/openjdk.jdk/Contents/Home" sdkmanager --licenses
make build-tv      # the APK
make test-tv       # its tests
```

The first build downloads the parts of the SDK it needs. To run it on a TV, turn on ADB debugging there (Fire TV:
Settings › My Fire TV › About, press the device's name seven times, then Developer Options), and run
`make install-tv TV=<the TV's IP address>`. It installs as Kinofin Dev.

### Signing

`make cert` adds a self-signed code-signing certificate named "Kinofin Self-Signed" to your login keychain, and the
Mac build signs with it by default. `security delete-identity -c "Kinofin Self-Signed"` removes it. To do without it,
pass `SIGN_IDENTITY=-` to the Mac build or run command for an ad-hoc signature.

With either one, every rebuild signs you out of your servers: macOS ties a Keychain item to the build's hash unless
the app is signed with an Apple team. To keep your sign-ins, put your development identity and team in the
git-ignored `local.mk`. The team ID is the OU of that certificate.

```make
SIGN_IDENTITY = Apple Development
DEVELOPMENT_TEAM = <team ID>
```

`make build-ios` builds for a device using `DEVELOPMENT_TEAM` in `local.mk`. The bundle IDs in `project.yml` are
registered to my team, so on another team a device build signs only after you change the app's and the widget's ID
locally. Don't commit that change. The app's iCloud entitlement also needs a paid developer account, and its Declared
Age Range entitlement may: take out of `project.yml`, locally too, what Xcode refuses. The simulator build needs no
signing.

### Trakt

Trakt sign-in (Settings › Integrations) needs a Trakt app of your own. Builds without one say so in Settings.

1. Create an app under [My Apps](https://developer.trakt.tv/apps) with the redirect URI `kinofin://trakt`. Trakt asks
   you to link your GitHub account first.
2. Set `TRAKT_CLIENT_ID = <client ID>` in `local.mk`. Use `TRAKT_REDIRECT_URI` for a different redirect URI.
3. Run `make build`.

Kinofin signs in with PKCE and needs only the client ID.

## Tests

`make test` first checks that the docs and the website state the same facts as the code (`scripts/check-facts.sh`),
then runs `swift test` on `Packages/KinofinKit` on the Mac. It covers KinofinKit, KinofinModels, the Mac views and
the mpv engine. It never compiles the iOS views (KinofinTouch), which only build for iOS, so a passing run says
nothing about them. If you touch them, run `make build-ios-sim` as well. While you work, `make check-ios` is the
quicker way to see whether they compile.

New logic belongs in `KinofinModels` (or `KinofinKit` for networking and storage) with a test next to the existing
ones. Tests use Swift Testing and the fakes in `KinofinTestSupport`; they never reach a real server.

### Gallery screens

A DEBUG iOS build launched with `-gallery <name>` shows one screen with sample data, so you can look at a screen
without a server. With a simulator booted:

```sh
make build-ios-sim
xcrun simctl install booted build/DerivedData/Build/Products/Debug-iphonesimulator/Kinofin-iOS.app
xcrun simctl launch booted com.kinofin.Kinofin -gallery home
```

`home`, `movie`, `settings` and `buttons` are four of the names. The rest are in `TouchGallery.swift` and in each
`*GalleryView`'s `names`.

## Conventions

- Comments explain why the code is the way it is. Keep them accurate when you change the code.
- In code comments, "owner" is me, the maintainer. A comment with a date and "owner", such as `(owner, 2026-12-13)`,
  records a decision I made on purpose. Don't reverse one in a PR without discussing it in an issue first.
- Follow Apple's Human Interface Guidelines and prefer the system's SwiftUI components to custom ones. If you depart
  from the HIG, say why in the PR.
- The Mac and iOS apps share rules on purpose (`MacParityTests`). When you change a rule one of them uses, check the
  other.
- Every file in `KinofinTouch` stays wrapped in `#if os(iOS)`.
- No new third-party dependencies, analytics or tracking.

[AGENTS.md](AGENTS.md) is written for coding agents, but it is also the map of the repo: which target holds what, the
gallery screens and what not to do.

## Reporting a bug

Search the existing issues first, then use the bug form in
[GitHub Issues](https://github.com/adriandlam/kinofin/issues). It asks for a diagnostics report, which the app writes
for you: [Using Kinofin](docs/using-kinofin.md#diagnostics) says where to find it and what is in it. Read it before
you post it.

Security problems don't go in public issues; see [SECURITY.md](SECURITY.md).

## Pull requests

- Keep each PR to one change.
- Add or update tests for any logic you change, and make sure `make test` passes.
- Build the platform you touched: `make build` for the Mac, `make build-ios-sim` for iPhone and iPad. CI also builds
  the iPhone and iPad app in Release (`make build-ios-sim IOS_CONFIG=Release`), because the gallery code is DEBUG
  only and code that uses it can build in Debug and fail in Release.
- For UI changes, include before and after screenshots, on each platform the change affects. The gallery screens are
  handy for this.
- Check Dynamic Type, VoiceOver labels and Reduce Motion for anything you add to the UI.

### Title and release notes

Pull requests are squash-merged, so the title becomes the commit on `main`. Start it with the area it changes:
`Downloads: keep the next two episodes ready`.

| Area | What belongs there |
| --- | --- |
| Playback | The player, quality, audio and subtitles, Picture in Picture, the iPhone as a remote |
| Library | Home, title pages, search and Explore, collections, playlists |
| Downloads | Saving films and episodes, and watching offline |
| Integrations | Seerr requests, Trakt |
| Servers | Adding servers, signing in, addresses |
| General | Everything else: settings, appearance, speed across the app |

Without an area, the notes go under General. A device isn't an area: when a change is only on one, say so in the
sentence, as in "Added Picture in Picture on the Mac."

End the description with what changes for people who use Kinofin, one sentence a line, starting with Added, Improved or
Fixed:

```
Release Notes:

- Added a sleep timer.
- Fixed subtitles that stayed on screen after seeking.
```

Write `- N/A` when nobody will notice the change. Don't edit CHANGELOG.md: a bot copies these lines into it, with your
pull request and your GitHub name.

## Releases

`main` always works and holds the next release. After every merge, a bot updates one pull request named
`Kinofin x.y.z` with the next version and its notes, and I merge it to ship. [docs/releasing.md](docs/releasing.md)
has the rest: version numbers, TestFlight, Mac signing, Mac updates and the secrets they need.

By contributing, you agree that your contribution is licensed under GPL-3.0-or-later, the project's licence.
