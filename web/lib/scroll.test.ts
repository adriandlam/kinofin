import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import { compile } from "tailwindcss";
import { type Box, MOVIES, onShelf, playFrame, type Room, shelfFrame, WAIT } from "./scroll.ts";

type Four = [number, number, number, number];
/** Real windows: their size, how far the scene scrolls, then Home, the iPhone, the words, the controls and the Mac in them. */
const windows: [string, number, number, number, Four, Four, Four, Four, Four][] = [
  ["1920 by 1080", 1920, 1080, 1880, [360, 496, 1121, 649], [1296, 541, 264, 574], [360, 760, 1200, 131], [360, 915, 1200, 129], [360, 354, 1008, 584]],
  ["1440 by 900", 1440, 900, 1880, [120, 449, 1121, 649], [1056, 494, 264, 574], [120, 585, 1200, 131], [120, 740, 1200, 129], [120, 260, 1008, 584]],
  ["1440 by 789", 1440, 789, 1880, [120, 418, 1121, 649], [1056, 463, 264, 574], [120, 478, 1200, 131], [120, 633, 1200, 129], [120, 254, 827, 479]],
  ["1280 by 720", 1280, 720, 1880, [64, 399, 1076, 623], [963, 443, 253, 551], [64, 417, 1152, 131], [64, 572, 1152, 123], [64, 254, 708, 410]],
  ["1024 by 768", 1024, 768, 1880, [51, 409, 861, 498], [770, 444, 203, 441], [51, 497, 922, 122], [51, 643, 922, 99], [51, 298, 715, 414]],
  ["an iPad, 820 by 1180", 820, 1180, 2020, [41, 575, 738, 509], [0, 0, 0, 0], [41, 878, 738, 141], [41, 1043, 738, 101], [41, 535, 607, 352]],
  ["an iPad, 1180 by 820", 1180, 820, 2020, [59, 557, 1062, 732], [0, 0, 0, 0], [59, 494, 1062, 128], [59, 646, 1062, 146], [59, 298, 805, 466]],
  ["an iPhone, 390 by 844", 390, 844, 1240, [20, 495, 350, 761], [0, 0, 0, 0], [20, 487, 350, 181], [20, 692, 350, 123], [0, 0, 0, 0]],
  ["an iPhone, 390 by 664", 390, 664, 1240, [20, 472, 350, 761], [0, 0, 0, 0], [20, 313, 350, 181], [20, 518, 350, 123], [0, 0, 0, 0]],
  ["an iPhone, 320 by 568", 320, 568, 1240, [20, 541, 280, 609], [0, 0, 0, 0], [20, 220, 280, 205], [20, 449, 280, 99], [0, 0, 0, 0]],
];
const rect = ([x, y, w, h]: Four) => ({ x, y, w, h });

for (const [name, vw, vh, travel, home, phone, words, strip, mac] of windows) {
  const box: Box = { vw, vh, travel, home: rect(home), phone: rect(phone), words: rect(words), strip: rect(strip), mac: rect(mac) };
  /** One frame for every pixel of scrolling, with the part of the window its film is seen in. */
  const frames = Array.from({ length: travel + 1 }, (_, scrolled) => {
    const frame = playFrame(box, scrolled / travel);
    const [top, right, bottom, left] = frame.clip.slice(6).split("px").map(Number);
    return { scrolled, ...frame, view: { top, left, right: vw - right, bottom: vh - bottom } };
  });
  const last = frames.at(-1)!;
  const held = mac[2] > 0;

  test(`${name}: the film always reaches the sides and the top of what it is seen in`, () => {
    for (const { scrolled, view, x, y, width, scale } of frames) assert.ok(x <= view.left + 1 && y <= view.top + 1 && x + width * scale >= view.right - 1, `uncovered at ${scrolled}`);
  });

  test(`${name}: every held word can be read for 500 pixels of scrolling`, () => {
    assert.ok(frames.filter(f => f.title >= 0.5).length + (held ? 0 : words[1] - 68) >= 500, "the film's words");
    if (held) {
      // The film uncovers the remote's words on its way down to the Mac, 36px under them. They leave under the menu, 68px high.
      const top = vh / 2 - Math.min(vh - 148, 760, vw * 0.68) / 2 + 18;
      const read = frames.filter(f => f.remote && f.view.top >= mac[1] - 36).length;
      assert.ok(read + top - 68 >= 500, `the remote's words: ${read}`);
    }
  });

  test(`${name}: Home goes dark before the film opens over it, and before the player's controls come`, () => {
    const start = frames.find(f => f.film === 1)!;
    for (const { scrolled, home, film, strip, view } of frames) {
      if (film === 1 && home > 0.5) assert.deepEqual(view, start.view, `the film moves at ${scrolled}`);
      if (strip) assert.equal(home, 0, `controls over Home at ${scrolled}`);
    }
  });

  if (phone[2]) test(`${name}: the iPhone is out of the way before the film gets to it`, () => {
    for (const { scrolled, film, remote, lift, down, view } of frames) if (film && !remote) assert.ok(phone[1] + lift + down > Math.min(vh, view.bottom), `at ${scrolled}`);
  });

  if (held) test(`${name}: the iPhone comes back once the whole Mac has been seen, and stands beside it at the end`, () => {
    const [landed, coming] = [frames.find(f => f.remote && f.film === 0)!, frames.find(f => f.up < vh)!];
    assert.ok(coming.scrolled > landed.scrolled);
    assert.deepEqual([last.up, last.film, last.home, last.intro, last.title], [0, 0, 0, 0, 0]);
  });
}

/** The iPad in real windows: the room under its top, its width and the text's. The last one has its text at 200%. */
const rooms: Room[] = [[720, 1200, 1200], [621, 1200, 1200], [527, 1200, 1200], [530, 1062, 1062], [600, 738, 738], [450, 531, 350], [240, 425, 280], [610, 1180, 1728, 56]]
  .map(([height, w, page, name = 28]) => ({ height, w, page, name }));

test("the iPad's upper half only opens once your shelf has passed it, and before the friend's has landed", () => {
  // The lower edge of "12 Items", under "Movies" in the capture.
  const heading = 245;
  for (const room of rooms) for (let at = 0; at <= 1; at += 0.001) {
    const { above, landed } = shelfFrame(at);
    const shelf = MOVIES.top + (onShelf(room, 0, 0).y / room.w) * MOVIES.w * (1 - landed[0]);
    assert.ok(!above || shelf > heading, `at ${at.toFixed(3)}, ${room.w} wide with ${room.height} of room: ${shelf}`);
    assert.ok(landed[1] < 1 || above === 1, `the friend's shelf waits for the iPad at ${at.toFixed(3)}`);
  }
});

test("the shelves start inside the page and the pairs stand in one column where there is room for six", () => {
  for (const room of rooms) {
    const { height, w, page, name } = room, pw = (MOVIES.poster[0] * w) / MOVIES.w;
    for (const [shelf, films] of [[0, [0, 1, 2, 3]], [1, [2, 3, 4, 5]]] as const) for (const film of films) {
      const at = onShelf(room, shelf, film);
      assert.ok(at.left >= -0.5 && at.left + pw * at.scale <= page + 0.5 && at.top >= -0.5, `film ${film} on shelf ${shelf} at ${w}`);
      assert.ok(at.top + name + (MOVIES.poster[1] / MOVIES.w) * w * at.scale <= height + 0.5, `film ${film} is cut off at ${w}`);
    }
    if (w <= page) for (const film of [2, 3]) assert.equal(onShelf(room, 0, film).left, onShelf(room, 1, film).left);
  }
});

test("the page opens flat until its script is there, and after a reload or Back as it was left", async () => {
  const waits = (state: unknown) => {
    const dataset: Record<string, string> = {};
    new Function("history", "document", WAIT)({ state }, { documentElement: { dataset } });
    return "waiting" in dataset;
  };
  assert.deepEqual([null, { flat: true }, { flat: false }, { __NA: true }].map(waits), [true, true, false, false]);

  const css = readFileSync(new URL("../app/globals.css", import.meta.url), "utf8").replace('@import "tailwindcss"', "@tailwind utilities");
  const rules = (await compile(css)).build(["hold:sticky", "flat:relative"]);
  assert.match(rules, /:root:not\(\[data-waiting\]\)\) \.hold\\:sticky/, "a scene is held before its script is there");
  assert.match(rules, /^:where\(\[data-waiting\]\) \.flat\\:relative/m, "nothing is flat while the page waits");
});
