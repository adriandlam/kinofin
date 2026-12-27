"use client";

import Image from "next/image";
import Link from "next/link";
import { usePathname } from "next/navigation";
import { useMotionValueEvent, useScroll } from "motion/react";
import { useEffect, useState } from "react";
import icon from "@/assets/kinofin.webp";
import { Button } from "@/components/Button";
import { GitHubMark } from "@/components/GitHubMark";
import { GITHUB } from "@/lib/links";

const links = [
  { href: "/releases", name: "Releases", show: "flex max-[19.4rem]:hidden" },
  { href: "/privacy", name: "Privacy", show: "hidden sm:flex" },
];

/** Full width at the top; past the first scroll it draws in to a pill and the name slides into the logo. Without scripts it can't, and scrolls away. */
export function Nav() {
  const path = usePathname();
  const { scrollY } = useScroll();
  // Which page it was scrolled on: a new page starts with the whole menu, without it widening in front of the reader.
  const [scrolled, setScrolled] = useState({ path, pill: false });
  // Runs on every frame of a scroll. A new object renders the whole menu again, so it keeps the old one until something changes.
  useMotionValueEvent(scrollY, "change", y => {
    const now = { path, pill: y > 48 };
    setScrolled(was => (was.path === now.path && was.pill === now.pill ? was : now));
  });
  const arrived = scrolled.path !== path;
  const pill = !arrived && scrolled.pill;

  // The browser's entry for a jump within the page has no state: Next ignored a Back to it, and a reload of Home took it for a
  // first visit. It is the same page, so it gets the state of the entry it was made from. Here, as the menu is on every page.
  useEffect(() => {
    let state: unknown = null;
    const press = (e: MouseEvent) => { state = (e.target as Element).closest("a[href*='#']") ? history.state : null; };
    const enter = () => {
      if (state && !history.state) history.replaceState(state, "");
      state = null;
    };
    addEventListener("click", press);
    addEventListener("popstate", enter);
    return () => {
      removeEventListener("click", press);
      removeEventListener("popstate", enter);
    };
  }, []);

  return (
    <header className="pointer-events-none fixed inset-x-0 top-0 z-40 flex justify-center pt-3 noscript:absolute">
      <nav
        aria-label="Main"
        data-pill={pill || undefined}
        data-arrived={arrived || undefined}
        className="group pointer-events-auto flex h-14 w-full max-w-[min(75rem,100%-2*max(20px,5vw))] items-center gap-3 rounded-full border border-transparent text-sm transition-[max-width,padding,background-color,border-color] duration-500 ease-glide motion-reduce:transition-none data-arrived:transition-none data-arrived:**:transition-none sm:gap-7
          data-pill:max-w-[min(19.5rem,100%-24px)] data-pill:border-white/10 data-pill:bg-[#141517]/50 data-pill:pl-3.5 data-pill:pr-2.5 data-pill:backdrop-blur-2xl data-pill:backdrop-saturate-150 sm:data-pill:max-w-[26.875rem]"
      >
        <Link href="/" aria-label="Kinofin" aria-current={path === "/" ? "page" : undefined}
          className="mr-auto flex min-h-11 items-center text-copy font-medium tracking-[-0.02em] text-white transition-opacity duration-150 hover:opacity-70">
          <Image src={icon} alt="" width={30} height={30} className="relative z-10" preload />
          <span className="grid grid-cols-[1fr] overflow-hidden transition-[grid-template-columns] duration-500 ease-glide group-data-pill:grid-cols-[0fr] motion-reduce:transition-none max-[22.4rem]:hidden">
            <span className="min-w-0">
              <span className="block pl-2.5 transition-[translate,opacity] duration-500 ease-glide group-data-pill:-translate-x-full group-data-pill:opacity-0 motion-reduce:transition-none">Kinofin</span>
            </span>
          </span>
        </Link>
        {links.map(({ href, name, show }) => (
          <Link key={href} href={href} aria-current={path === href ? "page" : undefined}
            className={`min-h-11 items-center text-muted transition-colors duration-150 group-data-pill:text-body hover:text-white aria-[current=page]:text-white ${show}`}>
            {name}
          </Link>
        ))}
        {/* The word becomes the mark in the pill, as the name becomes the logo. Phones have room for the mark only, and with their
            largest text not for that: the logo keeps its size, and the footer has the link. */}
        <Link href={GITHUB} aria-label="GitHub" className="flex max-[14.5rem]:hidden min-h-11 min-w-8 items-center justify-center text-muted transition-colors duration-150 group-data-pill:text-body hover:text-white">
          <span aria-hidden className="hidden grid-cols-[1fr] overflow-hidden transition-[grid-template-columns,opacity] duration-500 ease-glide group-data-pill:grid-cols-[0fr] group-data-pill:opacity-0 motion-reduce:transition-none sm:grid"><span className="min-w-0">GitHub</span></span>
          <span className="grid grid-cols-[1fr] overflow-hidden transition-[grid-template-columns,opacity] duration-500 ease-glide motion-reduce:transition-none sm:grid-cols-[0fr] sm:opacity-0 sm:group-data-pill:grid-cols-[1fr] sm:group-data-pill:opacity-100"><span className="min-w-0"><GitHubMark className="size-5" /></span></span>
        </Link>
        <Button href="/download" small>Download</Button>
      </nav>
    </header>
  );
}
