import { parseReleases } from "./releases";

export const releases = parseReleases(process.env.CHANGELOG!);
/** The newest release, or the first one while nothing has shipped. */
export const VERSION = releases.find(release => release.date)?.version ?? "0.1.0";
