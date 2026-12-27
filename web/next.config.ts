import { readFileSync } from "node:fs";
import type { NextConfig } from "next";
import { GITHUB } from "./lib/links.ts";

const config: NextConfig = {
  devIndicators: false,
  // Built in, because the download page is made again on the host, where a file from outside this folder may be missing.
  env: { CHANGELOG: readFileSync("../CHANGELOG.md", "utf8") },
  redirects: async () => [
    { source: "/support", destination: "/#questions", permanent: false },
    // Help in the app.
    { source: "/help", destination: `${GITHUB}/blob/main/docs/using-kinofin.md`, permanent: false },
    // Trakt sends a sign-in back to an https address only. The app waits on its own scheme, and the answer in the query
    // goes along.
    { source: "/trakt", destination: "kinofin://trakt", permanent: false },
  ],
  images: {
    formats: ["image/avif", "image/webp"], qualities: [75, 90],
    // Next's own list and 2400. Home on a sharp laptop is 2,242 pixels wide, and without it came at 2,832.
    deviceSizes: [640, 750, 828, 1080, 1200, 1920, 2048, 2400, 3840],
  },
};

export default config;
