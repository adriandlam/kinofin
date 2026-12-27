import assert from "node:assert/strict";
import test from "node:test";
import { parseReleases, published } from "./releases.ts";

test("dated releases have stable anchors and appear newest first", () => {
  const releases = parseReleases(`# Changelog
## 1.0.0 - 2026-12-20
## 1.0.1 - 2026-12-22
A fix for
\`mpv\` playback.
### Fixes
- Resume playback. (#12, thanks @example)`);
  assert.deepEqual(releases.map(r => r.id), ["1-0-1", "1-0-0"]);
  assert.deepEqual(releases[0], {
    version: "1.0.1", id: "1-0-1", date: "2026-12-22", summary: "A fix for `mpv` playback.",
    groups: [{ title: "Fixes", entries: [{ text: "Resume playback.", credits: ["#12", "@example"] }] }],
  });
});

test("several pull requests and contributors keep their order", () => {
  const [release] = parseReleases("## Unreleased\n### Changes\n- Faster. (#1, #2, thanks @a-dev, @b)");
  assert.deepEqual(release.groups[0].entries[0].credits, ["#1", "#2", "@a-dev", "@b"]);
});

test("unreleased entries need neither a date nor credits", () => {
  const [release] = parseReleases("## Unreleased\r\n### Mac\r\n- Play a film (offline).");
  assert.equal(release.date, null);
  assert.deepEqual(release.groups[0].entries, [{ text: "Play a film (offline).", credits: [] }]);
});

test("malformed lines cannot create credits or leak entries across a bad heading", () => {
  const releases = parseReleases(`## Unreleased
### Changes
Missing bullet.
- Kept as text. (#oops, thanks @example)
## 1.0.0 - bad date
### Fixes
- Wrong release.
## 1.0.0 - 2026-02-30
### Changes
- Wrong release.`);
  assert.equal(releases.length, 1);
  assert.deepEqual(releases[0].groups, [{
    title: "Changes", entries: [{ text: "Kept as text. (#oops, thanks @example)", credits: [] }],
  }]);
});

test("the download page offers only a release that GitHub has", async t => {
  const releases = parseReleases("## 0.2.0 - 2027-01-10\n## 0.1.0 - 2027-01-03");
  let answer = async () => new Response(null, { status: 404 });
  const asked = t.mock.method(globalThis, "fetch", () => answer());
  const offered = async (list = releases) => (await published(list, "https://example.com/latest"))?.version;
  const latest = (tag: string) => async () => new Response(null, {
    status: 302, headers: { location: `https://example.com/releases/download/${tag}/Kinofin.dmg` },
  });

  assert.equal(await offered(), undefined);
  answer = latest("v0.1.0");
  assert.equal(await offered(), "0.1.0");
  answer = latest("v0.2.0");
  assert.equal(await offered(), "0.2.0");
  // GitHub being slow, down or busy takes no button away.
  answer = async () => { throw new Error("timed out"); };
  assert.equal(await offered(), "0.2.0");
  answer = async () => new Response(null, { status: 503 });
  assert.equal(await offered(), "0.2.0");

  // Before the first release there is nothing to ask about.
  asked.mock.resetCalls();
  assert.equal(await offered(parseReleases("## Unreleased")), undefined);
  assert.equal(asked.mock.callCount(), 0);
});
