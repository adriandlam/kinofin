import { TextPage } from "@/components/TextPage";
import { SUPPORT_EMAIL } from "@/lib/contact";
import { meta } from "@/lib/meta";

export const metadata = meta(
  "Kinofin privacy: no account, no analytics, no tracking",
  "Kinofin has no account and no analytics. It talks to the Jellyfin, Seerr and Trakt services you connect, your own iCloud, and GitHub for updates on a Mac, and keeps your sign-ins and downloads on your device.",
  "/privacy",
);

export default function Privacy() {
  return (
    <TextPage
      title="Privacy"
      lead="Kinofin has no account, no analytics and no tracking. What you do in it stays between your devices and the services you connect."
      aside={<p className="text-sm text-muted">Last updated 1 January 2027.</p>}
    >
      <section aria-labelledby="collect-h">
        <h2 id="collect-h">What we collect</h2>
        <p>Nothing, apart from what TestFlight sends us while you test the beta (see Feedback and crash reports below) and what you write to us yourself. There is no Kinofin account, and the app sends nothing to us. The app holds no analytics, advertising or tracking code, and it never reads your device’s advertising identifier.</p>
        <p>In some places, such as California and Texas, the law has every app ask for an age range. There, Kinofin asks your iPhone or iPad for yours once, when you first open it. It doesn’t use the answer, keep it or send it anywhere.</p>
      </section>

      <section aria-labelledby="goes-h">
        <h2 id="goes-h">Where your data goes</h2>
        <p>Only to the services you connect yourself, a TV you pick for AirPlay, your own iCloud and, for updates on a Mac, GitHub:</p>
        <ul>
          <li><strong>Your Jellyfin servers.</strong> Each server you sign in to gets your sign-in, what you browse and play, your progress and your device’s name, as with any Jellyfin app. The server’s owner can see them. If its address starts with http instead of https, the connection isn’t encrypted.</li>
          <li><strong>Your local network.</strong> Kinofin connects to the servers you have at home, which is why your device asks for local network access. While you add a server, it also asks the devices on your network whether they are Jellyfin servers, so that it can list them.</li>
          <li><strong>Seerr, if you connect it.</strong> Your Overseerr or Jellyseerr server gets your sign-in, your searches, your requests and which titles Kinofin looks up there, such as for a score when you open one. Posters and backdrops for its titles load from TMDB’s image server, image.tmdb.org.</li>
          <li><strong>Trakt, if you connect it.</strong> You sign in on trakt.tv, which sends you back to the app, in some versions through kinofin.com. Our site passes the answer on and keeps nothing, but its host’s logs can then show your IP address and a one-time code that only your device can use. Kinofin tells Trakt what you watch and how far you get, so it goes into your Trakt history, and it reads your watchlist, ratings and lists. It also asks Trakt for the scores of titles you open and of those Home features. It changes your watchlist and ratings when you do in the app. Trakt’s posters load from Trakt. To stop it, sign out of Trakt in Settings, Integrations.</li>
          <li><strong>AirPlay.</strong> When you play a title from your server on a TV with AirPlay, the TV fetches it from the server itself, so it gets an address with your sign-in in it. Use TVs you trust. On a Mac, a player you choose in Open With gets such an address too.</li>
          <li><strong>iCloud, on iPhone and iPad.</strong> Settings you would want the same everywhere, such as languages, subtitle style, skipping and the rows on Home, sync between your devices through your own iCloud account. That includes the names of the libraries, collections, genres and Trakt lists you add to Home, and which libraries you hide, but never your sign-ins, your servers’ addresses or what you watch. We can’t see any of it. To stop it, turn Kinofin off in your device’s iCloud settings.</li>
          <li><strong>GitHub, for updates on a Mac.</strong> Kinofin asks whether it may look for new versions by itself, and you can change that in Settings, General. If you say yes, or choose Check for Updates, it gets the news about the latest version, and the new app if you want it, from GitHub. GitHub sees your IP address and which version you have, and nothing about your servers or what you watch.</li>
          <li><strong>Trailers.</strong> A trailer that isn’t on your server opens its link, usually on YouTube, only when you choose to play it.</li>
        </ul>
      </section>

      <section aria-labelledby="device-h">
        <h2 id="device-h">What stays on your device</h2>
        <p>Your downloads, the pages and pictures of titles you’ve looked at, the settings that belong to one device, such as streaming and download quality, and what Kinofin has measured about each server’s connection stay in the app’s storage on your device. On a Mac, all your settings do. If you back up your iPhone or iPad, the backup includes the app’s settings, your server list, and the lists of your movies and shows with what you’ve watched, but not your downloads. Your titles can also be found in your iPhone’s or iPad’s own search. You can turn that off for Kinofin in iOS Settings.</p>
        <p>Kinofin doesn’t keep your passwords. The sign-in tokens it gets from Jellyfin, Seerr and Trakt, or the Seerr API key you enter, are kept in the keychain for this device only. So are the headers you give it for a login proxy, which can hold a password, and they go to that server only. None of these sync through iCloud, and on iPhone and iPad they never move to another device, apart from what AirPlay gives the TV. On a Mac they are in your login keychain, which moves with a migration or a backup. While a download is paused on iPhone or iPad, iOS keeps a copy of that server’s sign-in with it, in the app’s own storage.</p>
        <p>Signing out deletes the sign-in and the pages kept with it, and a server’s headers once nobody on the device is signed in to it. Signing out of your last server signs you out of Trakt too, and Seerr, which everyone on the device shares, is disconnected when the last person signs out. On iPhone and iPad, deleting the app deletes its downloads and the settings on that device. iOS keeps an app’s sign-ins when you delete it, so sign out first to be rid of them; Kinofin clears any that are left if you install it again. Your Jellyfin server, Seerr and Trakt keep what they already have.</p>
      </section>

      <section aria-labelledby="diag-h">
        <h2 id="diag-h">Feedback and crash reports</h2>
        <p>The app sends us nothing by itself. After a crash, Kinofin asks once whether you want to email us the report. Send Feedback starts an email from your own account, and you can read or remove the report in it before it goes. If that email opens on a mail site such as Gmail, the site has the report as soon as the draft opens.</p>
        <p>If you test the beta through TestFlight, Apple sends us crash logs and some usage data, such as your device’s model, language and system version, which version of Kinofin you have and how often you open it. TestFlight has no switch for this. If you join through our public link, we don’t see your name or email address, unless you add it to your feedback. To stop all of it, choose Stop Testing in the TestFlight app.</p>
        <p>Copy Diagnostics on a Mac (in the Help menu) and Share Diagnostics on iPhone and iPad (in Settings, About Kinofin) make a plain text report you can read first. It says which device and versions you have, how the last title played and what went wrong. It leaves out the title, server addresses and sign-ins, and it goes only where you send it. When a title can’t play or a server can’t be added, and trying again fails too, Share Diagnostics is there as well.</p>
      </section>

      <section aria-labelledby="write-h">
        <h2 id="write-h">If you write to us</h2>
        <p>We get your email address and what you send. Cloudflare forwards the mail to our mailbox. We use it to answer you and to fix the problem, and delete it if you ask. What you post on GitHub is public.</p>
      </section>

      <section aria-labelledby="site-h">
        <h2 id="site-h">This website</h2>
        <p>This site sets no cookies and runs no analytics. Its host, Vercel, keeps standard server logs.</p>
      </section>

      <section aria-labelledby="contact-h">
        <h2 id="contact-h">Changes and contact</h2>
        <p>If anything here changes, the new text goes on this page with a new date. Questions about privacy go to <a href={`mailto:${SUPPORT_EMAIL}`}>{SUPPORT_EMAIL}</a>.</p>
      </section>
    </TextPage>
  );
}
