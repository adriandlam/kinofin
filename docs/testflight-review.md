# TestFlight texts

What to paste into App Store Connect for the external TestFlight group. Keep the wording in step with README.md.

## Beta App Description

Kinofin is a native Jellyfin client for iPhone and iPad. Sign in to one or more Jellyfin servers and browse them as
one library. Play with Apple's player, or with mpv for files the server would otherwise convert. Download movies and
episodes for offline viewing, request titles through Seerr, and control Kinofin on an iPad from your iPhone.

Requires iOS 26 or iPadOS 26 and a Jellyfin server running 10.10 or later. Seerr is optional. Signing in to Trakt works
for invited people only so far.

Kinofin is free software under the GNU GPL. Its source code is at https://github.com/adriandlam/kinofin. You may talk
about this beta and share pictures of it.

Kinofin uses Trakt but is not endorsed or certified by Trakt.

## Feedback Email

support@kinofin.com

## What to Test

Three things help most. TestFlight doesn't tell us who wrote, so leave your email if you want an answer.

- Sign in to your Jellyfin server while you are at home, where Kinofin lists the servers on your network, and play a
  film. If the server can't be added, Share Diagnostics comes up under the message the second time: send us that, and
  say whether the server runs in Docker.
- Download two episodes, turn on airplane mode and play one.
- AirPlay to a TV. We have hardly tried it: say which TV you have and how it went.

If you have more time:

- Sign in from away from home. If your server is behind a login page such as Cloudflare Access or Authelia, or has a
  certificate of its own, play something from there. We have only tried this against a stand-in.
- If you have Jellyfin's own app on a TV, open it, choose that TV under Play On in Kinofin and play something. We have
  only tried this with Jellyfin in a browser: say which TV you have and how it went.
- Subtitles, audio tracks and Picture in Picture, in a movie and in an episode.
- Without a connection, download a movie whose page you opened before: it should come in once you are back online.
- With a VPN such as Tailscale on, Wi-Fi Only downloads go on only while Kinofin runs. Leave Wi-Fi while one comes in: it
  should wait until you are back.
- If you have an older iPhone or iPad, such as an iPhone 11, use it and say whether Kinofin keeps up.
- If your server has live TV, open Live TV in Library and watch a channel. We have only tried it with a pretend tuner:
  say which tuner or channel list you have, and whether the tuner is free again once you close the channel.
- If you use Seerr, connect it in Settings and request a title.
- Report anything that crashes, freezes or looks wrong: in TestFlight, open Kinofin and tap Send Beta Feedback.
  Playback Info (in the player's More menu) helps, and so does Settings › About Kinofin › Share Diagnostics. You can
  also write to support@kinofin.com.

Subtitles are off until you choose some. Kinofin then remembers the language.

Not in this beta: the Mac app, music, recording TV, Chromecast and languages other than English. Signing in to Trakt
works for invited people only so far. A film split into two files plays only the first.

## Beta App Review Information

Kinofin connects only to servers the tester adds. To review it, choose Continue on the first screen. Kinofin then looks
for Jellyfin servers on the local network, so iOS asks whether it may, and either answer will do. Choose Enter an Address
Instead (that page also opens by itself when no server is found) and add the Jellyfin project's public demo server, then
sign in with its demo account. It holds a few films and a show that are free to share. Everybody who tries Jellyfin uses
this account: Continue Watching holds what others began, and while somebody is watching, a bar above the tabs shows their
player, because Kinofin can control the other players of an account.

- Server address: https://demo.jellyfin.org/stable
- Username: demo, with an empty password (if App Store Connect wants one, write "none, leave it empty")
- Contact: support@kinofin.com

The demo account isn't allowed to download, so Kinofin offers no downloads there. The demo server starts over every day
at 6:00 Eastern Time.

Notes for the reviewer: there is no account to create and no payment. The app sends nothing to Kinofin; it talks to the
Jellyfin server you add, and to Seerr or Trakt only if you sign in to them, and syncs settings through your own iCloud
account. Signing in to Trakt happens on trakt.tv. Until Trakt approves Kinofin it works for invited people only, so
please skip it. The pictures of titles in Seerr load from TMDB's image server. Downloads come only from the Jellyfin
server you signed in to and stay in the app: it has no way to export or share them, and deleting the app deletes them.
A Seerr request asks the owner of your own Seerr server for a title; the app fetches nothing for it.

Live TV shows the channels of a tuner or channel list that the owner of the Jellyfin server has set up there. Kinofin
brings no channels and has no place to add any. The demo server has none, so Live TV doesn't appear with it.

Where the law has every app ask for an age range, such as in California and Texas, Kinofin asks for it once through
Apple's Declared Age Range. It doesn't use, keep or send the answer.

People run their own servers, most of them at home at an address without https, so the app allows plain http and asks for
the local network, to list the servers there while one is being added and to connect to them. The audio background mode
plays a film's sound on behind the Lock Screen and in Picture in Picture. The processing mode shows the progress of
downloads somebody started while the app is in the background. It also keeps the app running for those of them that come
through a VPN and may only use Wi-Fi: the app fetches these itself, because iOS doesn't notice when a VPN moves from Wi-Fi
to cellular. Support Kinofin, in Settings, opens a page on GitHub where people can give the developer money. It unlocks
nothing in the app.
