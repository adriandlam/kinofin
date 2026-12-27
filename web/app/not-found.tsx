import type { Metadata } from "next";
import Link from "next/link";
import { Button } from "@/components/Button";

export const metadata: Metadata = { title: "Page not found - Kinofin" };

export default function NotFound() {
  return (
    <section aria-labelledby="missing-h" className="flex min-h-[calc(100dvh-5.5rem)] items-center">
      <div className="wrap">
        <h1 id="missing-h" className="text-display text-white">Page not found.</h1>
        <p className="mt-5 text-lg md:text-xl">The link may be old or mistyped.</p>
        <div className="mt-9 flex flex-wrap items-center gap-x-7 gap-y-4">
          <Button href="/">Go to the home page</Button>
          <Link href="/#questions" className="text-white transition-opacity duration-150 hover:opacity-70">Common questions</Link>
        </div>
      </div>
    </section>
  );
}
