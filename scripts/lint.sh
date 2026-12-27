#!/usr/bin/env bash
# `make lint`: what swift format says about the lines that differ from main, new files included. The whole repo has
# 40,015 findings (2026-12-26, `swift format lint --strict --recursive App Packages`), which tell nobody what is new.
# ponytail: a finding your change causes on a line you didn't touch is left out, 7 of 484 on 81 branches. Comparing the
# findings of whole files with main's would show it.
set -euo pipefail
cd "$(dirname "$0")/.."
lines="$(mktemp)"
trap 'rm -f "$lines"' EXIT

# Each of those lines as file:line. /dev/null goes first, so that swift format always runs and a missing one shows.
echo /dev/null: > "$lines"
git diff --merge-base origin/main -U0 --no-ext-diff --no-color --src-prefix=a/ --dst-prefix=b/ -- '*.swift' | awk '
    /^\+\+\+ / { f = substr($0, 7) }
    /^@@/ { split(substr($3, 2), r, ","); for (n = r[2] == "" ? 1 : r[2]; n > 0; n--) print f ":" r[1]++ }' >> "$lines"
git ls-files -o --exclude-standard '*.swift' | xargs awk '{ print FILENAME ":" FNR }' >> "$lines"

files="$(cut -d: -f1 "$lines" | sort -u)"
# swift format passes over a name it can't find without a word.
xargs ls <<< "$files" > /dev/null
out="$(xargs swift format lint --strict --parallel <<< "$files" 2>&1)" && [[ -z "$out" ]] && exit 0
# It fails for old findings too, so what it says decides. Those don't count, nor the notes to a finding, nor two rules
# whose line number is that of its own formatted text, not of the file. All else does, even a failure without a word
# (<<< makes that an empty line).
awk -F: '
    NR == FNR { new[$1]; new[$1 ":" $2]; next }
    $1 in new && ($4 == " note" || $5 ~ /^ \[(TrailingComma|EndOfLineComment)\]/) { next }
    $1 in new && $5 ~ /^ \[/ && !(($1 ":" $2) in new) { next }
    !seen[$0]++ { print; bad = 1 }
    END { exit bad }' "$lines" - <<< "$out"
