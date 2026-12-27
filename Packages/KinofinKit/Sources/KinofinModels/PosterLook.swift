/// How large the iPhone's and iPad's posters are and how they sit, by Settings › Appearance: one set of rules for
/// Library's grids, the rows on Home and the page's own preview.
public enum PosterLook {
    /// A row's poster against the size Home had before Poster Size reached it (owner, 2026-12-19), which is Medium's.
    /// At Large and the largest text it is 255 pt wide: still one whole poster on the narrowest iPhone.
    public static func rowScale(_ size: Double) -> Double {
        switch SettingsChoices.phoneColumns(size) {
        case 4: 0.8
        case 3: 1
        default: 1.25
        }
    }

    /// Between a grid's rows. With titles it is wider than the columns' gap, so a caption sits with its own poster, not
    /// the next; without them it is the columns' gap.
    public static func rowSpacing(titles: Bool) -> Double { titles ? 20 : 8 }

    /// How much black covers a watched picture, under its checkmark (owner, 2026-12-19: the checkmark stays and the
    /// poster dims lightly, for everyone, with no setting). Black rather than see-through, so it comes out the same on
    /// a page, a sheet and a list row.
    /// Episode stills keep the checkmark alone: most of a season is often watched, and its pictures tell episodes apart.
    /// A poster whose server is away is already faded to half; both at once would leave a quarter of it.
    public static func watchedDim(still: Bool = false, unavailable: Bool = false) -> Double {
        still || unavailable ? 0 : 0.45
    }

    /// The preview's columns in a card `width` wide. Over 450 pt, which no upright iPhone's card reaches, Large's
    /// posters are as near their size in the iPad's Library as whole columns allow, and each smaller size has one column
    /// more: the Library's own count can be the same for two sizes in a card this much narrower. Else the phone's, as a
    /// narrow iPad window has.
    public static func previewColumns(_ size: Double, width: Double) -> Int {
        let phone = SettingsChoices.phoneColumns(size)
        guard width > 450 else { return phone }
        let largest = SettingsChoices.posterSizes.upperBound
        return Int(((width + 8) / (largest + 8)).rounded()) + phone - SettingsChoices.phoneColumns(largest)
    }
}
