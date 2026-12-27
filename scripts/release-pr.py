#!/usr/bin/env python3
"""Writes the next release into CHANGELOG.md and project.yml.

Usage: release-pr.py <repo owner> < pulls.json   (or --check, to test it)

pulls.json is `gh pr list --state merged --json number,title,body,author,headRefName,isCrossRepository`.
Prints the version, then the pull requests that have no release notes; prints nothing when there is nothing to release.
"""
import datetime
import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
PLACEHOLDER = "N/A or Added/Improved/Fixed ..."
DATED = re.compile(r"^## (\d+\.\d+\.\d+) - ", re.M)
# A pull request's title starts with one of these ("Downloads: ..."), and its notes go under that heading; "General" is
# for the rest. Lines that start with "Fixed" go under "Bug fixes". They are the app's own Settings pages, and
# CONTRIBUTING.md explains them.
AREAS = ["Playback", "Library", "Downloads", "Integrations", "Servers", "General"]


def notes(body):
    """The lines under "Release Notes:", [] for N/A, or None when the section is missing or wasn't filled in."""
    body = re.sub(r"<!--.*?-->", "", (body or "").replace("\r", ""), flags=re.S)
    section = re.search(r"^#* *release notes:?[ \t]*$(.*?)(?=^#|\Z)", body, flags=re.S | re.M | re.I)
    lines = re.split(r"^[-*] +", section[1], flags=re.M)[1:] if section else []
    # A note ends at its first empty line: what comes after it is a thank you or a Co-authored-by line.
    lines = [" ".join(re.split(r"\n\s*\n", line)[0].split()) for line in lines]
    if not any(lines) or PLACEHOLDER in lines:
        return None
    return [line for line in lines if line and not re.fullmatch(r"n/a\.?", line, flags=re.I)]


def release(changelog, current, pulls, owner, today):
    """(version, the new changelog, pull requests without notes). The version is None when there is nothing to release."""
    def area(pull):
        return next((name for name in AREAS if pull["title"].lower().startswith(name.lower() + ":")), "General")

    groups, missing, added = {name: [] for name in [*AREAS, "Bug fixes"]}, [], False
    # By area, so that the one list of fixes is in that order too.
    for pull in sorted(pulls, key=lambda p: (AREAS.index(area(p)), p["number"])):
        number, author = pull["number"], pull["author"]
        ours = pull["headRefName"] == "release" and not pull["isCrossRepository"]
        # Credited at the end of a line, it has shipped. A number inside a line can be anyone's, such as an issue.
        shipped = re.search(rf"\((?:#\d+, )*#{number}(?:, [^()]*)?\)$", changelog, flags=re.M)
        if ours or author.get("is_bot") or shipped:
            continue
        lines = notes(pull["body"])
        if lines is None:
            missing.append(number)
        thanks = "" if author["login"] == owner else f", thanks @{author['login']}"
        for line in lines or []:
            verb = line.split()[0].lower()
            added = added or verb == "added"
            groups["Bug fixes" if verb == "fixed" else area(pull)].append(f"- {line} (#{number}{thanks})")

    # Anything written by hand under Unreleased goes first: that is where a release's opening sentence is written.
    preamble, _, rest = changelog.partition("\n## ")
    unreleased = ""
    if rest.startswith("Unreleased"):
        unreleased, _, rest = rest.removeprefix("Unreleased").partition("\n## ")
    parts = [unreleased.strip()] + [f"### {name}\n\n" + "\n".join(lines) for name, lines in groups.items() if lines]
    parts = [part for part in parts if part]
    if not parts:
        return None, changelog, missing

    # A version set by hand in project.yml (0.1.0, or 1.0.0 one day) ships as it is.
    version = current
    if current in DATED.findall(changelog):
        major, minor, patch = map(int, current.split("."))
        version = f"{major}.{minor + 1}.0" if added else f"{major}.{minor}.{patch + 1}"
    text = "\n\n".join([preamble.strip(), f"## {version} - {today}", *parts]) + "\n"
    return version, text + (f"\n## {rest}" if rest else ""), sorted(missing)


def main(owner):
    project, changelog = (ROOT / p for p in ("project.yml", "CHANGELOG.md"))
    source = project.read_text()
    current = re.search(r"MARKETING_VERSION: (\S+)", source)[1]
    today = datetime.datetime.now(datetime.timezone.utc).date().isoformat()
    version, text, missing = release(changelog.read_text(), current, json.load(sys.stdin), owner, today)
    if not version:
        return
    changelog.write_text(text)
    before = f"MARKETING_VERSION: {current}"
    assert source.count(before) == 1, f"{project} should say {before} once"
    project.write_text(source.replace(before, f"MARKETING_VERSION: {version}"))
    print(version)
    print(" ".join(f"#{number}" for number in missing))


def check():
    def pull(number, body, title="Tidy up", login="sam", **more):
        return {"number": number, "title": title, "body": body, "author": {"login": login}, "headRefName": "x",
                "isCrossRepository": True, **more}

    first = "# Changelog\n\n## Unreleased\n\nThe first beta.\n\n### Highlights\n\n- Plays films.\n"
    version, shipped, _ = release(first, "0.1.0", [], "owner", "2026-12-20")
    assert version == "0.1.0"
    assert shipped == first.replace("Unreleased", "0.1.0 - 2026-12-20")
    assert release(shipped, "0.1.0", [], "owner", "2026-12-27")[0] is None

    pulls = [
        pull(12, "Why.\r\n\r\nRelease Notes:\r\n\r\n- Fixed subtitles\r\n  on iPad.\r\n- Added a *sleep* timer.\r\n\r\nThank you!", "playback: timer"),
        pull(13, "## Release Notes\n\n- Improved search.\n\n## Other\n\n- not a note", "Faster search", "owner"),
        pull(14, "Release Notes:\n\n- N/A\n\nCo-authored-by: Alex <alex@example.com>"),
        pull(15, f"Release Notes:\n\n- {PLACEHOLDER}"),
        pull(16, None),
        pull(17, "Bumps a package.", author={"login": "app/dependabot", "is_bot": True}),
        pull(18, "Release Notes:\n\n- Added itself.", headRefName="release", isCrossRepository=False),
    ]
    version, text, missing = release(shipped, "0.1.0", pulls, "owner", "2026-12-27")
    assert (version, missing) == ("0.2.0", [15, 16])
    assert text == (
        "# Changelog\n\n## 0.2.0 - 2026-12-27\n\n"
        "### Playback\n\n- Added a *sleep* timer. (#12, thanks @sam)\n\n"
        "### General\n\n- Improved search. (#13)\n\n"
        "### Bug fixes\n\n- Fixed subtitles on iPad. (#12, thanks @sam)\n"
        "\n## 0.1.0 - 2026-12-20\n\nThe first beta.\n\n### Highlights\n\n- Plays films.\n")
    assert release(text, "0.2.0", pulls, "owner", "2027-01-03")[0] is None
    assert release(text, "0.2.0", [pull(19, "Release Notes:\n- Fixed a crash.")], "owner", "2027-01-03")[0] == "0.2.1"
    assert release(text, "1.0.0", [pull(19, "Release Notes:\n- Fixed a crash.")], "owner", "2027-01-03")[0] == "1.0.0"
    # A fork's branch named release is like any other, and naming a number in a note doesn't hide that pull request.
    pulls = [pull(20, "Release Notes:\n- Fixed (#21) and #22 for good.", headRefName="release"),
             pull(21, "Release Notes:\n- Fixed a hang.")]
    text = release(text, "0.2.0", pulls[:1], "owner", "2027-01-03")[1]
    assert "for good. (#20, thanks @sam)" in text
    assert "a hang. (#21, thanks @sam)" in release(text, "0.2.1", pulls, "owner", "2027-01-10")[1]
    print("ok")


if __name__ == "__main__":
    check() if sys.argv[1] == "--check" else main(sys.argv[1])
