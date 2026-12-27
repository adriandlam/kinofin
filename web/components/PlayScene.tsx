"use client";

import Image, { getImageProps } from "next/image";
import { m, useMotionValue, useScroll, useTransform } from "motion/react";
import { useLayoutEffect, useRef } from "react";
import charge from "@/assets/film/charge.webp";
import controlsMac from "@/assets/film/controls-mac.webp";
import controlsPhone from "@/assets/film/controls-phone.webp";
import downloads from "@/assets/shots/downloads-phone.webp";
import homeMac from "@/assets/shots/home-mac.webp";
import homePad from "@/assets/shots/home-pad.webp";
import homePhone from "@/assets/shots/home-phone.webp";
import playerPad from "@/assets/shots/player-pad.webp";
import remote from "@/assets/shots/remote-phone.webp";
import { Button } from "@/components/Button";
import { corners, Phone } from "@/components/Shot";
import { type Box, playFrame, SHOTS, STRIP, WAIT } from "@/lib/scroll";

const PHONE = "(width < 40rem)";
const PAD = "(pointer: coarse)";
const percent = (part: number, whole: number) => `${(part / whole) * 100}%`;

/** Where the page lays out a part in the held window, whatever scrolling has moved since. */
function place(part: HTMLElement) {
  let [x, y] = [0, 0];
  for (let at: HTMLElement | null = part; at && !at.matches("[data-held]"); at = at.offsetParent as HTMLElement | null) {
    x += at.offsetLeft;
    y += at.offsetTop;
  }
  return { x, y, w: part.offsetWidth, h: part.offsetHeight };
}

/**
 * One film through three screens: it opens out of Home until it fills the window, then draws back into the Mac's window,
 * where the iPhone that was in front of Home comes back up as its remote. Sizes that make room for words are in rem, as they
 * are: with a browser's larger text the scene is laid out as in a smaller window.
 */
export function PlayScene() {
  const track = useRef<HTMLDivElement>(null);
  const stage = useRef<HTMLDivElement>(null);
  const [home, phone, words, strip, mac] = [useRef<HTMLDivElement>(null), useRef<HTMLDivElement>(null), useRef<HTMLDivElement>(null), useRef<HTMLDivElement>(null), useRef<HTMLDivElement>(null)];
  const box = useMotionValue<Box>({
    vw: 1440, vh: 900, travel: 1863, home: { x: 120, y: 450, w: 1121, h: 649 }, phone: { x: 1056, y: 495, w: 264, h: 574 },
    words: { x: 120, y: 585, w: 1200, h: 131 }, strip: { x: 120, y: 741, w: 1200, h: 129 }, mac: { x: 120, y: 260, w: 1008, h: 584 },
  });
  const { scrollYProgress } = useScroll({ target: track, offset: ["start start", "end end"] });

  // A layout effect stops with the page. An ordinary one measured once more after it had gone.
  useLayoutEffect(() => {
    const parts = { home, phone, words, strip, mac };
    const observer = new ResizeObserver(() => {
      const [vw, vh] = [stage.current!.clientWidth, stage.current!.clientHeight];
      const places = Object.entries(parts).map(([name, part]) => [name, place(part.current!)]);
      box.set({ vw, vh, travel: track.current!.offsetHeight - vh, ...Object.fromEntries(places) });
    });
    for (const part of [stage, ...Object.values(parts)]) observer.observe(part.current!);
    return () => observer.disconnect();
  }, [box]);

  // The script is there. At the top the flat page and the held one look the same, so there one becomes the other. Whoever has
  // scrolled reads on, also after a reload. It looks a frame later: after Back, the browser has scrolled only by then.
  useLayoutEffect(() => {
    const { dataset } = document.documentElement;
    if (dataset.waiting) dataset.waiting = "top";
    const look = () => {
      const flat = scrollY >= 1 && !!dataset.waiting;
      if (!flat) {
        delete dataset.waiting;
        removeEventListener("scroll", look);
      }
      if (flat !== !!history.state?.flat) history.replaceState({ ...history.state, flat }, "");
    };
    const frame = requestAnimationFrame(look);
    addEventListener("scroll", look, { passive: true });
    return () => {
      cancelAnimationFrame(frame);
      removeEventListener("scroll", look);
    };
  }, []);

  const now = useTransform(() => playFrame(box.get(), scrollYProgress.get()));
  /** One part of it, for a style. A hook, so every call below runs on every render. */
  const of = <K extends keyof ReturnType<typeof playFrame>>(part: K) => useTransform(() => now.get()[part]);
  const press = useTransform(() => (now.get().intro ? "auto" : "none"));

  const { props: onMac } = getImageProps({ src: homeMac, alt: "Kinofin’s Home, with Charge featured above the films in progress", sizes: "min(84vw, 1121px)", quality: 90, loading: "eager", fetchPriority: "high" });
  const { props: onPad } = getImageProps({ src: homePad, alt: "", sizes: "min(90vw, 1200px)", quality: 90 });
  const { props: onPhone } = getImageProps({ src: homePhone, alt: "", sizes: "90vw", quality: 90 });
  // It comes after Home. React would name it in the head otherwise, ahead of the first picture.
  const { props: still } = getImageProps({ src: charge, alt: "", sizes: `${PHONE} 170vh, max(100vw, 190vh)`, loading: "eager", fetchPriority: "low" });
  const { props: padControls } = getImageProps({ src: playerPad, alt: "", sizes: "min(97vw, 1285px)", quality: 90 });

  return (
    <section aria-labelledby="hero-h" className="relative [--block:min(47.5rem,62vw)] hold:[--block:min(100dvh-9.25rem,47.5rem,68vw)] hold:sm:mb-[calc(var(--block)/2+1.125rem-50dvh)]">
      {/* On a page reached by a click it doesn't run, and as plain text React doesn't warn about that. */}
      <script type={typeof window === "undefined" ? "text/javascript" : "text/plain"} suppressHydrationWarning dangerouslySetInnerHTML={{ __html: WAIT }} />
      {/* As long in any window, as the words in it take as long to read. The rem are for Home to rise over the words above it. */}
      <div ref={track} className="hold:h-[calc(100vh+30rem+760px)] hold:sm:h-[calc(100vh+30rem+1400px)] hold:touch:sm:h-[calc(100vh+30rem+1540px)]">
        <div ref={stage} data-held className="hold:sticky hold:top-0 hold:z-10 hold:h-dvh hold:overflow-clip">
          <m.div style={{ y: of("lift") }} className="relative pt-[clamp(6.5rem,15dvh,8rem)] motion-safe:in-data-waiting:min-h-svh in-data-waiting:end-at-bar flat:transform-none! lg:pt-[clamp(8.75rem,21dvh,15rem)] touch:sm:pt-[clamp(7rem,14dvh,11.25rem)]">
            {/* Tabbing back up to a link here would find it faded and out of sight: bring the first screen back. */}
            <m.div onFocus={e => e.target.matches(":focus-visible") && scrollTo(0, 0)} style={{ opacity: of("intro"), pointerEvents: press }}
              className="wrap grid gap-6 flat:pointer-events-auto! flat:opacity-100! lg:grid-cols-[1fr_24rem] touch:lg:grid-cols-1">
              <h1 id="hero-h" className="text-display text-white">A native player <br />for Jellyfin.</h1>
              <div className="max-w-[24rem] touch:sm:max-w-[36rem] lg:pt-1.5 touch:lg:pt-0">
                <p className="text-lead text-balance">Dolby Vision, downloads, and all your servers in one library. Free and open source, on iPhone and iPad, and soon on Mac.</p>
                <Get />
              </div>
            </m.div>
            <div className="wrap relative mt-10 sm:mt-[clamp(2.5rem,7dvh,4.5rem)]">
              <m.div ref={home} style={{ opacity: of("home") }} className="flat:opacity-100! sm:w-[93.4%] touch:sm:w-full">
                <picture>
                  <source media={PHONE} srcSet={onPhone.srcSet} sizes={onPhone.sizes} width={onPhone.width} height={onPhone.height} />
                  <source media={PAD} srcSet={onPad.srcSet} sizes={onPad.sizes} width={onPad.width} height={onPad.height} />
                  <img {...onMac} className={`block h-auto w-full ring-1 ring-edge max-sm:rounded-[15.5%/7.13%] touch:sm:rounded-[2.52%/3.66%] ${corners.mac}`} />
                </picture>
              </m.div>
              <m.div ref={phone} style={{ y: of("down") }} className="absolute right-0 top-[7%] w-[23.6%] flat:transform-none! touch:hidden">
                <Phone src={downloads} alt="Downloads on an iPhone, with films and episodes saved" sizes="min(20vw, 264px)" />
              </m.div>
            </div>
          </m.div>

          {/* Flat, it is measured in vh: a dvh changes as a phone's browser bars come and go, and would move the text under a reader. */}
          <div className="flex flex-col justify-end hold:pointer-events-none hold:absolute hold:inset-0 flat:relative flat:mt-gap flat:h-[clamp(41.25rem,100vh,62.5rem)]">
            <m.div style={{ clipPath: of("clip"), opacity: of("film") }} className="overflow-clip bg-ground hold:absolute hold:inset-0 flat:relative flat:-mb-20 flat:flex-1 flat:opacity-100! flat:[clip-path:none]!">
              <m.div style={{ x: of("x"), y: of("y"), scale: of("scale"), width: of("width"), originX: 0, originY: 0 }} className="absolute left-0 top-0 flat:inset-0 flat:w-auto! flat:transform-none!">
                <img {...still} className="block h-auto w-full flat:h-full flat:object-cover flat:portrait:object-[36%_50%]" />
                {/* It ends in the page's own ground, so it has no lower edge. */}
                <div className="absolute inset-x-0 -bottom-1 top-0 bg-[linear-gradient(to_top,var(--color-ground)_4%,#08090acc_18%,#08090a59_33%,transparent_48%)]" />
              </m.div>
            </m.div>
            <div className="wrap relative pb-[clamp(20px,3.4dvh,36px)]">
              <m.div ref={words} style={{ opacity: of("title") }} className="flat:opacity-100!">
                <h2 className="text-title text-white">Plays your files as they are.</h2>
                <p className="mt-3.5 max-w-[51rem] text-lead text-balance text-white/80">Dolby Vision, HDR, lossless sound and styled subtitles play without your server converting the video. For now, lossless sound and styled subtitles are simplified in HDR films.</p>
              </m.div>
              {/* On an iPad, the lower end of its own player: the black around the controls falls away. */}
              <m.div ref={strip} aria-hidden style={{ opacity: of("strip"), x: of("stripX"), y: of("stripY"), scale: of("stripScale"), originX: 0, originY: 0 }} className="mt-6 flat:transform-none! flat:opacity-100! touch:sm:mix-blend-lighten">
                <picture>
                  <source media={PHONE} srcSet={controlsPhone.src} width={controlsPhone.width} height={controlsPhone.height} />
                  <source media={PAD} srcSet={padControls.srcSet} sizes={padControls.sizes} />
                  <img src={controlsMac.src} width={controlsMac.width} height={controlsMac.height} alt="" loading="lazy" className="block h-auto w-full touch:sm:-ml-[3.54%] touch:sm:aspect-[2420/310] touch:sm:w-[107.08%] touch:sm:max-w-none touch:sm:object-cover touch:sm:object-bottom" />
                </picture>
              </m.div>
            </div>
          </div>
        </div>
      </div>

      <m.div style={{ opacity: of("remote") }} className="mt-gap flat:opacity-100! max-sm:opacity-100! hold:sm:absolute hold:sm:inset-0 hold:sm:mt-0">
        <div data-held className="hold:sm:sticky hold:sm:top-0 hold:sm:h-dvh hold:sm:overflow-clip">
          <div className="wrap relative sm:h-(--block) hold:sm:top-[calc(50dvh-var(--block)/2+1.125rem)]">
            <div className="sm:max-w-[calc(100%-var(--block)*.46-1.75rem)]">
              <h2 className="text-title text-white">Your iPhone is the remote.</h2>
              <p className="mt-3.5 max-w-[40rem] text-lead">Pause, skip and change subtitles on your Mac from the sofa, then move what’s playing to the screen you’re taking with you.</p>
            </div>
            {/* The Mac's player as the app draws it (PlayerControls.swift). One `Shot` replaces all of it once it has been taken.
                Its film and controls are the files of the scene above, so that a laptop loads each of them once. */}
            <div ref={mac} role="img" aria-label="Charge playing on a Mac, 51 seconds in" className={`absolute bottom-0 left-0 aspect-[2832/1640] w-[min(84%,calc((var(--block)-12.875rem)*1.727))] overflow-clip ring-1 ring-edge max-sm:hidden xl:w-[min(84%,calc((var(--block)-10.125rem)*1.727))] ${corners.mac}`}>
              <Image src={charge} alt="" fill sizes={still.sizes} className="object-cover" />
              <div className="absolute inset-0 bg-[linear-gradient(#0009,transparent_14.6%),linear-gradient(to_top,#000000bf,transparent_26.8%)]" />
              <Image src={controlsMac} alt="" unoptimized className="absolute h-auto"
                style={{ left: percent(STRIP.x, SHOTS.player.w), width: percent(STRIP.w, SHOTS.player.w), bottom: percent(STRIP.bottom, SHOTS.player.view[3]) }} />
            </div>
            <m.div style={{ y: of("up") }} className="flat:transform-none! max-sm:mt-10 max-sm:transform-none! sm:absolute sm:bottom-0 sm:right-0 sm:aspect-[1000/2094] sm:h-full">
              <Phone src={remote} alt="An iPhone controlling Charge on a MacBook Pro, 51 seconds in" sizes="(max-width: 639px) 90vw, 350px" />
            </m.div>
          </div>
        </div>
      </m.div>
    </section>
  );
}

/** What it needs stands under the button; which file to take is the download page's to say. */
function Get() {
  return (
    <div className="mt-6">
      <Button href="/download">Download</Button>
      <p className="mt-3 text-sm text-muted">Requires iOS&nbsp;26, iPadOS&nbsp;26, or macOS&nbsp;26 on Apple silicon.</p>
    </div>
  );
}
