# AGENTS.md

Kinofin is a native Jellyfin client for iPhone, iPad and Mac. Swift 6, SwiftUI, iOS 26 and macOS 26 only, arm64
only. A TV app for Android TV and Fire TV, in Kotlin, is being built in `android/`. Human-facing docs are in README.md
and CONTRIBUTING.md; this file is the extra context a coding agent needs.

## Layout

- `project.yml`: the XcodeGen spec. `Kinofin.xcodeproj` is generated from it and git-ignored, so never edit the
  project file; change `project.yml` and run `make project` (every build target does this).
- `App/`: the Mac app target (`KinofinApp.swift`, App Intents, updates through Sparkle). `App-iOS/`: the iPhone and
  iPad target, Shortcuts, assets, privacy manifest. `App-Widgets/`: the widget extension (the remote's Live Activity
  and Control Center control).
- `Packages/KinofinKit/`: almost all code, one Swift package with these targets:
  - `KinofinKit`: networking and storage. The Jellyfin client, Seerr and Trakt clients, merging several servers'
    libraries (`LibraryMerger`), playback decisions, downloads, Keychain storage (`CredentialStore`,
    `AccountStore`), preferences. Never import SwiftUI here.
  - `KinofinModels`: everything the Mac and iOS apps share above the network. One model per feature (`HomeModel`,
    `TitlePageModel`, `LibrarySearchModel`, `SeerrModel`, `TraktModel`, `SignedInAccounts`, `TitleStateLog`),
    presentation values, rules, wording, and the players' shared parts (`PlaybackSession`, `AVPlayerEngine`,
    `TextSubtitles`, `PlaybackReporter`). No SwiftUI import here either; this is where testable logic goes.
    `PlaybackSession` is the one timeline both players run on (the Mac's `PlayerModel`, the iPhone's
    `TouchPlayerModel`): change playback rules there, not in one platform's model.
  - `KinofinUI`: the Mac's views, and the Mac's own state around the shared models (`AppModel`, `LibraryModel`,
    `CommandBarModel`, `PlayerModel`; AppKit where needed). A feature's model or rule does not go here.
  - `KinofinTouch`: the iPhone and iPad views. Every file is wrapped in `#if os(iOS)` so `swift test` on the Mac
    still builds the package. Keep that wrapper on new files and never take it off an existing one.
  - `KinofinMPV`: the libmpv engine (through MPVKit), plus `cacert.pem` for mpv on iOS.
  - `KinofinWidgetsKit`: what the app and the widget extension share (remote Live Activity, intents).
  - `KinofinTestSupport`: fakes and fixtures for tests (`FakeTransport`, `FakeKeychain`, `FakeSocket`,
    `TraktTestServer`, `testDefaults` in place of `UserDefaults(suiteName:)`, `Fixtures/`). Not a product; the app
    never links it.
- `android/`: the TV app: Kotlin, Compose's foundation (no Material, no TV library) and Media3. What needs no Android
  is in `Rules.kt` and tested in `RulesTest`. What plays, what is reported and when Up Next comes follow
  `PlaybackSession`, `PlayerPolicy` and `PlaybackReporter`: change a rule there and look here too. Everything has to
  work with a remote's arrows, Select and Back, and nothing may lose the focus.
- `web/`: the website (kinofin.com), a Next.js app that deploys from `main`. It has its own rules: read
  `web/AGENTS.md` and `web/DESIGN.md` before touching it. The Releases page is built from `CHANGELOG.md`.
- `.github/workflows/`: `ci.yml` (the tests and both builds) and `web.yml` (the site's `node --test lib/*.test.ts`
  and `npm run build`), both on every pull request; `servers.yml` (the client against real Jellyfin versions, through
  `scripts/live-server.sh`); `release-pr.yml` and `release.yml` (see Releases). For a pull request with nothing but
  docs, `web/`, `android/`, `scripts/` or other workflows, `ci.yml` only runs `check-facts.sh`.
- `docs/roadmap.md`: what is planned and what Kinofin won't do.
- `Icon/`: the Icon Composer document and its `README.txt`.
- `scripts/`: `make-signing-cert.sh` (used by `make cert`), `check-facts.sh` (run by `make test`), `worktree.sh`
  (`make worktree`), `unshipped-version.sh` and `release-pr.py` (the release workflows), `public-beta.py`,
  `live-server.sh` (the tests against a real Jellyfin, through `login-proxy.py` too).

## Build and test

Requires Xcode 27 and XcodeGen.

```sh
make build                     # Mac, Debug, as Kinofin Dev. Quick check after a change.
make run                       # Mac, Release, as Kinofin Dev, then opens it. ARGS=... passes launch arguments.
make build-ios-sim             # iOS, simulator, unsigned. Compiles KinofinTouch for real.
make check-ios                 # after an edit: does KinofinTouch compile? Only what changed, no app; prints the errors.
make build-ios                 # iOS device build; needs DEVELOPMENT_TEAM in local.mk
make build-ios IOS_CONFIG=Release   # optimised device build, to judge speed and feel
make test                      # scripts/check-facts.sh (docs and site say what the code says), then swift test
make lint                      # swift format lint on lines that differ from main (.swift-format: 4 spaces, 120 columns)
make format                    # swift format --in-place
make worktree NAME=<name>      # a second checkout, ../kinofin-wt/<name>, that has its packages already
make build-tv                  # the TV app's APK, optimised, as Kinofin Dev
make test-tv                   # its tests
make install-tv TV=<address>   # builds, installs and opens it on a TV with ADB debugging on
```

- `make test` runs on the Mac, where KinofinTouch compiles to nothing. A change to iOS code needs
  `make build-ios-sim` too; tests passing says nothing about it. While you work, `make check-ios` says sooner whether
  KinofinTouch and what it uses compile (not App-iOS, App-Widgets, KinofinMPV or the optimiser).
- CI also runs `make build-ios-sim IOS_CONFIG=Release`: the gallery code is DEBUG only, so what uses it can build in
  Debug and fail in Release.
- CI skips `KinofinUITests` (snapshots and window tests need a Mac desktop session), so a change to the Mac's views
  or `PlayerModel` is only tested when you run `make test` yourself.
- To run one suite:
  `swift test --package-path Packages/KinofinKit --test-product <folder in Tests/> --filter <SuiteOrTestName>`.
  It ends with 0 even when no test there has that name: look for `Test run with`.
- Without the self-signed identity (`make cert`), pass `SIGN_IDENTITY=-` to Mac targets for ad-hoc signing.
- Mac snapshot tests in `KinofinUITests` write PNGs to `$KINOFIN_SNAPSHOT_DIR`, else `$TMPDIR/kinofin-snapshots`.
- What you build on the Mac is Kinofin Dev (`com.kinofin.Kinofin.debug`): its own sign-ins, settings and downloads, no
  updates, and `kinofin.debug://` for links. `make run` quits only that one. Only `release-mac` and
  `release-mac-signed` make the released app. Never open or quit that one, or touch its data. What the app stores by a
  fixed name goes through `KinofinInfo.bundleIdentifier` or `ApplicationData.directory`, so it stays apart.
- `make frametest` scrolls 1,000 synthetic movies and prints a frame report (Mac, Release).
- For a second checkout use `make worktree`. After `git worktree add`, SwiftPM and Xcode each unpack 1.8 GB of video
  libraries before their first build.

## Local secrets

`local.mk` is git-ignored and read by the Makefile. It holds `SIGN_IDENTITY`, `DEVELOPMENT_TEAM`, `TRAKT_CLIENT_ID`,
`TRAKT_REDIRECT_URI` and `PHONE` (a device UDID for `make install-phone`). Never commit it, print its values or copy
them into code, `project.yml` or docs. A build without `TRAKT_CLIENT_ID` works and says Trakt isn't configured.

## Conventions

These are visible throughout the code; follow them.

- Comments explain why, not what: the reason a value is what it is, the bug a line prevents, what was measured.
  Keep them when you edit nearby code.
- Owner decisions are written as dated comments, for example `(owner, 2026-12-13)` or
  `(the owner, 2026-12-11: ...)`. Don't undo or "simplify away" anything marked that way. If a task seems to
  require it, stop and ask. Some build comments carry dates for the same reason (Makefile, `project.yml`).
- Apple's Human Interface Guidelines come first. Comments cite the section they follow (`HIG popovers`,
  `HIG pull-down buttons`, `HIG: 44 pt`). Use the native SwiftUI component (menus, sheets, `ShareLink`, `Form`,
  pickers, the system tab bar and search) before building a custom one, and let system transitions stay the
  system's. Liquid Glass belongs to controls and chrome, not the content layer (`ButtonRoles.swift`).
- On iOS, haptics go through the helpers in `KinofinTouch/TouchHaptics.swift` (`touchHaptic`, `holdHaptic`), which
  wrap `.sensoryFeedback`: one per action the finger took, nothing for something that happened by itself.
  Animations use Kinofin's ease-out (`MotionTiming`, the Mac's `Motion`, the iPhone's `TouchMotion`). The rules are
  at the top of `KinofinUI/Motion.swift`, and `MotionAuditTests` enforces them.
- Logic goes in `KinofinModels` (or `KinofinKit` for networking and storage) with tests in `KinofinModelsTests` or
  `KinofinKitTests`; views stay thin. The tests use Swift Testing (`@Suite`, `@Test`, `#expect`) and the fakes in
  `KinofinTestSupport`, never the network. One that counts seconds runs off the main actor: there the whole suite waits
  in one line.
- Mac and iOS share rules on purpose (`MacParityTests`). When you change a rule one platform uses, check the other.
- Wording in the UI is tested in places (`GuidelinesWordingTests`, `EmptyStateWords`, `DestructiveWords`). Run the
  tests after changing user-facing text.
- `// ponytail:` comments mark a deliberate shortcut and say what would replace it.

## Galleries and screen captures

DEBUG iOS builds render a fixed screen with sample data when launched with `-gallery <name>`:
`App-iOS/KinofinApp.swift` checks `TouchGallery(arguments:)` before showing the real app. The names are listed in
`TouchGallery.swift` and in each `*GalleryView`'s `names` (Home, Title page, Library, Search, Requests, Player,
Downloads, Explore, Settings, first run, iPad, buttons, remote states such as `now-playing` or `device-sheet`). Use a
gallery screen for screenshots and visual checks; add a name there when you build a new screen or state.

On the Mac, `-KinofinLibrary synthetic:<count>` loads invented movies with no network or Keychain, and
`-KinofinScrollTest YES` runs the scroll benchmark (`KinofinUI/LaunchOptions.swift`).

Snapshot rendering (`cacheDisplay`) drops layer compositing filters, so glass and vibrancy come out wrong in
snapshots (`SnapshotSupport.swift` patches the worst of it). Judge Liquid Glass in a capture of the running app.

## Things not to do

- Don't switch MPVKit to the `MPVKit-GPL` product or loosen its `exact:` pin. `MPVEngineTests.buildIsLGPL` guards
  the first; `docs/licensing.md` has the update steps.
- Don't add analytics, tracking, crash-reporting or advertising SDKs, or any network call to a service the person
  didn't sign in to. The one exception is the Mac's update check, which Sparkle makes only after the person agrees.
  The privacy manifests (`PrivacyInfo.xcprivacy`) declare no tracking and no collected data.
- Don't store tokens, passwords or API keys anywhere but the Keychain through `CredentialStore`/`AccountStore`, and
  don't log them. Diagnostics (`DiagnosticsReport`) scrub server names, addresses and tokens; keep it that way.
- Don't change the bundle identifiers (`com.kinofin.*`, registered with Apple) or the `kinofin://` URL scheme:
  both are fixed once the app ships. Kinofin Dev's come from `KINOFIN_ID_SUFFIX` in `project.yml`. Never pass
  `PRODUCT_BUNDLE_IDENTIFIER` to xcodebuild: it would reach every target.
- Don't commit `build/` or `dist/`.
- Don't add third-party dependencies without asking. There are two: MPVKit, and Sparkle (owner, 2026-12-22), which only
  the Mac app target links. Keep Sparkle out of the package, which the iPhone and iPad app shares. The TV app uses only
  Google's and JetBrains' own libraries (`android/build.gradle.kts`).

## Pull requests

Run `make test`, and `make build` or `make build-ios-sim` for the platform you touched. Keep a PR to one
change, include gallery screenshots for UI changes, and say which owner decisions it touches.

The title and the end of the description feed the release notes, so both have a fixed form (CONTRIBUTING.md, "Title
and release notes"):

- Title: `Area: what changed`, where Area is Playback, Library, Downloads, Integrations, Servers or General.
- Description ends with `Release Notes:` and one line per change people will notice, starting with Added, Improved
  or Fixed. Write `- N/A` when nobody will notice.
- Don't edit `CHANGELOG.md`; the bot writes it from those lines. Pull requests are squash-merged.

## Releases

`main` holds the next release. After every merge, `release-pr.yml` rewrites one pull request named `Kinofin x.y.z`
(branch `release`) with the version and notes; don't edit or merge it. When the maintainer merges it, `release.yml`
tags the version, publishes the signed and notarized Mac disk image and the unsigned IPA on GitHub, and uploads the iPhone
and iPad app to TestFlight. It also publishes `appcast.xml`, where the Mac app finds its updates. The signing
certificate, the App Store Connect key and the key that signs updates are secrets in the `release`
environment; no build or test needs them. The maintainer's steps are in `docs/releasing.md`.
