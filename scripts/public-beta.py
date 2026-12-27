#!/usr/bin/env python3
"""Gives a release's TestFlight build to the people testing Kinofin through the public link.

Usage: public-beta.py <version> <build number>   (or --check, to test it)

Waits for App Store Connect to process the build, fills in What to Test, submits the build to Beta App Review and adds
it to the "Public beta" group; TestFlight tells the testers once Apple approves it. Run again for the same build, it
does only what is left. Needs APP_STORE_CONNECT_API_KEY (the .p8's text), APP_STORE_CONNECT_KEY_ID and
APP_STORE_CONNECT_ISSUER_ID.
"""
import base64
import contextlib
import io
import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parent.parent
BUNDLE_ID = "com.kinofin.Kinofin"
GROUP = "Public beta"
# App Store Connect's limit for What to Test.
LIMIT = 4000
# Processing takes minutes; past an hour something is wrong at Apple's end. The job's own limit is a little longer.
PATIENCE = 60 * 60
# What Apple's reviewer and the testers read, by App Store Connect's names. An empty one costs a review, which takes days:
# without the notes a reviewer has no server to type in.
REVIEW = ["contactFirstName", "contactLastName", "contactPhone", "contactEmail", "demoAccountName", "notes"]
PAGE = ["description", "feedbackEmail", "privacyPolicyUrl"]
# The states in which Apple has the build already, or has approved it.
SUBMITTED = {"WAITING_FOR_BETA_REVIEW", "IN_BETA_REVIEW", "BETA_APPROVED", "READY_FOR_BETA_TESTING", "IN_BETA_TESTING"}


def base64url(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def raw_signature(der):
    """OpenSSL writes an ECDSA signature as DER (two signed integers); a token wants them as 32 bytes each."""
    numbers, rest = [], der[2:]
    for _ in range(2):
        length = rest[1]
        numbers.append(int.from_bytes(rest[2:2 + length], "big").to_bytes(32, "big"))
        rest = rest[2 + length:]
    return b"".join(numbers)


def token(key_id, issuer, key):
    """Apple takes tokens that last 20 minutes at most, and processing can take longer: each request gets its own."""
    now = int(time.time())
    parts = [
        {"alg": "ES256", "kid": key_id, "typ": "JWT"},
        {"iss": issuer, "iat": now - 30, "exp": now + 600, "aud": "appstoreconnect-v1"},
    ]
    signed = ".".join(base64url(json.dumps(part).encode()) for part in parts)
    # openssl, which every runner has, instead of a package that would hold the key. It reads the key from a file only
    # this user can read, gone with the folder.
    with tempfile.TemporaryDirectory() as folder:
        path = os.path.join(folder, "key.p8")
        with open(os.open(path, os.O_CREAT | os.O_WRONLY, 0o600), "w") as file:
            file.write(key)
        der = subprocess.run(
            ["openssl", "dgst", "-sha256", "-sign", path], input=signed.encode(), stdout=subprocess.PIPE, check=True
        ).stdout
    return f"{signed}.{base64url(raw_signature(der))}"


def connect(method, path, body=None):
    """One App Store Connect request. Apple's own words are the error: they say what to do in App Store Connect."""
    environment = [os.environ[f"APP_STORE_CONNECT_{name}"] for name in ("KEY_ID", "ISSUER_ID", "API_KEY")]
    for attempt in range(4):
        request = urllib.request.Request(
            f"https://api.appstoreconnect.apple.com{path}", method=method,
            data=None if body is None else json.dumps(body).encode(),
            headers={"Authorization": f"Bearer {token(*environment)}", "Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(request, timeout=60) as response:
                return json.loads(response.read() or b"{}")
        except urllib.error.HTTPError as error:
            answer = error.read().decode(errors="replace")
            # Only a read is asked again: a write that failed on Apple's side may have been done.
            if method == "GET" and (error.code == 429 or error.code >= 500) and attempt < 3:
                time.sleep(15)
                continue
            try:
                answer = "\n".join(f"{e.get('title', '')} {e.get('detail', '')}" for e in json.loads(answer)["errors"])
            except (ValueError, KeyError):
                pass
            sys.exit(f"App Store Connect refused {method} {path.split('?')[0]} ({error.code}):\n{answer}")
        except (urllib.error.URLError, TimeoutError) as error:
            if method != "GET" or attempt == 3:
                sys.exit(f"App Store Connect didn't answer {method} {path.split('?')[0]}: {error}")
            time.sleep(15)


def find(api, path, **filters):
    query = urllib.parse.urlencode({f"filter[{name}]": value for name, value in filters.items()})
    return api("GET", f"{path}?{query}")["data"]


def whats_new(version, changelog, review):
    """What to Test: the release's notes, then the standing list in docs/testflight-review.md. Plain text: TestFlight
    shows Markdown as it is typed, and breaks a line where the file does, so each point is put on one line."""
    def unwrapped(text):
        return re.sub(r"(?<!\n)\n(?!\n|- ) *", " ", text)

    notes = re.search(rf"^## {re.escape(version)} - .*?$(.*?)(?=^## |\Z)", changelog, flags=re.S | re.M)
    test = re.search(r"^## What to Test$(.*?)(?=^## |\Z)", review, flags=re.S | re.M)
    tail = "What to test\n\n" + unwrapped(test[1].strip())
    text = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", notes[1] if notes else "")
    text = re.sub(r"^#+ +", "", text, flags=re.M).replace("**", "").replace("`", "").strip()
    text = unwrapped(text)
    room = LIMIT - len(tail) - 2
    if len(text) > room:
        text = text[:room - 2].rsplit("\n", 1)[0].rstrip() + "\n…"
    return f"{text}\n\n{tail}" if text else tail


def release(api, version, number, text, pause=time.sleep):
    apps = find(api, "/v1/apps", bundleId=BUNDLE_ID)
    if not apps:
        sys.exit(f"App Store Connect has no app {BUNDLE_ID}, or this key can't see it.")
    app = apps[0]["id"]
    # The name filter also finds longer names.
    groups = [
        group["id"] for group in find(api, "/v1/betaGroups", app=app, name=GROUP, isInternalGroup="false")
        if group["attributes"]["name"] == GROUP
    ]
    if not groups:
        sys.exit(f"TestFlight has no external group named {GROUP}.")
    review = api("GET", f"/v1/apps/{app}/betaAppReviewDetail")["data"]["attributes"]
    pages = [page["attributes"] for page in api("GET", f"/v1/apps/{app}/betaAppLocalizations")["data"]] or [{}]
    empty = [name for name in REVIEW if not review.get(name)]
    empty += [name for name in PAGE if not all(page.get(name) for page in pages)]
    if empty:
        sys.exit("Fill these in first, in App Store Connect under TestFlight › Test Information, from "
            f"docs/testflight-review.md: {', '.join(empty)}.")

    for waited in range(0, PATIENCE + 1, 30):
        builds = find(api, "/v1/builds", **{"app": app, "version": number, "preReleaseVersion.version": version})
        processing = builds[0]["attributes"]["processingState"] if builds else "not there yet"
        if processing in ("FAILED", "INVALID"):
            sys.exit(f"Apple couldn't process {version} ({number}): {processing}. App Store Connect says why.")
        if processing == "VALID":
            detail = api("GET", f"/v1/builds/{builds[0]['id']}/buildBetaDetail")["data"]
            # It can lag behind the build's own state.
            if detail["attributes"]["externalBuildState"] != "PROCESSING":
                break
        if waited % 300 == 0:
            print(f"Waiting for Apple to process {version} ({number}): {processing}", flush=True)
        pause(30)
    else:
        sys.exit(f"Apple was still processing {version} ({number}) after an hour. Run this job again later.")
    build, state = builds[0]["id"], detail["attributes"]["externalBuildState"]
    if state != "READY_FOR_BETA_SUBMISSION" and state not in SUBMITTED:
        sys.exit(f"{version} ({number}) can't go to outside testers: {state}. App Store Connect says why.")

    languages = api("GET", f"/v1/builds/{build}/betaBuildLocalizations")["data"]
    for language in languages:
        api("PATCH", f"/v1/betaBuildLocalizations/{language['id']}", {"data": {
            "type": "betaBuildLocalizations", "id": language["id"], "attributes": {"whatsNew": text}}})
    owner = {"build": {"data": {"type": "builds", "id": build}}}
    if not languages:
        api("POST", "/v1/betaBuildLocalizations", {"data": {
            "type": "betaBuildLocalizations", "attributes": {"locale": "en-US", "whatsNew": text},
            "relationships": owner}})
    api("PATCH", f"/v1/buildBetaDetails/{detail['id']}", {"data": {
        "type": "buildBetaDetails", "id": detail["id"], "attributes": {"autoNotifyEnabled": True}}})
    if state not in SUBMITTED:
        api("POST", "/v1/betaAppReviewSubmissions", {"data": {
            "type": "betaAppReviewSubmissions", "relationships": owner}})
    if not any(found["id"] == build for found in find(api, "/v1/builds", id=build, betaGroups=groups[0])):
        api("POST", f"/v1/betaGroups/{groups[0]}/relationships/builds", {"data": [{"type": "builds", "id": build}]})
    print(f"{version} ({number}) is in {GROUP}. Testers get it once Apple has approved it.")


def main(version, number):
    changelog = (ROOT / "CHANGELOG.md").read_text()
    review = (ROOT / "docs" / "testflight-review.md").read_text()
    release(connect, version, number, whats_new(version, changelog, review))


def check():
    # What to Test.
    changelog = (
        "# Changelog\n\n## 0.2.0 - 2027-01-02\n\n### Library\n\n- Added **sorting** ([#9](https://x.invalid/9)).\n\n"
        "## 0.1.0 - 2026-12-20\n\n- Old\n")
    review = "## What to Test\n\n- Sign\n  in.\n\n## Beta App Review Information\n\n- Secret\n"
    assert whats_new("0.2.0", changelog, review) == "Library\n\n- Added sorting (#9).\n\nWhat to test\n\n- Sign in."
    assert whats_new("0.3.0", changelog, review) == "What to test\n\n- Sign in."
    long = whats_new("1.0.0", "## 1.0.0 - 2027-01-01\n" + "- A line of notes\n" * 900, review)
    assert len(long) <= LIMIT and "notes\n…\n\nWhat to test" in long and long.endswith("- Sign in.")
    real = whats_new("0.0.0", "", (ROOT / "docs" / "testflight-review.md").read_text())
    assert "Sign in" in real and "\n " not in real

    # The token's signature is the one openssl made, in the other format.
    with tempfile.TemporaryDirectory() as folder:
        def openssl(*arguments, **options):
            return subprocess.run(
                ["openssl", *arguments], cwd=folder, check=True, capture_output=True, **options).stdout

        key = openssl("genpkey", "-algorithm", "EC", "-pkeyopt", "ec_paramgen_curve:P-256")
        pathlib.Path(folder, "public.pem").write_bytes(openssl("pkey", "-pubout", input=key))
        # A signature's numbers are sometimes a byte shorter or longer: enough tokens to meet both.
        for _ in range(12):
            signed, signature = token("KEY", "issuer", key.decode()).rsplit(".", 1)
            raw = base64.urlsafe_b64decode(signature + "==")
            assert len(raw) == 64
            der = b""
            for half in (raw[:32], raw[32:]):
                number = int.from_bytes(half, "big")
                number = number.to_bytes(number.bit_length() // 8 + 1, "big")
                der += bytes([2, len(number)]) + number
            pathlib.Path(folder, "signature").write_bytes(bytes([0x30, len(der)]) + der)
            openssl("dgst", "-sha256", "-verify", "public.pem", "-signature", "signature", input=signed.encode())

    # The steps, against a stand-in for App Store Connect.
    def run(states, external="READY_FOR_BETA_SUBMISSION", languages=1, inside=False, group=GROUP, empty=None):
        calls, states = [], list(states)

        def api(method, path, body=None):
            path, _, query = path.partition("?")
            if method != "GET":
                calls.append((method, path, body["data"]))
                return {}
            if path == "/v1/apps":
                return {"data": [{"id": "app"}]}
            if path == "/v1/betaGroups":
                return {"data": [{"id": "longer", "attributes": {"name": GROUP + " 2"}},
                    {"id": "group", "attributes": {"name": group}}]}
            if path in ("/v1/apps/app/betaAppReviewDetail", "/v1/apps/app/betaAppLocalizations"):
                filled = {name: None if name == empty else "Text" for name in REVIEW + PAGE}
                return {"data": {"attributes": filled} if path.endswith("Detail") else [{"attributes": filled}]}
            if path == "/v1/builds" and "betaGroups" in query:
                return {"data": [{"id": "build"}] if inside else []}
            if path == "/v1/builds":
                state = states.pop(0) if len(states) > 1 else states[0]
                return {"data": [{"id": "build", "attributes": {"processingState": state}}] if state else []}
            if path == "/v1/builds/build/buildBetaDetail":
                return {"data": {"id": "detail", "attributes": {"externalBuildState": external}}}
            assert path == "/v1/builds/build/betaBuildLocalizations", path
            return {"data": [{"id": f"language{n}"} for n in range(languages)]}

        waits = []
        try:
            with contextlib.redirect_stdout(io.StringIO()):
                release(api, "0.2.0", "21", "Text", waits.append)
        except SystemExit as stop:
            return calls, len(waits), str(stop)
        return calls, len(waits), None

    steps = ["/v1/betaBuildLocalizations/language0", "/v1/buildBetaDetails/detail", "/v1/betaAppReviewSubmissions",
        "/v1/betaGroups/group/relationships/builds"]
    calls, waits, stop = run([None, "PROCESSING", "VALID"])
    assert [path for _, path, _ in calls] == steps and waits == 2 and stop is None
    assert calls[-1][2] == [{"type": "builds", "id": "build"}]
    assert [path for _, path, _ in run(["VALID"], languages=0)[0]][0] == "/v1/betaBuildLocalizations"
    # Run again: no second submission, and not added twice.
    calls, _, stop = run(["VALID"], external="WAITING_FOR_BETA_REVIEW", inside=True)
    assert [path for _, path, _ in calls] == steps[:2] and stop is None
    # Nothing is changed when it can't go out.
    for arguments in ({"states": ["INVALID"]}, {"states": ["PROCESSING"]}, {"states": ["VALID"], "group": "Friends"},
            {"states": ["VALID"], "external": "MISSING_EXPORT_COMPLIANCE"},
            {"states": ["VALID"], "external": "PROCESSING"}, {"states": ["VALID"], "empty": "notes"},
            {"states": ["VALID"], "empty": "privacyPolicyUrl"}):
        calls, _, stop = run(**arguments)
        assert not calls and stop, arguments
    print("ok")


if __name__ == "__main__":
    check() if sys.argv[1] == "--check" else main(*sys.argv[1:3])
