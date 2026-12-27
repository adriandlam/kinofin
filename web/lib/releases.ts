type Entry = { text: string; credits: string[] };
type Group = { title: string; entries: Entry[] };
type Release = {
  version: string;
  id: string;
  date: string | null;
  summary: string;
  groups: Group[];
};

/**
 * The release that `file`, an address under GitHub's releases/latest, gives right now, or nothing while there is none.
 * The site goes out as soon as a release is merged, and the apps are built only then, which takes up to 90 minutes.
 */
export async function published(releases: Release[], file: string): Promise<Release | undefined> {
  const newest = releases.find(release => release.date);
  if (!newest) return;
  // GitHub answers with the address of the release's own file, or with 404. The host asks again every five minutes, in
  // the background, so no visitor waits for it and none of them is seen by GitHub.
  const answer = await fetch(file, {
    method: "HEAD", redirect: "manual", signal: AbortSignal.timeout(5000), next: { revalidate: 300 },
  }).catch(() => undefined);
  if (answer?.status === 404) return;
  const version = /\/download\/v([^/]+)\//.exec(answer?.headers.get("location") ?? "")?.[1];
  // No answer, or one that names no version, never takes the button away.
  return releases.find(release => release.version === version) ?? newest;
}

export function parseReleases(markdown: string): Release[] {
  const releases: Release[] = [];
  let release: Release | undefined;
  let group: Group | undefined;

  for (const raw of markdown.split("\n")) {
    const line = raw.trim();
    if (!line) continue;

    if (line.startsWith("## ")) {
      // An invalid heading must never attach its changes to the previous release.
      release = group = undefined;
      const heading = /^## (Unreleased|\d+\.\d+\.\d+ - \d{4}-\d{2}-\d{2})$/.exec(line);
      if (!heading) continue;
      const [version, date] = heading[1].split(" - ");
      if (date && (!Number.isFinite(Date.parse(date)) || !new Date(date).toISOString().startsWith(date))) continue;
      const id = version.toLowerCase().replaceAll(".", "-");
      release = { version, id, date: date ?? null, summary: "", groups: [] };
      releases.push(release);
    } else if (!release) {
      continue;
    } else if (line.startsWith("### ")) {
      group = { title: line.slice(4), entries: [] };
      release.groups.push(group);
    } else if (group && line.startsWith("- ")) {
      const text = line.slice(2);
      const suffix = / \(([^()]+)\)$/.exec(text);
      const credits = suffix?.[1].split(/,\s*|\s+(?:and\s+)?/).filter(token => token !== "thanks");
      if (suffix && credits?.length && credits.every(token => /^(#\d+|@[\w-]+)$/.test(token))) {
        group.entries.push({ text: text.slice(0, suffix.index), credits });
      } else {
        group.entries.push({ text, credits: [] });
      }
    } else if (!group && !/^[#-]/.test(line)) {
      release.summary = (release.summary + " " + line).trim();
    }
  }

  return releases.sort((a, b) => (b.date ?? "Unreleased").localeCompare(a.date ?? "Unreleased"));
}
