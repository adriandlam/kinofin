"use client";

import Image, { type StaticImageData } from "next/image";
import { m, type MotionValue, useMotionValue, useScroll, useTransform } from "motion/react";
import { useLayoutEffect, useRef } from "react";
import bunny from "@/assets/posters/bunny.webp";
import charge from "@/assets/posters/charge.webp";
import cosmos from "@/assets/posters/cosmos.webp";
import sintel from "@/assets/posters/sintel.webp";
import spring from "@/assets/posters/spring.webp";
import sprite from "@/assets/posters/sprite.webp";
import movies from "@/assets/shots/movies-pad.webp";
import { corners } from "@/components/Shot";
import { mix, MOVIES, onShelf, type Room, shelfFrame } from "@/lib/scroll";

/** In the order of the iPad's first row. Both servers have Sintel and Sprite Fright. */
const posters: StaticImageData[] = [spring, charge, sintel, sprite, cosmos, bunny];
const shelves = [
  { name: "Your server", films: [0, 1, 2, 3] },
  { name: "A friend’s server", films: [2, 3, 4, 5] },
];

/** How far a second copy shows under the first while "2 copies" stands. */
const PEEK = 24;
const part = (v: number, whole: number) => `${(v / whole) * 100}%`;

/** Two servers' shelves close up into the first row of the iPad's Movies page, which opens around them. */
export function Shelves({ children }: { children: React.ReactNode }) {
  const travel = useRef<HTMLDivElement>(null);
  const stage = useRef<HTMLDivElement>(null);
  const pad = useRef<HTMLDivElement>(null);
  const room = useMotionValue<Room>({ height: 620, w: 1200, page: 1200, name: 28 });
  const { scrollYProgress: at } = useScroll({ target: travel, offset: ["start start", "end start"] });

  // A layout effect stops with the page. An ordinary one measured once more after it had gone.
  useLayoutEffect(() => {
    const observer = new ResizeObserver(() => room.set({
      height: innerHeight - parseFloat(getComputedStyle(stage.current!).top) - pad.current!.offsetTop - 24,
      w: pad.current!.offsetWidth, page: stage.current!.clientWidth, name: parseFloat(getComputedStyle(document.documentElement).fontSize) * 1.75,
    }));
    observer.observe(stage.current!);
    observer.observe(pad.current!);
    return () => observer.disconnect();
  }, [room]);

  const now = useTransform(() => shelfFrame(at.get()));
  const names = useTransform(() => now.get().names);
  const copies = useTransform(() => now.get().copies);
  const loose = useTransform(() => now.get().loose);
  const clipPath = useTransform(() => {
    const { above, below, row, landed } = now.get();
    const [a, b] = [1 - above, 1 - below];
    // Down to just behind the shelf's upper edge, and at last to just above the row.
    const shelf = MOVIES.top - 8 + ((onShelf(room.get(), 0, 0).y / room.get().w) * MOVIES.w + 40) * (1 - landed[0]);
    const side = (MOVIES.left[0] / MOVIES.w) * a;
    const edges = [(shelf / MOVIES.h) * a, side, (1 - mix(shelf, MOVIES.top + MOVIES.poster[1], row) / MOVIES.h) * b, side];
    const round = (o: number) => `${(MOVIES.screen / MOVIES.w) * (1 - o) * 100}cqw`;
    return `inset(${edges.map(edge => `${edge * 100}%`).join(" ")} round ${round(a)} ${round(a)} ${round(b)} ${round(b)})`;
  });

  return (
    // --top clears the menu. --rest is what is left over it in a window taller than the scene, so that the words and the row
    // stand in the middle while "2 copies" does.
    <section aria-labelledby="library-h" className="relative overflow-x-clip pt-[calc(var(--spacing-gap)-var(--top))] [--pad:calc((100vw-40px)*1.517)] [--rest:max(0px,calc(50svh-10.5rem-var(--pad)*.235))] [--top:clamp(4.75rem,11svh,6rem)] sm:[--pad:min(75rem,90vw)]">
      <div ref={travel} aria-hidden className="absolute top-[calc(var(--spacing-gap)-var(--top)-var(--rest))] h-[92svh]" />
      <div ref={stage} className="wrap pt-(--top) hold:sticky hold:top-(--rest)">
        {children}
        {/* Where nothing moves, the two shelves stand above the iPad. */}
        <div aria-hidden className="mt-10 grid gap-x-6 gap-y-8 hold:hidden md:grid-cols-2">
          {shelves.map(({ name, films }) => (
            <div key={name}>
              <p className="text-sm">{name}</p>
              <div className="mt-2 grid grid-cols-4 gap-2 sm:gap-3">
                {films.map(film => <Image key={film} src={posters[film]} alt="" sizes="(max-width: 767px) 21vw, 140px" className="aspect-[377/565] rounded-[5.3%/3.54%] object-cover" />)}
              </div>
            </div>
          ))}
        </div>
        {/* On a phone it runs off the right edge, so that its first four columns are as wide as the text. In a low window it is
            narrower, so that its first row is in view. */}
        <div ref={pad} className="@container relative mt-[clamp(1.25rem,4.5svh,2.5rem)] aspect-[2420/1668] w-full bg-ground max-sm:w-[151.7%] sm:hold:max-w-[calc((100svh-18.75rem)*2.46)]">
          {/* Lightened, its black is the page's ground, so its edges don't show while it opens. */}
          <m.div style={{ clipPath }} className="mix-blend-lighten flat:[clip-path:none]!">
            <Image src={movies} alt="Movies on an iPad, with six films in the first row. Sintel and Sprite Fright, which both servers have, are there once." quality={90} sizes="(max-width: 639px) 137vw, min(90vw, 1200px)" className={`h-auto w-full ${corners.pad}`} />
            <div className={`absolute inset-0 inset-ring inset-ring-edge ${corners.pad}`} />
          </m.div>
          <m.div aria-hidden style={{ opacity: loose }} className="flat:hidden">
            {shelves.toReversed().map(({ name, films }, i) => (
              <div key={name}>
                {films.map(film => <Poster key={film} room={room} now={now} shelf={1 - i} film={film} />)}
                <Name room={room} opacity={names} shelf={1 - i} film={films[0]}>{name}</Name>
              </div>
            ))}
            {[2, 3].map(film => (
              <m.p key={film} style={{ opacity: copies, left: part(MOVIES.left[film], MOVIES.w), top: part(MOVIES.top + MOVIES.poster[1], MOVIES.h), paddingTop: PEEK + 6 }} className="absolute text-sm text-body">2 copies</m.p>
            ))}
          </m.div>
        </div>
      </div>
      <div aria-hidden className="hidden h-[92svh] hold:block" />
    </section>
  );
}

function Poster({ room, now, shelf, film }: { room: MotionValue<Room>; now: MotionValue<ReturnType<typeof shelfFrame>>; shelf: number; film: number }) {
  const from = useTransform(() => onShelf(room.get(), shelf, film));
  const landed = useTransform(() => now.get().landed[shelf]);
  // The second copy of a film ends smaller and darker: first with its lower edge in sight, then behind the middle of the first.
  const second = shelf === 1 && film < 4;
  const end = useTransform(() => {
    if (!second) return { x: 0, y: 0, scale: 1 };
    const [dx, dy] = MOVIES.poster.map(v => (v * 0.08 * room.get().w) / MOVIES.w);
    return { x: dx / 2, y: mix(dy + PEEK, dy / 2, now.get().tucked), scale: 0.92 };
  });
  const x = useTransform(() => mix(from.get().x, end.get().x, landed.get()));
  const y = useTransform(() => mix(from.get().y, end.get().y, landed.get()));
  const scale = useTransform(() => mix(from.get().scale, end.get().scale, landed.get()));
  return (
    <m.div style={{ x, y, scale, originX: 0, originY: 0, left: part(MOVIES.left[film], MOVIES.w), top: part(MOVIES.top, MOVIES.h), width: part(MOVIES.poster[0], MOVIES.w) }}
      className="absolute aspect-[377/565]">
      <Image src={posters[film]} alt="" sizes="(max-width: 639px) 21vw, 188px" className="size-full rounded-[5.3%/3.54%] object-cover" />
      {second && <m.div style={{ opacity: landed }} className="absolute inset-0 rounded-[5.3%/3.54%] bg-black/40 ring-1 ring-white/20" />}
    </m.div>
  );
}

function Name({ room, opacity, shelf, film, children }: { room: MotionValue<Room>; opacity: MotionValue<number>; shelf: number; film: number; children: string }) {
  const at = useTransform(() => onShelf(room.get(), shelf, film));
  const [x, y] = [useTransform(() => at.get().left), useTransform(() => at.get().top)];
  return <m.p style={{ x, y, opacity }} className="absolute left-0 top-0 text-sm text-body">{children}</m.p>;
}
