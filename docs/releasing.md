# Releasing

This is the maintainer's runbook. A release needs the project's signing certificate and App Store Connect key, so a
contributor never has to do any of it. [CONTRIBUTING.md](../CONTRIBUTING.md) covers pull requests.

## The release pull request

`main` always works and holds the next release. After every merge, a bot updates one pull request named
`Kinofin x.y.z` with the next version and its notes. Merging it ships: the notes go on the website, and `release.yml`
tests, builds, tags and publishes the apps on GitHub. The site's Download page stays with the version before, or with Coming
soon, until GitHub has the new one. It looks every five minutes, but only when somebody opens the page, so open it yourself
afterwards and reload.

- Something added makes it a minor version (0.2.0); only improvements and fixes make it a patch (0.1.1).
- Fixes go together at the end of a release's notes, in the order of the areas table in CONTRIBUTING.md.
- To choose the version, such as 1.0.0, set `MARKETING_VERSION` in project.yml first.
- To open a release with a sentence of your own, write it in CHANGELOG.md under `## Unreleased`.
- Use the build yourself for a day first: run Release by hand with "Upload to TestFlight only", which gives it to the
  internal testers and nobody else. Merging sends it to everyone in the public beta.
- Read the changelog's diff right before you merge. Somebody from outside can still change the description of a pull
  request after it was merged, and the bot reads it again every time.
- The bot needs Settings › Actions › General › Allow GitHub Actions to create and approve pull requests.
- GitHub holds the checks on the bot's pull request, because it is opened with the default token. Choose "Approve
  workflows to run" in its merge box, again after each update, and merge once CI and Website pass.

## Secrets

The secrets go in the `release` environment (Settings › Environments), which only `main` may use.

- `MACOS_CERTIFICATE` with the base64-encoded `.p12` containing the Developer ID Application certificate and private key
- `MACOS_CERTIFICATE_PASSWORD` with the password set when exporting the `.p12`
- `APP_STORE_CONNECT_API_KEY` with the `.p8` text from an App Store Connect team API key with the Admin role
- `APP_STORE_CONNECT_KEY_ID` and `APP_STORE_CONNECT_ISSUER_ID` from the same key and team
- `MACOS_NOTARY_TEAM_ID` with the Apple Developer team ID that issued the certificate, shared by Mac notarization and
  TestFlight
- `TRAKT_CLIENT_ID`, the same value as in `local.mk`, so the released apps can sign in to Trakt
- `SPARKLE_PRIVATE_KEY` with the key that signs Mac updates (see Mac updates)

A release needs all eight. The Mac-only run needs all but the last, and the TestFlight-only run all but the last and the
two certificate secrets. A run that is missing one fails and says which it needs, and a release fails before it
publishes anything.

Link the Trakt developer account to GitHub before January 1, 2027, under [My Apps](https://developer.trakt.tv/apps),
and check there that Kinofin's app is approved. From that day
[Trakt un-approves apps without the link](https://github.com/trakt/trakt-api/discussions/1031): people are signed out
of Trakt and can't sign back in.

A Trakt app in development lets in its owner and 16 invited people. The Production app has a client ID of its own and
returns only to an https address, so both change together once Trakt grants it: the new ID in the secret, and
`TRAKT_REDIRECT_URI: https://kinofin.com/trakt` under `env` in `release.yml`. The website passes the answer on to the
app, and the privacy page says so.

## TestFlight

After `release.yml` publishes a GitHub release, it archives, signs and uploads the iPhone and iPad app to App Store
Connect. In TestFlight, turn on "Enable automatic distribution" for the internal testing group and answer the export
compliance questions in App Store Connect when prompted.

The same run then gives the build to the external group named Public beta: `scripts/public-beta.py` waits for Apple
to process it, writes What to Test from the release's notes and `docs/testflight-review.md`, and submits it to Beta
App Review. Testers get it once Apple approves. If that job fails, fix what it names in App Store Connect and choose
"Re-run failed jobs". Create the group, its public link and the Beta App Review Information by hand once. The job sends
nothing while a field the reviewer needs is empty.

A build stops opening 90 days after its upload, so upload a new one before that.

For a TestFlight build between releases, open Actions › Release › Run workflow, keep `main` selected, check
"Upload to TestFlight only" and click Run workflow. This runs the release tests and upload without creating a GitHub
release or tag, editing the changelog, building the Mac app or reaching the public beta, unless you check the box for it
too. Start a new run when you need a new build number.

On a Mac, `make testflight` takes `APP_STORE_CONNECT_KEY_PATH`, `APP_STORE_CONNECT_KEY_ID`,
`APP_STORE_CONNECT_ISSUER_ID`, `DEVELOPMENT_TEAM` and `BUILD`. Supply a build number higher than the latest upload.
Then raise `BUILD_NUMBER_OFFSET` in release.yml to that number, so the workflow's next build comes after it.

## Taking back a bad build

When a build that is out closes at launch, loses downloads or signs people out, stop it first and fix it second.

1. In App Store Connect › TestFlight, turn off the public link of the Public beta group.
2. Open the build and choose Expire Build. Nobody can install it any more, but it stays on the phones that have it. Never
   expire the last good build: testers go back to it in TestFlight, under Previous Builds.
3. Make the last good release the latest again. The site's Download button and the Mac's update check follow "latest".
   Kinofin never replaces itself with an older version, so whoever has the bad one downloads the good one or waits.

   ```sh
   gh release edit v0.1.0 --latest
   ```

4. Say what is wrong and how to go back where people look: a pinned issue, and What to Test of the next build.
5. Merge the fix, then run Release by hand with "Upload to TestFlight only" and the box for the public beta checked. It
   goes out as the same version with a higher build number, which Apple may pass without a full review. The Mac gets the
   fix with the next release pull request, which makes that release the latest by itself.

## Reading a crash report

A report from TestFlight shows its lines of code in Xcode › Organizer. One that somebody mails from Kinofin holds only
addresses, and needs the debug symbols of exactly that build: `Kinofin-<version>-dSYMs.zip` on the GitHub release for the
Mac app and the IPA, or the artifact of the Release run for a TestFlight build, kept for 90 days as the build is.
`dwarfdump --uuid` prints the `binaryUUID` the report names. For each line of its call stack that says Kinofin, `-l`
takes `address` minus `offsetIntoBinaryTextSegment`:

```sh
atos -arch arm64 -o Kinofin.app.dSYM/Contents/Resources/DWARF/Kinofin -l 0x104a30000 0x104b1c2f4
```

## Mac signing

The release workflow uses a Developer ID Application certificate to sign the Mac app and its embedded code. It uses
the App Store Connect team API key to notarize the app and staples the ticket to it. It then puts the app in a disk
image with a link to Applications, and signs, notarizes and staples that too. Every release publishes it as
`Kinofin.dmg`, because the site's Download button is `releases/latest/download/Kinofin.dmg`. GitHub skips pre-releases there, so no version is marked as one, 0.x included.

The certificate is made once and reused for every release. Apple requires the team's Account Holder to make it.

1. In Keychain Access › Certificate Assistant › Request a Certificate From a Certificate Authority, enter your email
   address and name, leave CA Email Address blank, choose Saved to disk and save the request.
2. In your Apple Developer account, select the team and open Certificates, Identifiers & Profiles › Certificates ›
   +. Choose Developer ID Application, select G2 Sub-CA if prompted and upload the saved request. Download the `.cer`
   and open it on the same Mac to add it to the login keychain.
3. In Keychain Access › login › My Certificates, expand the new Developer ID Application entry and confirm it has a
   private key. Select the certificate and its private key, choose File › Export Items, select Personal Information
   Exchange (.p12) and set an export password.
4. From the repository checkout, run the commands below with the path to your `.p12`. Enter its export password when
   `gh` prompts for the second secret.

   ```sh
   base64 -i /path/to/Kinofin-Developer-ID.p12 | gh secret set MACOS_CERTIFICATE --env release
   gh secret set MACOS_CERTIFICATE_PASSWORD --env release
   ```

For a signed Mac disk image without a release, open Actions › Release › Run workflow, keep `main` selected, check only
"Build signed Mac disk image only" and click Run workflow. Download `Kinofin-<version>.dmg` from the run's Artifacts.
This run creates no Git tag or GitHub release.

For a local signed build, `make release-mac-signed` takes `APP_STORE_CONNECT_KEY_PATH`, `APP_STORE_CONNECT_KEY_ID`,
`APP_STORE_CONNECT_ISSUER_ID` and `DEVELOPMENT_TEAM`. Set `MAC_SIGNING_KEYCHAIN` to use a specific unlocked keychain
on your search list.

## Mac updates

The Mac app updates itself through [Sparkle](https://sparkle-project.org/documentation). Each release publishes
`appcast.xml` beside `Kinofin.dmg`: the version, its notes and where to download it. The app reads it from
`releases/latest/download/appcast.xml`, compares build numbers, and refuses the file or the disk image unless both were signed
with one private key. The signature covers every character, so never edit `appcast.xml` by hand.

The key is made once, before the first release, and never changes.

1. Run `make build`, which downloads Sparkle's tools, then make the key. It goes into your login keychain, and the
   public half is printed.

   ```sh
   build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys
   ```

2. Put the public half after `SPARKLE_PUBLIC_KEY ?=` in the Makefile and commit it. It isn't a secret. Without it
   `make release-mac-signed` stops.
3. Write the private half to a file, add it as the secret, keep a copy in your password manager, then delete the file.

   ```sh
   build/DerivedData/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys -x ~/Desktop/kinofin-updates.key
   gh secret set SPARKLE_PRIVATE_KEY --env release < ~/Desktop/kinofin-updates.key
   rm ~/Desktop/kinofin-updates.key
   ```

GitHub never shows a secret again, so the password manager's copy is the backup. `generate_keys -f <file>` puts it back
into a keychain.

If the key is lost, make a new one the same way: new public half, new secret, next release. The apps people have accept
it because the disk image is notarized and signed with the same Developer ID certificate, but only after about 20 days
of failed checks, and without showing the notes ("Rotating signing keys" in Sparkle's documentation). Never lose the key
and the certificate together: then everybody has to download the next version by hand. If somebody else gets the key, replace it the same way. It isn't enough to reach anybody by
itself, because the feed also has to be on this repository's releases.

## The first public release

Once, in this order. Pushing `main` publishes nothing: CHANGELOG.md still says Unreleased, so the bot only opens the
`Kinofin 0.1.0` pull request.

1. Make the key for Mac updates, add all eight secrets, link Trakt to GitHub, and create the Public beta group with its
   public link and review information.
2. Check the email address on the first commit with `git log --format='%ae %ce'`. It stays public for good. Then push
   `main` and require the `build` and `web` checks on it.
3. Run CI, Website and Jellyfin servers by hand on `main` (Actions › Run workflow).
4. Run Release by hand twice, first with "Build signed Mac disk image only", then with "Upload to TestFlight only". The second
   uploads a build to App Store Connect. Install it from the disk image on a Mac that never had Kinofin, where macOS should only ask
   whether to open an app from the internet, and the TestFlight build on an iPhone.
5. Check that the site deploys from this repository and open it to everyone. Until the first release its Download page
   says Coming soon. Paste kinofin.com into Messages and Discord to see the share card, and upload
   `web/public/share.jpg` as the repository's social preview.
6. Request Production access for Trakt, which looks at the open site and usually grants it at once. Put the new client
   ID and the https address in place (see Trakt above). Without this, only 16 invited people can sign in to Trakt.
7. When all five runs are green, merge the `Kinofin 0.1.0` pull request.
8. When Apple approves the beta, put its public link in the README and on the site.
9. Check what the site says about Swiftfin and Infuse once more, then post about it.
10. When the second release is out, open the first one on a Mac and choose Kinofin › Check for Updates…. It should show
    the new version with its notes, install it and open again.
