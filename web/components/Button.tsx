import Link from "next/link";

const look = "relative inline-flex items-center justify-center rounded-full bg-white text-center font-medium text-ground transition-colors duration-150 hover:bg-[#dcdde0] active:bg-[#c9cacf]";

/** The small one is pressed 4 px beyond its edge. */
export function Button({ href, small = false, children }: { href: string; small?: boolean; children: React.ReactNode }) {
  return <Link href={href} className={`${look} ${small ? "h-9 px-4 text-sm after:absolute after:-inset-1" : "min-h-12 px-6 py-2 text-base"}`}>{children}</Link>;
}
