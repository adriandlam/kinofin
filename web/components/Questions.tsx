import Link from "next/link";
import { SUPPORT_EMAIL } from "@/lib/contact";
import { GITHUB } from "@/lib/links";

const link = "text-white transition-opacity duration-150 hover:opacity-70";

const questions: [string, React.ReactNode][] = [
  // Checked against Swiftfin 1.7.2 and Infuse 8.5.13 on 21 December 2026. Both change often: look again before relying on it.
  ["How is it different from Swiftfin or Infuse?", <>
    <p>Swiftfin is free too, and comes from the Jellyfin project. It has no downloads yet, and shows one server at a time.</p>
    <p>Infuse also plays from Plex, Emby and network drives. It charges for Dolby Vision, AirPlay and lossless sound.</p>
    <p>Kinofin is free and shows all your servers as one library. Unlike them, it’s only in English and has no Apple TV app or lossless sound in HDR films.</p>
  </>],
  ["Which formats does it play?", <p>HEVC, H.264, AV1 and VP9, with HDR10, HLG and Dolby Vision in HEVC. Dolby Vision profile 7, from 4K Blu-ray copies, plays as HDR10. TrueHD, DTS and FLAC sound. For now it’s converted to Dolby Digital Plus 5.1 in HDR films, and usually on a Mac. ASS, SRT and PGS subtitles. For now styled ones turn plain in HDR films.</p>],
  ["Is there an Apple TV app?", <p>No. Kinofin is for iPhone, iPad and Mac, and you can AirPlay from them to a TV, though your server may convert the film for that.</p>],
  ["What doesn’t it do?", <p>It doesn’t record live TV. No music, audiobooks, SyncPlay or Chromecast, and no Plex or Emby. For now it’s in English only and dark only. The <Link href={`${GITHUB}/blob/main/docs/roadmap.md`} className={link}>roadmap</Link> has what’s planned.</p>],
];

/** Native disclosure: they open and close apart from each other, and all of it is there without scripts. */
export function Questions() {
  return (
    <section id="questions" className="wrap grid gap-x-6 gap-y-6 pt-gap lg:grid-cols-2" aria-labelledby="questions-h">
      <div>
        <h2 id="questions-h" className="text-title text-white">Questions.</h2>
        <p className="mt-3.5 text-lead">Something else? <Link href={`${GITHUB}/blob/main/docs/using-kinofin.md`} className={link}>Using Kinofin</Link> covers signing in and most settings, or write to <a href={`mailto:${SUPPORT_EMAIL}`} className={link}>{SUPPORT_EMAIL}</a>.</p>
      </div>
      <div className="-mt-4 lg:mt-0">
        {questions.map(([question, reply], i) => (
          <details key={question} open={i === 0} className="answer group">
            <summary className="flex cursor-pointer list-none items-center justify-between gap-6 py-4 text-lead text-muted transition-colors duration-150 hover:text-white group-open:text-white [&::-webkit-details-marker]:hidden">
              {question}
              <svg aria-hidden viewBox="0 0 20 20" className="size-5 shrink-0 stroke-current transition-transform duration-300 ease-glide group-open:rotate-45 motion-reduce:transition-none"><path d="M10 3v14M3 10h14" strokeWidth="1.5" strokeLinecap="round" /></svg>
            </summary>
            <div className="grid gap-3 pb-6 pr-11">{reply}</div>
          </details>
        ))}
      </div>
    </section>
  );
}
