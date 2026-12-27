/**
 * The maths of the two held scenes, apart from the components so `scroll.test.ts` can check it, and every place measured in
 * a capture. To take a capture again, replace its file and measure its line here again; nothing else changes.
 */
export const clamp = (v: number, a = 0, b = 1) => Math.min(b, Math.max(a, v));
export const mix = (a: number, b: number, t: number) => a + (b - a) * t;
/** How far `v` is between two points of a scene, eased at both ends. */
export const between = (v: number, from: number, to: number) => {
  const t = clamp((v - from) / (to - from));
  return t * t * (3 - 2 * t);
};

/** The still of Charge. */
const STILL = { w: 3840, h: 1608 };

/**
 * Where a capture draws the film, in the capture's pixels: the part in view (x, y, width, height) with its four corners, and
 * the whole still behind it (x, y, width), which can run past that part.
 */
export const SHOTS = {
  mac: { w: 2832, view: [440, 0, 2392, 1070], corners: [0, 50, 0, 0], still: [358, 0, 2556] },
  pad: { w: 2420, view: [0, 0, 2420, 916], corners: [61, 61, 0, 0], still: [0, -48, 2420] },
  phone: { w: 1206, view: [0, 0, 1206, 1206], corners: [187, 187, 0, 0], still: [-837, 0, 2880] },
  player: { w: 2832, view: [0, 0, 2832, 1640], corners: [50, 50, 50, 50], still: [-542, 0, 3916] },
};
/** The Mac player's controls in its window, 20 pt from its sides and 10 pt from its bottom. */
export const STRIP = { x: 40, w: 2752, bottom: 20 };
/** The first row of Movies on the iPad: each poster's left edge, what the six share, and the screen's corners. */
export const MOVIES = { w: 2420, h: 1668, left: [40, 433, 825, 1218, 1611, 2003], top: 312, poster: [377, 565], screen: 61 };

/**
 * Runs as the page comes in, before it is painted: the page opens flat (globals.css) until the script can move its scenes. An
 * entry in the browser's history has a state once the script has been in it. After a reload or Back the page opens as it was
 * left there, held or flat, since the browser returns to a place in that one. If this can't run, the page is held as ever.
 */
export const WAIT = 'if(!history.state||history.state.flat)document.documentElement.dataset.waiting="script"';

type Rect = { x: number; y: number; w: number; h: number };
/**
 * The window, how far the first scene scrolls, and where the page lays out its parts while it is held. On a phone the remote
 * comes after the scene, so there is no Mac in it.
 */
export type Box = { vw: number; vh: number; travel: number; home: Rect; phone: Rect; words: Rect; strip: Rect; mac: Rect };

/** How a capture laid out at `at` shows the film: left, top, right, bottom, four corners, then the still's x, y and width. */
function film({ w, view, corners, still }: (typeof SHOTS)[keyof typeof SHOTS], at: Rect) {
  const k = at.w / w;
  const [left, top] = [at.x + view[0] * k, at.y + view[1] * k];
  return [left, top, left + view[2] * k, top + view[3] * k, ...corners.map(c => c * k), at.x + still[0] * k, at.y + still[1] * k, still[2] * k];
}

/** Every part of the first scene at one scroll position. */
export function playFrame({ vw, vh, travel, home, phone, words, strip, mac }: Box, progress: number) {
  const y = progress * travel;
  const rise = Math.max(1, home.y - Math.max(84, (vh - home.h) / 2));
  const lift = clamp(y, 0, rise);
  // Scrolled since Home came to rest, in pixels, so words stay long enough to read in a window of any height.
  const at = y - rise;
  const full = vh * 0.3;
  const away = full + 590;
  const landed = away + 280;

  // The film covers its picture in Home, Home goes dark, and only then the film opens: its edges never cut through a lit Home.
  const grown = between(at, full * 0.2, full);
  const back = mac.w ? between(at, away, landed) : 0;
  const gone = mac.w ? clamp((at - landed) / 40) : 0;

  // The film first fills the window. Then it makes room for its words, which begin where his hand ends.
  const fill = (height: number) => {
    const w = Math.max(vw, (height * STILL.w) / STILL.h), h = (w * STILL.h) / STILL.w;
    // A tall window shows his face.
    return [clamp(vw / 2 - (vw < vh ? 0.385 : 0.5) * w, vw - w, 0), Math.min(0, height - h), w];
  };
  const [filled, clear, room] = [fill(vh), fill(Math.min(vh, words.y / 0.83)), between(at, full * 0.8, full + 90)];
  const whole = [0, 0, vw, vh, 0, 0, 0, 0, ...filled.map((v, i) => mix(v, clear[i], room))];
  const device = home.h > home.w ? "phone" : home.h / home.w > 0.63 ? "pad" : "mac";
  const [from, to, t] = back ? [whole, film(SHOTS.player, mac), back] : [film(SHOTS[device], { ...home, y: home.y - lift }), whole, grown];
  const [left, top, right, bottom, a, b, c, d, x, stillY, width] = from.map((v, i) => mix(v, to[i], t));

  const small = (mac.w * STRIP.w) / SHOTS.player.w / strip.w;
  // Its words, and an iPad's own controls, stay behind when it leaves.
  const leave = mac.w ? 1 - clamp((at - away + 20) / 50) : 1;
  return {
    lift: -lift,
    intro: 1 - clamp((lift / rise - 0.45) / 0.45),
    // The iPhone stays where it is while the Mac comes up behind it, then goes straight down.
    down: lift + between(y, 0, rise + full * 0.5) * (vh + 4 - phone.y),
    home: 1 - between(at, full * 0.05, full * 0.3),
    film: clamp(at / (full * 0.1)) * (1 - gone),
    // Whole pixels: half of one lets the film shine through its own fade along the edge.
    clip: `inset(${[top, vw - right, vh - bottom, left].map(v => `${Math.round(v)}px`).join(" ")} round ${a}px ${b}px ${c}px ${d}px)`,
    x, y: stillY, scale: width / filled[2], width: filled[2],
    title: clamp((at - full - 50) / 60) * leave,
    // Into the Mac's window with the film.
    strip: clamp((at / full - 0.75) / 0.2) * (device === "pad" ? leave : 1 - gone),
    stripX: back * (mac.x + (mac.w * STRIP.x) / SHOTS.player.w - strip.x),
    stripY: back * (mac.y + mac.h - (mac.w * STRIP.bottom) / SHOTS.player.w - strip.h * small - strip.y),
    stripScale: mix(1, small, back),
    // It stands behind the film, which uncovers it. The iPhone comes up once the whole Mac has been seen.
    remote: back ? 1 : 0,
    up: (1 - between(at, landed + 50, landed + 50 + vh * 0.26)) * vh,
  };
}

/**
 * Every part of the library's scene at one point of its scroll, 0 to 1. Your shelf goes down to the iPad's row and the friend's
 * follows. Its two copies stay in sight under yours for a while, then go behind them, and the iPad's lower half opens.
 */
export function shelfFrame(at: number) {
  const tucked = between(at, 0.73, 0.8), below = between(at, 0.78, 0.98);
  return {
    names: 1 - clamp((at - 0.03) / 0.05),
    landed: [between(at, 0.05, 0.42), between(at, 0.14, 0.5)],
    // The iPad's upper half opens once your shelf has passed its toolbar and "Movies", and fast, while the friend's still
    // rises. Opened earlier, their letters showed in pieces between the posters.
    above: between(at, 0.33, 0.4),
    row: between(at, 0.49, 0.55),
    copies: clamp((at - 0.48) / 0.05) * (1 - tucked),
    tucked,
    below,
    // Landed, the posters are the capture's own, so what is left on the page is the app alone.
    loose: 1 - clamp((below - 0.9) / 0.1),
  };
}

/** Where the page has room for the library's iPad: from its top to the window's bottom, its width, the text's, and a shelf's name. */
export type Room = { height: number; w: number; page: number; name: number };

/**
 * Where a film stands on its server's shelf, from where it lands in the iPad's row. The first four are on the upper shelf and
 * the last four on the lower one, each under its own column. Where the iPad is wider than the page, on a phone, only four
 * columns are in view, so both shelves start in those.
 */
export function onShelf({ height, w, page, name }: Room, shelf: number, film: number) {
  const k = w / MOVIES.w;
  const [pw, ph] = MOVIES.poster.map(v => v * k);
  const [columns, column] = w > page ? [4, film - 2 * shelf] : [6, film];
  const room = Math.min(MOVIES.h * k, height);
  const scale = Math.min(1, (room - 3 * name) / 2 / ph);
  const left = column * ((Math.min(w, page) - columns * pw * scale) / (columns - 1) + pw * scale);
  const top = (room - 3 * name - 2 * ph * scale) / 2 + name + shelf * (ph * scale + 2 * name);
  return { x: left - MOVIES.left[film] * k, y: top - MOVIES.top * k, scale, left, top: top - name };
}
