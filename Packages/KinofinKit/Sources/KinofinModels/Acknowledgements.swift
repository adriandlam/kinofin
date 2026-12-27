import Foundation

/// A library built into the app, the licence it comes under and where that licence's text is.
public struct Acknowledgement: Equatable, Sendable {
    public let name: String
    public let license: String
    public let url: URL

    init(_ name: String, _ license: String, _ url: String) {
        self.name = name
        self.license = license
        self.url = URL(string: url)!
    }
}

/// The third-party notices the iPhone, the iPad and the Mac show: one list, because all three link the same build of the
/// player. The Mac adds Sparkle, which only it has.
public enum Acknowledgements {
    /// First in the list: Kinofin's own licence, and where its source is.
    public static let kinofin = Acknowledgement("Kinofin", "GPL-3.0-or-later", "https://github.com/adriandlam/kinofin")
    /// TMDB's own sentence (themoviedb.org/api-terms-of-use, 2026-12-24), for the titles and posters that come through
    /// Seerr. Trakt's stands where people connect it (`TraktRules.notice`).
    public static let tmdb =
        "This application uses TMDB and the TMDB APIs but is not endorsed, certified, or otherwise approved by TMDB."

    // MPVKit's LGPL product, including libraries compiled into its binary dependencies. A link names the tag or the
    // commit MPVKit's build scripts use, so the text behind it is the one that build came under. Three can't:
    // libunistring is the copy inside GnuTLS, the Rust standard library is whichever nightly built libdovi, and uavs3d
    // is built from its master branch. The CA certificates' page has no versions.
    static let player: [Acknowledgement] = [
        .init(
            "addr2line", "MIT",
            "https://github.com/gimli-rs/addr2line/blob/f02db009deb9b441818afa49cb1b17453c1e4243/LICENSE-MIT"),
        .init(
            "anyhow", "MIT",
            "https://github.com/dtolnay/anyhow/blob/709fe86f04878a62a29b9279f5bb96422f8bca28/LICENSE-MIT"),
        .init(
            "bitstream-io", "MIT",
            "https://github.com/tuffy/bitstream-io/blob/6f01d9467a69b3538c2719c8fa812044873a6d18/LICENSE-MIT"),
        .init("bitvec", "MIT", "https://docs.rs/crate/bitvec/1.0.1/source/LICENSE.txt"),
        .init(
            "crc", "MIT", "https://github.com/mrhooray/crc-rs/blob/77da9d4e77b55274b47aebb680c78131124dded3/LICENSE-MIT"
        ),
        .init("dav1d", "BSD-2-Clause", "https://code.videolan.org/videolan/dav1d/-/blob/1.5.3/COPYING"),
        .init("FFmpeg", "LGPL-3.0-or-later", "https://github.com/FFmpeg/FFmpeg/blob/n9.1/COPYING.LGPLv3"),
        .init(
            "FreeType", "FreeType Project License (FTL)",
            "https://github.com/freetype/freetype/blob/VER-2-14-3/docs/FTL.TXT"),
        .init("FriBidi", "LGPL-2.1-or-later", "https://github.com/fribidi/fribidi/blob/v1.0.16/COPYING"),
        .init(
            "gimli", "MIT",
            "https://github.com/gimli-rs/gimli/blob/8bc8e622fcb9be20fc9f03c96bc6335d936b869d/LICENSE-MIT"),
        .init(
            "glslang", "BSD-3-Clause, BSD-2-Clause, MIT, Apache-2.0 and additional terms",
            "https://github.com/KhronosGroup/glslang/blob/7a47e2531cb334982b2a2dd8513dca0a3de4373d/LICENSE.txt"),
        .init("GMP", "LGPL-3.0-or-later", "https://github.com/alisw/GMP/blob/v6.2.1/COPYING.LESSERv3"),
        .init("GnuTLS", "LGPL-2.1-or-later", "https://github.com/gnutls/gnutls/blob/3.8.11/COPYING.LESSERv2"),
        .init("HarfBuzz", "Old MIT (MIT-Modern-Variant)", "https://github.com/harfbuzz/harfbuzz/blob/14.2.0/COPYING"),
        .init("libass", "ISC", "https://github.com/libass/libass/blob/0.17.5/COPYING"),
        .init("libbluray", "LGPL-2.1-or-later", "https://code.videolan.org/videolan/libbluray/-/blob/1.4.0/COPYING"),
        .init("libdovi", "MIT", "https://github.com/quietvoid/dovi_tool/blob/libdovi-3.3.2/LICENSE"),
        .init("libplacebo", "LGPL-2.1-or-later", "https://github.com/haasn/libplacebo/blob/v7.387.0/LICENSE"),
        .init("libtasn1", "LGPL-2.1-or-later", "https://gitlab.com/gnutls/libtasn1/-/blob/v4.20.0/COPYING.LESSERv2"),
        .init("libunibreak", "Zlib", "https://github.com/adah1972/libunibreak/blob/libunibreak_6_1/LICENCE"),
        .init(
            "libunistring", "LGPL-3.0-or-later",
            "https://github.com/gnu-mirror-unofficial/libunistring/blob/master/COPYING.LIB"),
        .init("Little CMS", "MIT", "https://github.com/mm2/Little-CMS/blob/lcms2.17/LICENSE"),
        .init("MoltenVK", "Apache-2.0", "https://github.com/KhronosGroup/MoltenVK/blob/v1.4.2/LICENSE"),
        .init("Mozilla CA certificates", "MPL-2.0", "https://curl.se/docs/caextract.html"),
        .init("mpv (libmpv)", "LGPL-2.1-or-later", "https://github.com/mpv-player/mpv/blob/v0.42.0/LICENSE.LGPL"),
        .init("MPVKit", "LGPL-3.0-only", "https://github.com/mpvkit/MPVKit/blob/1.1.1/LICENSE"),
        .init(
            "Nettle (Nettle and Hogweed)", "LGPL-3.0-or-later",
            "https://git.lysator.liu.se/nettle/nettle/-/blob/nettle_3.10_release_20240616/COPYING.LESSERv3"),
        .init(
            "object", "MIT",
            "https://github.com/gimli-rs/object/blob/916c47b90e5c0bea139ca4bdfc53811f7d2c3383/LICENSE-MIT"),
        .init("OpenSSL", "Apache-2.0", "https://github.com/openssl/openssl/blob/openssl-3.3.5/LICENSE.txt"),
        .init("Rust standard library", "MIT", "https://github.com/rust-lang/rust/blob/master/LICENSE-MIT"),
        .init(
            "rustc-demangle", "MIT",
            "https://github.com/rust-lang/rustc-demangle/blob/c5688cfec32d2bd00701836f12beb3560ee015b8/LICENSE-MIT"),
        .init("shaderc", "Apache-2.0", "https://github.com/google/shaderc/blob/v2025.5/LICENSE"),
        .init(
            "SPIRV-Cross", "Apache-2.0",
            "https://github.com/KhronosGroup/SPIRV-Cross/blob/6c09849fe88c48eaed08413aa022aaa136a3a057/LICENSE"),
        .init(
            "SPIRV-Tools", "Apache-2.0",
            "https://github.com/KhronosGroup/SPIRV-Tools/blob/262bdab48146c937467f826699a40da0fdfc0f1a/LICENSE"),
        .init(
            "tinyvec", "MIT",
            "https://github.com/Lokathor/tinyvec/blob/f83214e657df4fea93be654859fcfe85687a1232/LICENSE-MIT.md"),
        .init("uavs3d", "BSD-3-Clause", "https://github.com/uavs3/uavs3d/blob/master/COPYING"),
        .init(
            "uchardet", "MPL-1.1 or GPL-2.0-or-later or LGPL-2.1-or-later",
            "https://gitlab.freedesktop.org/uchardet/uchardet/-/blob/v0.0.8/COPYING"),
    ]

    #if os(macOS)
        /// Its licence file carries the texts of what it bundles too: bsdiff, sais-lite, Ed25519 and SUSignatureVerifier.
        static let sparkle = Acknowledgement(
            "Sparkle", "MIT, BSD-2-Clause and Zlib", "https://github.com/sparkle-project/Sparkle/blob/2.11.0/LICENSE")
        public static let all = (player + [sparkle]).sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    #else
        public static let all = player
    #endif
}
