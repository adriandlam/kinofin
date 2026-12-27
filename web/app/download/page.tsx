import Link from "next/link";
import { Button } from "@/components/Button";
import { Device, Icon } from "@/components/Icon";
import { releases, VERSION } from "@/lib/changelog";
import { JELLYFIN, MAC, SOON, TESTFLIGHT } from "@/lib/links";
import { meta } from "@/lib/meta";
import { published } from "@/lib/releases";

export const metadata = meta(
  "Download Kinofin, a free Jellyfin client",
  "Download Kinofin for Mac, iPhone and iPad: a free, open-source Jellyfin client.",
  "/download",
);

const dateFormat = new Intl.DateTimeFormat("en-US", { dateStyle: "long", timeZone: "UTC" });

export default async function Download() {
  const release = await published(releases, MAC);
  return (
    <article className="wrap flex min-h-[calc(100dvh-5.5rem)] flex-col items-center justify-center pb-20 pt-28 text-center" aria-labelledby="page-h">
      <h1 id="page-h" className="text-title tracking-normal text-white"><span className="sr-only">Kinofin </span>{release?.version ?? VERSION}</h1>
      {release?.date && <p className="mt-3.5">{dateFormat.format(new Date(release.date))}</p>}
      <Link href="/releases" className="group mt-1 flex min-h-11 items-center gap-1.5 text-white transition-opacity duration-150 hover:opacity-70">What’s new <Icon name="arrow" className="size-4 transition-transform duration-150 ease-out motion-safe:group-hover:translate-x-1" /></Link>
      <div className="mt-8 grid w-full max-w-[44rem] gap-x-6 gap-y-12 rounded-[1.75rem] bg-white/5 px-6 py-10 sm:grid-cols-2">
        <Way mac name="Mac" get={release ? <Button href={MAC}>Download</Button> : <p className="text-muted">Coming soon</p>}>Requires macOS&nbsp;26 or later and Apple silicon</Way>
        <Way name="iPhone and iPad" get={TESTFLIGHT ? <Button href={TESTFLIGHT}>Join TestFlight</Button> : <p className="text-muted">{SOON}</p>}>Requires iOS&nbsp;26 or iPadOS&nbsp;26 or later</Way>
      </div>
      <p className="mt-6 text-sm text-muted">Your server needs Jellyfin&nbsp;{JELLYFIN} or later.</p>
      {TESTFLIGHT && <p className="mt-2 text-sm text-muted">There is room for 100 people for now.</p>}
    </article>
  );
}

/** One way to install it. The one for the device in the visitor's hand comes first. */
function Way({ mac = false, name, get, children }: { mac?: boolean; name: string; get: React.ReactNode; children: React.ReactNode }) {
  return (
    <section className={`flex flex-col items-center ${mac ? "" : "touch:order-first"}`} aria-label={name}>
      <Device mac={mac} className="size-10 text-white" />
      <h2 className="mt-3 text-name text-white">{name}</h2>
      <p className="mt-1 text-sm text-balance text-muted">{children}</p>
      <div className="mt-6 flex min-h-12 items-center sm:mt-auto sm:pt-6">{get}</div>
    </section>
  );
}
