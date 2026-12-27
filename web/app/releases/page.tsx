import { Fragment } from "react";
import { TextPage } from "@/components/TextPage";
import { releases, VERSION } from "@/lib/changelog";
import { GITHUB, TESTFLIGHT } from "@/lib/links";
import { meta } from "@/lib/meta";

export const metadata = meta(
  "Kinofin releases: what’s new in the Jellyfin client",
  "Release notes for Kinofin, the free Jellyfin client for iPhone, iPad and Mac: what each version adds, changes and fixes.",
  "/releases",
);

const dateFormat = new Intl.DateTimeFormat("en-US", { dateStyle: "medium", timeZone: "UTC" });

function inline(text: string) {
  return text.split(/(`[^`]+`)/).map((part, i) =>
    i % 2 ? <code key={i}>{part.slice(1, -1)}</code> : part,
  );
}

/** "(#24; thanks octocat)", each a link. */
function Credits({ credits }: { credits: string[] }) {
  const pulls = credits.filter(credit => credit.startsWith("#"));
  const people = credits.filter(credit => credit.startsWith("@"));
  const links = (list: string[], base: string, skip: number) => list.map((credit, i) => (
    <Fragment key={credit}>{i > 0 && ", "}<a href={base + credit.slice(1)}>{credit.slice(skip)}</a></Fragment>
  ));
  return (
    <span className={`text-muted ${credits.length < 3 ? "whitespace-nowrap" : ""}`}>
      ({links(pulls, `${GITHUB}/pull/`, 0)}
      {people.length > 0 && <>{pulls.length > 0 && "; "}thanks {links(people, "https://github.com/", 1)}</>})
    </span>
  );
}

export default function Releases() {
  const versions = releases.filter(release => release.date);
  return (
    <TextPage
      title="Releases"
      lead={versions.length ? undefined : TESTFLIGHT ? "The first beta is on TestFlight for iPhone and iPad. The Mac app comes next." : "The first beta is on its way."}
      aside={versions.length > 0 && (
        <nav aria-label="Versions" className="flex flex-wrap gap-x-6 lg:flex-col">
          {versions.map(({ version, id }) => (
            <a key={id} href={`#${id}`} className="flex min-h-11 items-center text-muted transition-colors duration-150 hover:text-white lg:min-h-8">{version}</a>
          ))}
        </nav>
      )}
    >
      {releases.map(({ version, id, date, summary, groups }) => (
        <section key={id} id={id} aria-labelledby={`${id}-h`}>
          <div className="flex items-baseline justify-between gap-6">
            <h2 id={`${id}-h`}>{date ? version : versions.length ? "Next" : VERSION}</h2>
            {date && <time dateTime={date} className="mt-0! text-muted">{dateFormat.format(new Date(date))}</time>}
          </div>
          {summary && <p className="mt-5!">{inline(summary)}</p>}
          <div className="mt-7! grid gap-y-6 sm:grid-cols-[6.5rem_minmax(0,1fr)] sm:gap-x-8 sm:gap-y-5">
            {groups.map(({ title, entries }) => (
              <div className="sm:col-span-2 sm:grid sm:grid-cols-subgrid" key={title}>
                <h3 className="leading-[1.6]!">{inline(title)}</h3>
                <ul className="mt-1! sm:mt-0!">
                  {entries.map(({ text, credits }, index) => (
                    <li key={index}>{inline(text)}{credits.length > 0 && <>{" "}<Credits credits={credits} /></>}</li>
                  ))}
                </ul>
              </div>
            ))}
          </div>
        </section>
      ))}
    </TextPage>
  );
}
