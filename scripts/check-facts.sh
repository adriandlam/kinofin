#!/usr/bin/env bash
# A fact the app is built from is also written in the docs and on the site. `make test` runs this so that changing it
# in one place fails until the others say the same.
set -euo pipefail
cd "$(dirname "$0")/.."
fail=0
says() { grep -qF -- "$2" "$1" || { echo "$1 should say: $2"; fail=1; }; }

# The oldest iOS and macOS: project.yml builds the apps for it.
os="$(sed -nE 's/^ *(macOS|deploymentTarget): "([0-9]+)\.[0-9]+"$/\2/p' project.yml | sort -u)"
[[ "$os" =~ ^[0-9]+$ ]] || { echo "project.yml should name one minimum OS, and names: $os"; exit 1; }
says Packages/KinofinKit/Package.swift ".macOS(.v$os), .iOS(.v$os)"
says README.md "iOS $os or iPadOS $os"
says CONTRIBUTING.md "macOS $os"
says AGENTS.md "iOS $os and macOS $os"
says web/app/page.tsx "iOS $os, iPadOS $os, macOS $os"
says web/components/PlayScene.tsx "Requires iOS&nbsp;$os, iPadOS&nbsp;$os, or macOS&nbsp;$os on Apple silicon."

# The oldest Jellyfin: the app refuses to sign in to anything older.
jellyfin="$(sed -nE 's/.*static let floor = ServerVersion\(([0-9]+), ([0-9]+), 0\)/\1.\2/p' Packages/KinofinKit/Sources/KinofinKit/ServerAddress.swift)"
[[ -n "$jellyfin" ]] || { echo "ServerAddress.swift should name the oldest Jellyfin."; exit 1; }
says README.md "Jellyfin server running $jellyfin or later"
says web/lib/links.ts "JELLYFIN = \"$jellyfin\""

# The servers the tests really run against, which are not all it accepts.
tested="$(sed -nE "s/^ *jellyfin: \['(.*)'\]$/\1/p" .github/workflows/servers.yml | sed "s/', '/, /g")"
[[ -n "$tested" ]] || { echo "servers.yml should list the Jellyfin versions it tests."; exit 1; }
says README.md "run against ${tested%, *} and ${tested##*, }"

# Where people write to, and where the code lives: the app's own links.
info=Packages/KinofinKit/Sources/KinofinKit/KinofinInfo.swift
email="$(sed -nE 's/.*supportEmail = "([^"]+)".*/\1/p' "$info")"
repo="$(sed -nE 's|.*reportBugURL = URL\(string: "(https://github.com/[^/]+/[^/]+)/.*|\1|p' "$info")"
[[ -n "$email" && -n "$repo" ]] || { echo "KinofinInfo.swift should name the support address and the repository."; exit 1; }
for file in web/lib/contact.ts README.md docs/using-kinofin.md .github/ISSUE_TEMPLATE/config.yml; do says "$file" "$email"; done
acknowledgements=Packages/KinofinKit/Sources/KinofinModels/Acknowledgements.swift
for file in web/lib/links.ts README.md CONTRIBUTING.md SECURITY.md .github/ISSUE_TEMPLATE/config.yml "$acknowledgements"; do
    says "$file" "$repo"
done
# Help goes through the site, which has to know the address.
says "$info" 'helpURL = URL(string: "https://kinofin.com/help")'
says web/next.config.ts 'source: "/help"'

# Where the Mac app looks for updates, where the release puts them, and the licence of the Sparkle it is built with.
says project.yml "SUFeedURL: $repo/releases/latest/download/appcast.xml"
says Makefile "$repo/releases/download/v\$(VERSION)/"
# The site's Download button names the file the release publishes.
dmg="$(sed -nE 's|.*/releases/latest/download/([^`]*)`.*|\1|p' web/lib/links.ts)"
for file in .github/workflows/release.yml Makefile README.md docs/releasing.md; do says "$file" "${dmg:?}"; done
sparkle="$(sed -nE 's/^ *exactVersion: (.*)$/\1/p' project.yml)"
says "$acknowledgements" "Sparkle/blob/${sparkle:?}/LICENSE"
# Trakt wants its sentence in the app and where people get it.
trakt="$(sed -nE 's/.*static let notice = "(Kinofin uses Trakt but [^"]*)".*/\1/p' Packages/KinofinKit/Sources/KinofinModels/TraktRules.swift)"
for file in web/app/credits/page.tsx docs/testflight-review.md; do says "$file" "${trakt:?}"; done

exit $fail
