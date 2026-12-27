import SwiftUI

/// The design system's dark tokens that have no system colour. Text uses `.primary` and `.secondary`; fills use
/// these. 0.1.0 is dark only.
enum Palette {
    /// Behind shelves, grids and detail pages: near-black so the artwork carries the colour.
    static let window = Color(red: 0x0F / 255, green: 0x0F / 255, blue: 0x10 / 255)
    static let fill = Color.white.opacity(0.07)
    static let fillStrong = Color.white.opacity(0.12)
    /// A panel over a page: the command bar.
    static let raised = Color(red: 0x25 / 255, green: 0x25 / 255, blue: 0x27 / 255)
    static let separator = Color.white.opacity(0.1)
    static let onMedia = Color.white
    static let onMediaSecondary = Color.white.opacity(0.72)
    static let progressTrack = Color.white.opacity(0.3)
    static let progressFill = Color.white
    /// The one solid button per view: Play, Resume, Skip Intro.
    static let buttonPrimary = Color(red: 0xF5 / 255, green: 0xF5 / 255, blue: 0xF7 / 255)
    static let buttonPrimaryLabel = Color(red: 0x1D / 255, green: 0x1D / 255, blue: 0x1F / 255)
    static let favorite = Color(red: 1, green: 0x37 / 255, blue: 0x5F / 255)
    static let red = Color(red: 1, green: 0x42 / 255, blue: 0x45 / 255)
}
