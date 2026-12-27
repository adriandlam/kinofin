import type { Metadata } from "next";

/** A page's title, description, canonical address and share card (every page shares share.jpg). */
export function meta(title: string, description: string, path: string): Metadata {
  const images = [{ url: "/share.jpg", width: 1200, height: 630, alt: "Kinofin, a native player for Jellyfin, on a Mac and an iPhone" }];
  return {
    title,
    description,
    alternates: { canonical: path },
    openGraph: { type: "website", siteName: "Kinofin", title, description, url: path, images },
    twitter: { card: "summary_large_image", title, description, images },
  };
}
