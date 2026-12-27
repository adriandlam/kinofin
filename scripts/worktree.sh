#!/bin/sh
# `make worktree NAME=<name>`: a second checkout at origin/main, in kinofin-wt beside this one, with its packages in
# place. Otherwise SwiftPM and Xcode each unpack the same 1.8 GB of video libraries there, in some 29 s of processor
# time (2026-12-26). It gets copies of a set that another checkout has, which share its blocks on the disk (cp -c).
set -eu
new="$(dirname "$(git rev-parse --path-format=absolute --git-common-dir)")-wt/${1:?make worktree NAME=<name>}"
git worktree add --detach "$new" origin/main
# A set lists its libraries once all of them are unpacked. This version's have to be there: a checkout that was updated
# but not built since has the old ones. Xcode's sets first: they hold Sparkle too, and each tool takes the other's.
version="$(sed -n 's/.*"version" : "\(.*\)".*/\1/p' "$new/Packages/KinofinKit/Package.resolved")"
state="$(for kind in build/DerivedData/SourcePackages Packages/KinofinKit/.build; do
    git worktree list --porcelain | sed -n "s#^worktree \(.*\)#\1/$kind/workspace-state.json#p"
done | tr '\n' '\0' | xargs -0 grep -ls "/$version/Libmpv.xcframework" | sed -n 1p)"
[ -n "$state" ] || { echo "No checkout has these packages yet: the first build fetches them."; exit 0; }
for to in "$new/Packages/KinofinKit/.build" "$new/build/DerivedData/SourcePackages"; do
    mkdir -p "$to"
    (cd "$(dirname "$state")"; cp -cR artifacts checkouts repositories workspace-state.json "$to/")
    # These name their folder in full. Left alone, they would point at a checkout that is deleted one day. Not with sed,
    # which takes an & or a # in the path for its own.
    (cd "$to"; to="$to" perl -pi -e 's{(^|"|= )/[^"]*/(\.build|SourcePackages)/}{$1$ENV{to}/}' \
        workspace-state.json checkouts/*/.git/config checkouts/*/.git/objects/info/alternates)
done
echo "$new has the packages of $(dirname "$state")"
