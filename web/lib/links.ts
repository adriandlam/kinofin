// The public repository.
export const GITHUB = "https://github.com/adriandlam/kinofin";
/** The newest version's Mac app: release.yml gives the disk image the same name every time. Before the first release there is none. */
export const MAC = `${GITHUB}/releases/latest/download/Kinofin.dmg`;
/** TestFlight's public link for iPhone and iPad. Paste it here once it exists; until then the download page says SOON. */
export const TESTFLIGHT: string = "";
export const SOON = "Coming to TestFlight";

/** The app refuses servers older than this (`ServerVersion.floor`). */
export const JELLYFIN = "10.10";
