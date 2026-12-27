import type { MetadataRoute } from "next";

export default function sitemap(): MetadataRoute.Sitemap {
  return ["", "/download", "/releases", "/privacy"].map(path => ({ url: `https://kinofin.com${path}` }));
}
