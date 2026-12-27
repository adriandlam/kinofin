import { TextPage } from "@/components/TextPage";
import { meta } from "@/lib/meta";

export const metadata = {
  ...meta("Kinofin: film credits", "Sources and licences for the open movies, posters and stills shown on Kinofin’s site.", "/credits"),
  robots: { index: false },
};

const films = [
  ["Spring", "Spring - Blender Open Movie.webm", "BY", "4.0"],
  ["Charge (poster)", "Charge-movie poster.jpg", "BY", "4.0"],
  ["Charge (still)", "Charge - Blender Open Movie-full movie.webm", "BY", "4.0"],
  ["Sprite Fright (poster)", "Sprite Fright-movie poster.jpg", "BY", "4.0"],
  ["Sprite Fright (still)", "Sprite Fright - Blender Open Movie-full movie.webm", "BY", "4.0"],
  ["Wing It!", "WING IT! - Blender Open Movie-full movie.webm", "BY", "4.0"],
  ["Sintel (poster)", "Sintel poster.jpg", "BY", "3.0"],
  ["Sintel (still)", "Sintel movie 4K.webm", "BY", "3.0"],
  ["Cosmos Laundromat (poster)", "CosmosLaundromatPoster.jpg", "BY", "4.0"],
  ["Cosmos Laundromat (still of the laundromat)", "CosmosLaundromat-final-scene.jpg", "BY-SA", "4.0"],
  ["Cosmos Laundromat (still of the coast)", "Cosmos Laundromat - First Cycle - Official Blender Foundation release.webm", "BY-SA", "3.0"],
  ["Caminandes: Llama Drama (poster and still), by Pablo Vazquez, Beorn Leonard and Francesco Siddi, music and sound by Jan Morgenstern", "Caminandes- Llama Drama - Short Movie.ogv", "BY", "3.0"],
  ["Caminandes: Gran Dillama (poster)", "https://studio.blender.org/projects/caminandes-2/gallery/?asset=2351", "BY", "4.0"],
  ["Caminandes: Gran Dillama (still and profile picture), by Francesco Siddi and Pablo Vazquez", "Caminandes gran dillama.png", "BY", "3.0"],
  ["Caminandes: Llamigos (poster)", "https://studio.blender.org/projects/caminandes-3/565a2915c379cf1d289d3308/?asset=2436", "BY", "4.0"],
  ["Caminandes: Llamigos (cover picture)", "Blender Foundation - Caminandes - Episode 3 - Llamigos - Cover thumbnail.png", "BY", "4.0"],
  ["Big Buck Bunny", "Big_buck_bunny_poster_big.jpg", "BY", "3.0"],
  ["Tears of Steel", "Tears of Steel in 4k - Official Blender Foundation release.webm", "BY", "3.0"],
  ["Coffee Run", "Coffee Run - Blender Open Movie-full movie.webm", "BY", "4.0"],
] as const;

export default function Credits() {
  return (
    <TextPage title="Film credits" lead="The films are by Blender Studio / Blender Foundation unless the list names others. The pictures were cropped for this site.">
      <ul>
        {films.map(([title, file, licence, version]) => (
          <li key={file}>
            <a href={file.startsWith("https:") ? file : `https://commons.wikimedia.org/wiki/File:${file.replaceAll(" ", "_")}`}>{title}</a>,{" "}
            <a href={`https://creativecommons.org/licenses/${licence.toLowerCase()}/${version}/`}>CC {licence} {version}</a>
          </li>
        ))}
      </ul>
      <p>The Llama Drama poster is a frame of the film with the Caminandes logo added. The Llamigos poster has more sky than the original and leaves out the line at its top.</p>
      <p>Kinofin is an independent project, not affiliated with or endorsed by Jellyfin, Seerr, Trakt, TMDB or Apple.</p>
      <p>Kinofin uses Trakt but is not endorsed or certified by Trakt.</p>
    </TextPage>
  );
}
