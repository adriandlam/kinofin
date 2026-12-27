import requests from "@/assets/shots/requests-phone.webp";
import show from "@/assets/shots/show-phone.webp";
import { Button } from "@/components/Button";
import { Icon } from "@/components/Icon";
import { PlayScene } from "@/components/PlayScene";
import { Questions } from "@/components/Questions";
import { Shelves } from "@/components/Shelves";
import { Phone } from "@/components/Shot";
import { VERSION } from "@/lib/changelog";
import { GITHUB } from "@/lib/links";
import { meta } from "@/lib/meta";

export const metadata = meta(
  "Kinofin: free Jellyfin client for iPhone, iPad and Mac",
  "A free, open-source Jellyfin client for iPhone and iPad, and soon for Mac. Dolby Vision and HDR, downloads, Seerr requests, and all your servers in one library.",
  "/",
);

const more = [
  ["skip", "Skip intros", "Recaps and credits too, where your server marks them"],
  ["slow", "Slow connection", "A lighter stream if playback keeps stopping"],
  ["previews", "Scene previews", "Jellyfin’s trickplay images as you scrub"],
  ["subtitles", "Subtitle search", "Through your server’s subtitle providers"],
  ["spoilers", "Spoilers", "Pictures and plots of later episodes stay hidden"],
  ["trakt", "Trakt", "Scrobbling, ratings and lists, for invited people so far"],
  ["pip", "Picture in Picture", "And AirPlay to the TV"],
  ["command", "Command bar", "⌘K on the Mac for any title or control"],
  ["siri", "Siri and Shortcuts", "Play or resume a film"],
  ["key", "Easy sign-in", "Quick Connect or SSO, and Kinofin finds servers on your network"],
] as const;

/** What the app is, for search engines: https://developers.google.com/search/docs/appearance/structured-data/software-app */
const about = {
  "@context": "https://schema.org",
  "@graph": [
    { "@type": "WebSite", name: "Kinofin", url: "https://kinofin.com" },
    {
      "@type": "SoftwareApplication", name: "Kinofin", url: "https://kinofin.com", description: metadata.description,
      applicationCategory: "MultimediaApplication", operatingSystem: "iOS 26, iPadOS 26, macOS 26", softwareVersion: VERSION,
      image: "https://kinofin.com/share.jpg", downloadUrl: "https://kinofin.com/download", sameAs: GITHUB,
      license: "https://www.gnu.org/licenses/gpl-3.0.html", offers: { "@type": "Offer", price: 0, priceCurrency: "USD" },
    },
  ],
};

export default function Home() {
  return (
    <>
      <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: JSON.stringify(about) }} />
      <PlayScene />

      <Shelves>
        <div className="grid gap-x-6 gap-y-3.5 md:grid-cols-2 lg:items-end">
          <h2 id="library-h" className="text-title text-white">One library for all <br className="max-sm:hidden" />your servers.</h2>
          <p className="text-lead">A film on two servers appears once. Kinofin plays the copy that suits your device and connection, or the one you pick. If a server is offline, it plays another server’s copy.</p>
        </div>
      </Shelves>

      <section className="wrap grid items-center gap-x-6 gap-y-10 pt-gap md:grid-cols-2" aria-labelledby="downloads-h">
        <div>
          <h2 id="downloads-h" className="text-title text-white">The next episodes are already downloaded.</h2>
          <p className="mt-3.5 text-lead">Choose how many episodes of a show to keep, and Kinofin fetches the next ones over Wi-Fi. It can remove each one after you’ve watched it. They play with no connection at all.</p>
        </div>
        {/* The half of the screen that the words are about, large enough to read. */}
        <div className="aspect-[1206/1680] min-h-0 max-w-[30rem] overflow-hidden px-1 mask-b-from-94% md:order-first">
          <Phone src={show} alt="A show’s downloads on an iPhone: two episodes saved, one coming in, and Keep Unwatched Episodes set to Next 3" sizes="(max-width: 520px) 90vw, 480px" />
        </div>
      </section>

      {/* The other way round from the section above it. */}
      <section className="wrap grid items-center gap-x-6 gap-y-10 pt-gap md:grid-cols-2" aria-labelledby="requests-h">
        <div>
          <h2 id="requests-h" className="text-title text-white">Request films you don’t have.</h2>
          <p className="mt-3.5 max-w-[36rem] text-lead">Connect Seerr to ask for films and shows where you’d look for them, and see when they’ll be ready to watch.</p>
        </div>
        <div className="aspect-[1206/1680] min-h-0 w-full max-w-[30rem] overflow-hidden px-1 mask-b-from-94% md:justify-self-end">
          <Phone src={requests} alt="Requests on an iPhone: three films downloading, with when each will be ready, and two waiting" sizes="(max-width: 520px) 90vw, 480px" />
        </div>
      </section>

      <section className="wrap grid gap-x-6 gap-y-10 pt-gap lg:grid-cols-[1fr_2fr]" aria-labelledby="more-h">
        <h2 id="more-h" className="text-title text-white">Also in Kinofin.</h2>
        <dl className="grid gap-x-6 gap-y-8 sm:grid-cols-2 lg:pt-3">
          {more.map(([icon, name, detail]) => (
            <div key={name} className="relative pl-10">
              <dt className="text-copy text-white"><Icon name={icon} className="absolute left-0 top-0.5 size-6" />{name}</dt>
              <dd className="mt-0.5 max-w-[34ch] text-base text-muted">{detail}</dd>
            </div>
          ))}
        </dl>
      </section>

      <Questions />

      <section className="wrap flex flex-col items-start pb-gap pt-gap" aria-labelledby="download-h">
        <h2 id="download-h" className="text-title text-white">Get Kinofin. <span className="text-muted max-sm:block">It’s free forever.</span></h2>
        <p className="mt-3.5 mb-8 max-w-[38rem] text-lead">For iPhone and iPad. The Mac app is coming soon. No subscription, Kinofin account, ads or tracking.</p>
        <Button href="/download">Download</Button>
      </section>
    </>
  );
}
