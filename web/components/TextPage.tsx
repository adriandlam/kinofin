import type { ReactNode } from "react";

/** A page of text: its title stays beside what you read on a wide screen, and sits above it on a narrow one. */
export function TextPage({ title, lead, aside, children }: { title: string; lead?: string; aside?: ReactNode; children: ReactNode }) {
  return (
    <article className="wrap grid gap-x-16 gap-y-16 pb-32 pt-36 md:pb-48 md:pt-44 lg:grid-cols-[minmax(0,1fr)_minmax(0,2fr)]" aria-labelledby="page-h">
      <div className="lg:sticky lg:top-44 lg:self-start">
        <h1 id="page-h" className="text-title text-white">{title}</h1>
        {lead && <p className="mt-5 max-w-[34ch] text-lg leading-snug">{lead}</p>}
        {aside && <div className="mt-8">{aside}</div>}
      </div>
      <div className="prose max-w-[68ch] lg:pt-3">{children}</div>
    </article>
  );
}
