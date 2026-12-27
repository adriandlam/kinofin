import Link from "next/link";
import { GITHUB } from "@/lib/links";

const links = [
  ["/download", "Download"], ["/releases", "Releases"], [GITHUB, "GitHub"],
  [`${GITHUB}/blob/main/docs/using-kinofin.md`, "Help"],
  ["/privacy", "Privacy"], ["/credits", "Credits"],
] as const;

export function Footer() {
  return (
    <footer className="wrap flex flex-col gap-6 pb-10 text-sm text-muted md:flex-row md:items-center md:justify-between">
      <nav aria-label="Footer" className="-my-3 flex flex-wrap gap-x-6">
        {links.map(([href, name]) => (
          <Link key={href} href={href} className="flex min-h-11 items-center transition-colors duration-150 hover:text-white">{name}</Link>
        ))}
      </nav>
      <p>Not affiliated with Jellyfin. GPL-3.0</p>
    </footer>
  );
}
