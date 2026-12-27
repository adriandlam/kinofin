# Licensing

Kinofin is licensed under [GPL-3.0-or-later](../LICENSE).

    Copyright (C) 2026 the Kinofin contributors

    This program is free software: you can redistribute it and/or modify it under the terms of the GNU General Public
    License as published by the Free Software Foundation, either version 3 of the License, or (at your option) any
    later version.

    This program is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY; without even the implied
    warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for more
    details.

    You should have received a copy of the GNU General Public License along with this program. If not, see
    <https://www.gnu.org/licenses/>.

The app links MPVKit's LGPL product (`MPVKit`, never `MPVKit-GPL`) statically. That brings in mpv (LGPL-2.1+, built
with `-Dgpl=false`), FFmpeg (LGPL-3.0, `--enable-version3`), libplacebo (LGPL-2.1+), libass (ISC), MoltenVK and
shaderc (Apache-2.0), gnutls, nettle and GMP (LGPL), and MPVKit itself (LGPL-3.0). All of them can be combined with
GPL-3.0 code. The app lists every library in the build with its licence: Settings › About Kinofin › Acknowledgements
on iPhone and iPad, Help › Acknowledgements on the Mac. Both read `Acknowledgements.swift` in `KinofinModels`.

The Mac app also carries [Sparkle](https://sparkle-project.org), which updates it. It is under the MIT licence and holds
code under BSD-2-Clause and Zlib, all of which can be combined with GPL-3.0 code. Its licence file has every text.

The TV app is built from AndroidX (Compose, Activity, Media3), Guava, JSpecify, Kotlin and kotlinx.serialization, all
under Apache-2.0, which can be combined with GPL-3.0 code. It has no Acknowledgements page yet and needs one before its
first release.

## The MPVKit pin

`Packages/KinofinKit/Package.swift` pins MPVKit with `exact: "1.1.1"`, revision `a92e5605` in the committed
`Package.resolved`. SwiftPM checks every xcframework it downloads against the SHA-256 in MPVKit's manifest, so a
changed binary fails the build. To update it, change `exact:`, run
`swift package update --package-path Packages/KinofinKit`, commit `Package.resolved` and run `make test`. The test
`MPVEngineTests.buildIsLGPL` fails if the build ever picks up the GPL product.

## The Sparkle pin

`project.yml` pins Sparkle with `exactVersion`. SwiftPM checks what it downloads against the SHA-256 in Sparkle's own
manifest, and the release signs its update feed with the tool from the same download. To update it, change the version
there and in the licence link in `Acknowledgements.swift`, read Sparkle's release notes for changes to signing, and try
an update from the released version. Dependabot doesn't look at `project.yml`.

## Export compliance

The iPhone and iPad app sets `ITSAppUsesNonExemptEncryption` to `false`. Its only encryption is TLS: the system's, and
gnutls inside the mpv build, both standard algorithms. For that, App Store Connect asks for one document, a French
encryption declaration, and only when the app is distributed on the App Store in France. Until that declaration is
filed, France stays off the app's availability list. If the app ever adds other encryption, or goes on sale in France,
this setting and the answers in App Store Connect have to be looked at again.

## Images

The film artwork in `web/assets` (posters and stills in the screenshots and on the site) comes from
Blender's open films and the Caminandes shorts, under Creative Commons Attribution and
Attribution-ShareAlike licences. It is not covered by the GPL. The site's
[credits page](https://kinofin.com/credits) (`web/app/credits/page.tsx`) lists each source and its licence, and
who made it where that isn't Blender Studio / Blender Foundation.

## Acknowledgements

- [mpv](https://mpv.io) and [FFmpeg](https://ffmpeg.org), through [MPVKit](https://github.com/mpvkit/MPVKit).
- [libplacebo](https://code.videolan.org/videolan/libplacebo), [libass](https://github.com/libass/libass),
  [MoltenVK](https://github.com/KhronosGroup/MoltenVK) and the other libraries MPVKit builds in.
- [Sparkle](https://sparkle-project.org), which updates the Mac app.
- [Jellyfin](https://jellyfin.org), [Seerr](https://seerr.dev) and [Trakt](https://trakt.tv), whose APIs Kinofin uses.
- [Mozilla's CA certificate bundle as published by curl](https://curl.se/docs/caextract.html) (MPL-2.0), used by mpv on iOS.
- The website's font is Instrument Sans, under the SIL Open Font License 1.1 (`web/app/fonts/OFL.txt`).
- The TV app's font is [Inter](https://rsms.me/inter/), under the same licence
  (`android/src/main/assets/Inter-LICENSE.txt`), and its icons are Google's
  [Material Symbols](https://github.com/google/material-design-icons), under Apache-2.0.
- Parts of the build setup and the files that name Loupe at the top come from the maintainer's own earlier app of that
  name, which isn't public. They are licensed here under GPL-3.0-or-later, like the rest.
