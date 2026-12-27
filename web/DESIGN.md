# Kinofin's site

For people who already run Jellyfin. Say what might make them switch, show the real app, stop there.

## The page

One film runs through it, and what moves starts and ends inside a real picture of the app.

1. **The app.** Home on a Mac with an iPhone in front of its right edge, at their true sizes beside each other. On an iPad it
   is the iPad's Home, on an iPhone the iPhone's.
2. **The film.** On the first scroll the iPhone goes straight down and Home goes dark around its film. Only then the film opens
   until it fills the window, with the player's controls, so its edge never cuts through a lit Home. Then it makes room for its
   words, so that they never stand on his face or hands.
3. **The remote.** The film draws back into the Mac's window and uncovers the next words. Once the whole Mac has been seen,
   the iPhone comes back up as its remote, both at 0:51. On a phone, the words and then the iPhone alone.
4. **The library.** Two servers' shelves close up into the first row of the iPad's Movies page, to the pixel. Its upper half
   opens once the first shelf has passed "Movies", so that no letters show in pieces between posters. The second copies stop
   under the first, darker and with 24 px in sight, with "2 copies" below them, and then the rest opens.
5. **Downloads** and **Requests**, a close-up of one iPhone each, on opposite sides. **Also in Kinofin** has the page to itself:
   beside an iPhone it looked cluttered (the owner, 2026-12-22). Each line of it has an icon (Phosphor, regular) at its left
   and its description underneath.
6. **Questions**, four of them. There is no Support page: `/support` goes here. **Get Kinofin**, then one quiet footer line.

Every button on the page and in the menu says Download, names no device, and goes to `/download` (the owner, 2026-12-22). Only
that page has a button for each device, and the one in the visitor's hand comes first (`touch:`). It is a plain list,
an icon and a name each, without pictures, everything centred (the owner, 2026-12-22). Its heading is the version number
alone, and its card has a fill and no outline (the owner, 2026-12-22). Fill in `TESTFLIGHT` in
`lib/links.ts` when it exists; until then `SOON`, beside it, stands there. The Mac's link is GitHub's own "latest", so no version may be published as a pre-release.
The page names the version that link gives: the site's host asks GitHub every five minutes (`published`), because the site goes
out when a release is merged and the Mac app up to 90 minutes later. Until the first one is there, it says Coming soon.

## Measures

- At 1440 px, every heading, paragraph and picture starts or ends on 120, 732, 936 or 1320.
- One space between sections, `gap` in `globals.css`: 140 px on a laptop, 96 px on a phone.
- Type: 92 for the headline, 56 for every other heading, 24 for a device's name, 20 for the paragraph under a heading and the
  list, 17 for answers and install text, 16 for buttons, 14 for small print.
- One heading in white and grey, the last one. A 1 px solid outline (`edge`) around a device, never a shadow or a glow.
- Black in a scene is the page's own ground, so no edge shows. Words in a held scene can be read for 500 px of scrolling at
  any window size; `lib/scroll.test.ts` counts them.
- Whatever makes room for words is in rem, the breakpoints and the scenes' heights too. A browser with larger text then gets the
  page of a smaller window, with every word in view.

## Taking a picture again

Every place measured in a capture is in `lib/scroll.ts`, one line each. Replace the file, measure its line again, and run the
test.

- `home-mac`, `home-pad`, `home-phone`: where each draws the film (`SHOTS`).
- `movies-pad`: the first row of posters (`MOVIES`), which must stay the six in `assets/posters`.
- `requests-phone`: films that aren't in `movies-pad`. All five in today's are.
- The Mac's player is still put together from the film and its controls in `PlayScene.tsx`. One `Shot` replaces both.

## Rules (the owner's, December 2026)

- An iPhone on a wide page stands in its body (`Phone`), as a bare screen looked plain (2026-12-22). The body is a plain one: Apple
  forbids a drawn Dynamic Island or side buttons. On a
  phone the first screen has none: the visitor holds one.
- App pictures are real captures, with open films in them. Never a redraw, never somebody's library.
  Whoever is signed in has a picture of their own, the llama of Caminandes: the face the app draws without one reads as a pause
  button at this size.
- The film everywhere is Charge at 0:50.9: dark and cool like the page, and true 4K. Nothing bright or peach.
- Plain words, no slogans ("now playing", "can rest").
- No video in the hero, no divider lines: space separates things.
- Buttons are weight 500 at most. Nothing lifts on hover and no link underlines: grey links turn white, the logo fades.
- The menu becomes a see-through, blurred pill past the first scroll: the name slides into the logo, GitHub's word into
  its mark.
- Questions are in the regular weight.
- Motion follows the scroll and shows how the app works. No fade-ups.

## How

- Next.js on Vercel, static pages, Tailwind with its theme in `app/globals.css`, Motion's small bundle (`m.*`).
- `hold:` and `flat:` (globals.css) switch the scroll scenes off for reduced motion, without scripts and in windows too small
  for them: everything then stacks, with nothing hidden, and the two shelves stand above the iPad. Without scripts the menu
  can't become the pill, so it stays with the first screen.
- Everybody opens the page flat, as only its script can move a held scene. It becomes the held page at the top and nowhere
  else, so that nothing moves under a reader, and the first screen has to look the same in both, behind Safari's bar too. A
  reload or Back opens it as it was left. The menu scrolls away until its script is there.
- A link to a place on the page is a plain `<a>`. Next's own does nothing when the address already ends in that place.
  The browser's entry for it has no state, so `Nav` gives it Next's: a Back to it did nothing.
- Instrument Sans (OFL), without its width axis, which was half the file: `fonttools varLib.instancer <font> wdth=drop`.
  Ground #08090a, body #b9bbc0, secondary #96999f, white for titles and actions, device edges #202328.
- The share picture is `content/share-card.html`, photographed into `public/share.jpg`. Retake it when the hero changes.
- Call it a "Jellyfin client" in titles and descriptions: that is what people search for.
- Releases: no boxes or borders, space separates them. The version at the left, a grey date at the far right, then each area beside its notes. No platforms,
  no GitHub link. The versions are listed under the title.
  Pull requests and people are white links; the words around them are grey.
- The releases page and the version come from the repo's `CHANGELOG.md`, so merging a release updates the site.
  The oldest Jellyfin the app supports is in `lib/links.ts`.
