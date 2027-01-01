# Using Kinofin

## Signing in

When you add a server, Kinofin lists the Jellyfin servers on your local network. Choose yours, or enter its address. If
yours runs in Docker and isn't on the list, publish its port 7359/udp. If Jellyfin has a Base URL, such as `/jellyfin`,
you can leave it out of the address, unless another site answers there without it.

Kinofin signs in with a password, with Quick Connect or through the Jellyfin SSO plugin.

With the SSO plugin, the sign-in page also offers your provider, such as Pocket ID. Some servers need two pages: sign in
on the first and close it, then choose Authorize on the second. If you run the server, leave Quick Connect on, because
those servers need it, and have your provider allow the plugin's return address for every address people sign in at.

### Behind a login proxy

Kinofin can't use the login page that Cloudflare Access, Authelia and others put in front of a server. It can send
the headers that let it through. Type the server's https address first: when the login proxy answers, a form for Custom
Headers comes up below it. With Cloudflare:

1. In Zero Trust, make a service token.
2. Give your server's application a policy with the action Service Auth for that token.
3. Paste the two lines Cloudflare shows you into either field of the form. They sort themselves into place.

Jellyfin's own sign-in uses the `Authorization` header, so the proxy has to read another one. With Authelia:

1. Give the endpoint that guards your server the strategy `HeaderProxyAuthorization` in place of `HeaderAuthorization`.
   With nginx it is `HeaderAuthRequestProxyAuthorization`.
2. Choose a user whose access rule asks for one factor.
3. Add the header `Proxy-Authorization`. Its value is `Basic`, a space and what this prints:

```sh
printf '%s' '<name>:<password>' | base64
```

The headers are kept in the keychain and go to that server only, over https. Settings › Servers has them if they
change.

### With a certificate of its own

Kinofin asks before it trusts a certificate that no authority signed. To be sure it is yours, compare the SHA-256 it
shows with the server's:

```sh
openssl x509 -in <certificate> -noout -fingerprint -sha256
```

It trusts that one certificate at that one address. When the certificate changes, the server's row in Settings › Servers
says so, with a button to review the new one.

From a server with either, AirPlay plays only the sound, and on the Mac a title can't be opened in another player.
Seerr behind a login proxy doesn't work yet.

## Links and Shortcuts

Kinofin opens `kinofin://` links from Shortcuts, Home Assistant and other apps.

- `kinofin://item/<serverID>/<itemID>` opens the title's page (an episode opens its show, a channel opens Live TV).
- `kinofin://play/<serverID>/<itemID>` opens the title's page too, so that a web page can't start playback. To play it,
  use the Play action in Shortcuts.

The IDs are Jellyfin's, percent-encoded.

Shortcuts and Siri also get actions of their own. Play and Open find a title by name, Resume Watching plays the first
title in Continue Watching and, on iPhone and iPad, Pause pauses a device you control.

## Home and libraries

Settings › Home chooses Home's rows and their order. You can add a library, a collection, a genre or one of your Trakt
lists as a row, and leave out what you've watched from Recently Added.

When a server has more than one library of movies and one of TV shows, Library (the sidebar on the Mac) has a Libraries
row. It lists each server's libraries in the server's order and opens them one at a time, home videos by folder. A title
you open there plays from that server when it can. Kinofin plays video only, so music and audiobook libraries are named
at the end of that page and not listed.

Settings › Libraries hides a library. Its titles leave Home, the library pages, search and Explore, and stay on the
server. Continue Watching keeps what you started. On the Mac it also turns the sidebar's rows on and off.

Each person using Kinofin has their own choices, and their own Trakt account. Seerr is shared by everyone on the device.
Signing somebody out of their last server signs them out of Trakt too. When the last person is signed out, so is Seerr.

During the beta, only invited people can sign in to Trakt.

A free Trakt account connects to two apps at a time, beside Trakt's own. If there is no room for Kinofin, disconnect one
under [Connected Apps](https://app.trakt.tv/settings/apps/connected) in Trakt's settings.

With no server in reach, Home, Movies, TV Shows and Favorites show what is downloaded, Home with what you've started
first. They go back to normal by themselves once a server answers. A page that is open when the connection goes keeps its
titles, faded, until you open it again or refresh it. With only one of several servers away, its titles stay too.

To see the other titles, turn off Downloaded Only in the page's sort menu. The page of a movie or show you have opened
before is there to read, with its cast, its pictures and every episode. Only what is downloaded plays. Clear, beside the
artwork cache's size in Settings, removes these pages too. Signing out of a server removes those you opened there.

## Live TV

Library (the sidebar on the Mac) has a Live TV row once a server has a tuner and your account may watch it. It lists the
channels with what is on now and next, and a click or tap plays one. Tuners, channels and the guide are set up in
Jellyfin, under Dashboard › Live TV. Without a guide there, Kinofin shows the channels' names alone.

Channels keep the server's order. The groups of an M3U list aren't shown, so add the channels you watch to your favorites:
they stand at the top. Hold a channel or swipe it to the left on iPhone and iPad. On the Mac, click the heart in its row.

A paused channel goes on where it was, and Go to Live returns to the broadcast. The channel is closed, so that its tuner
is free, after 30 minutes paused, when you leave Kinofin on iPhone or iPad with it paused, and when the Mac goes to
sleep. Play opens it again, live.

## A title's page

The line under Play says what will play: the copy, its sound, its subtitles and when it will be over. Choose another
there before you press Play. Choosing starts nothing. A copy you choose is for that movie or episode. A language you
choose becomes the default, as one chosen in the player does, and a show keeps its own. With one copy, one soundtrack and
no subtitles there is nothing to choose, and the line says only when it will be over.

To play everything from one server, use Play From in Settings, under Playback on iPhone and iPad and under Servers on
the Mac.

A show's More menu marks the season on screen as watched or unwatched. On the Mac, a right click on the season does too.
An episode's menu can mark everything up to it as watched. To undo either, shake the iPhone, press ⌘Z on an iPad's
keyboard or use the card on the Mac: every place and date comes back, except where you have played an episode since. A
server that is away gets the change when it answers, if you have opened this page with it there before.

## Playback notes

Settings › Playback › Quality plays the original by default and lets you set a limit. Jellyfin sends one stream
at a fixed bitrate. Kinofin measures what each server delivers during steady playback. When playback keeps stopping to
load, it switches to a lighter stream by itself, unless you picked a quality in the player. The Mac app also offers a
lighter stream at the start, when a title needs more than that server has been delivering.
Playback Info (⌘I on the Mac) names the player and shows how Jellyfin delivers the title. Direct Play uses the original
file, Direct Stream repackages it, and Transcoding converts it. On the Mac you can also see the measured rate.

The Player setting (Settings › Playback › Player) is on the Mac only; on iPhone and iPad, Kinofin picks the player
for each title. With it on Automatic, HDR copies and playback with a quality limit use AVPlayer.
An HDR copy in HEVC keeps its picture, but for now the server converts its TrueHD or DTS sound to Dolby Digital Plus
5.1 and its styled subtitles to plain text.
On the Mac, Picture in Picture and AirPlay video require AVPlayer, and mpv plays audio through the system output.
mpv also uses much more power than AVPlayer on 4K HDR because it tone-maps and scales in its own shaders.

A downloaded title plays from its file, with or without a connection. Where you stop reaches the server the next time it
answers. The exception is an HDR film that only mpv can open, such as most 4K MKV files: it plays from the server while
that answers, because HDR may not look right in mpv. Play it from Downloads to use the file anyway.

With no server in reach you can still download a movie whose page you have opened before: it waits, and starts when
Kinofin next sees its server, not while the app is closed. Download Next, in the menu of a download that waits, puts it
before the others from the same server.

With Wi-Fi Only on, an iPhone or iPad fetches what comes through a VPN such as Tailscale only while Kinofin runs: iOS
doesn't notice when a VPN moves from Wi-Fi to cellular.

Settings › Downloads can set a storage limit. Nothing is deleted for it. At the limit a new download waits on the Mac.
iPhone and iPad say that the limit is reached and don't add it; only the next episodes of a show you keep wait there.

On the Mac, Open With in a title's menu hands it to another player. The address that player gets has your sign-in in it,
so don't share it. A TV gets such an address through AirPlay, because it fetches the movie from your server itself. Use
TVs you trust.

Night Audio plays everything in stereo and evens out Dolby Digital sound. Volume Boost plays at 150% or 200%. Both are in
Settings, under Playback on the Mac and Audio & Subtitles on iPhone and iPad. They play SDR titles with mpv; HDR titles
and those the server converts don't change.

## Playing on another device

On iPhone and iPad, Play On at the top of Home lists the other devices your account is signed in on: Macs and iPads with
Kinofin, and Jellyfin's own app on a TV or in a browser. The app has to be open there. What you play next starts on the
device you choose, and the iPhone or iPad in your hand is its remote.

A Mac or iPad can be chosen while Allow Other Devices to Control Kinofin is on in its settings.

## Command bar

On the Mac, ⌘K opens the command bar. Type to find a title, or to run an action such as Resume, Mark as Watched or
Copy Diagnostics.

On the Mac and on an iPad with a keyboard, ⌘R asks your servers for the page on screen again.

## Updates on the Mac

The second time you open it, Kinofin asks whether to look for new versions by itself. Settings › General changes the
answer, and Kinofin › Check for Updates… looks right away. New versions come from GitHub, and Kinofin installs one only
when it carries the project's own signature.

## Diagnostics

Use Help › Copy Diagnostics on the Mac or Settings › About Kinofin › Share Diagnostics on iPhone and iPad. Send
Feedback, next to it on both, starts an email to support@kinofin.com with the report attached, or in the email's text
when you use another app than Mail. When a title can't play and Try Again fails too, Share Diagnostics is beside Try
Again. When you add a server, it comes up under the message once an address or a sign-in has failed a second time. A
wrong password doesn't count.

The report has the app and system versions, your device's model, each server's Jellyfin version, how the last title
played or why it couldn't, what its picture is (size, HDR, bit rate), and recent errors. It doesn't say which title it
was. Kinofin takes out server names, addresses and tokens, but read it before you post it. It leaves your device only
when you send it yourself, or when Send Feedback opens the email on a mail site such as Gmail: the site then has the
text as soon as the draft opens.

After a crash, Kinofin asks whether to send a report. If you send one, it goes by email to support@kinofin.com.
