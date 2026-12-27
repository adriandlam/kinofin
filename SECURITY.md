# Security policy

## Reporting a vulnerability

Please report security problems privately, not in a public issue. Either:

- use GitHub's private vulnerability reporting: the "Report a vulnerability" button on the
  [Security tab](https://github.com/adriandlam/kinofin/security/advisories/new), or
- email security@kinofin.com.

Include the Kinofin version, the platform, the steps to reproduce and what an attacker could do. Please give me a
reasonable time to ship a fix before you disclose the problem publicly.

## Supported versions

Only the newest version gets security fixes: the latest TestFlight build on iPhone and iPad, the latest release on the
Mac.

## In scope

- How credentials are stored. Jellyfin server tokens, Seerr API keys and sessions, and Trakt tokens are kept in the
  Keychain (on iPhone and iPad: accessible after first unlock, this device only). Anything that exposes them, writes
  them elsewhere or logs them is in scope. One exception is known: iOS keeps a paused download's request, with its
  server's token, in the app's own folder until the download is finished or removed, or the person signs out.
- Diagnostics reports that leak a server name, address, account or token.
- The app's network traffic to Jellyfin, Seerr and Trakt, including the Trakt PKCE sign-in and the Jellyfin SSO
  sign-in.
- Local network use: server discovery, and the remote control between devices through a Jellyfin server.
- `kinofin://` links and Shortcuts actions, including anything that makes the app play or open something the person
  didn't ask for.
- Updates of the Mac app: anything that makes it accept a version I didn't sign.
- Downloaded files and caches readable by other apps.

## Out of scope

- Vulnerabilities in Jellyfin, Seerr or Trakt themselves. Report those to their projects.
- Bugs in Sparkle, or in mpv, FFmpeg or other libraries bundled through MPVKit, unless Kinofin's use of them makes it
  worse. Report those upstream too, and tell me if you'd like the pin updated.
- Plain-http connections to a server you set up without TLS. Kinofin allows http on purpose because home servers are
  often reached that way.
