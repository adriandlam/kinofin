import type { Metadata, Viewport } from "next";
import localFont from "next/font/local";
import { Footer } from "@/components/Footer";
import { Motion } from "@/components/Motion";
import { Nav } from "@/components/Nav";
import "./globals.css";

const instrument = localFont({
  src: "./fonts/instrument-sans.woff2",
  weight: "400 700",
  variable: "--font-instrument",
});

export const metadata: Metadata = {
  metadataBase: new URL("https://kinofin.com"),
  applicationName: "Kinofin",
  other: { "site-kind": "software", "page-type": "software" },
};

export const viewport: Viewport = { themeColor: "#08090a", colorScheme: "dark" };

export default function RootLayout({ children }: LayoutProps<"/">) {
  return (
    <html lang="en" data-type="software" className={instrument.variable} suppressHydrationWarning>
      <body className="flex min-h-dvh flex-col bg-ground font-sans text-copy text-body">
        <a href="#main" className="fixed left-3 top-3 z-50 -translate-y-20 rounded-full bg-white px-5 py-3 text-sm font-medium text-ground focus:translate-y-0">
          Skip to content
        </a>
        <Motion>
          <Nav />
          <main id="main" className="flex-1">{children}</main>
          <Footer />
        </Motion>
      </body>
    </html>
  );
}
