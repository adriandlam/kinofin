#!/usr/bin/env bash
# Prints project.yml's version when it was merged to ship and has not shipped: CHANGELOG.md has its dated section and
# the repository has no tag for it. Prints nothing otherwise. Needs GITHUB_REPOSITORY and a signed-in gh.
set -euo pipefail
cd "$(dirname "$0")/.."
version="$(sed -nE 's/^ *MARKETING_VERSION: ([0-9]+\.[0-9]+\.[0-9]+)$/\1/p' project.yml)"
[[ -n "$version" ]] || exit 0
grep -qE "^## ${version//./\\.} - [0-9]{4}-[0-9]{2}-[0-9]{2}$" "${CHANGELOG:-CHANGELOG.md}" || exit 0
tag="$(gh api "repos/$GITHUB_REPOSITORY/git/matching-refs/tags/v$version" --jq ".[] | select(.ref == \"refs/tags/v$version\") | .ref")"
[[ -n "$tag" ]] || echo "$version"
