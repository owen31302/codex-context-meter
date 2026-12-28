#!/usr/bin/env python3
"""Build, verify, and publish a Codex Context Meter release from main."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
import time

MACOS = Path(__file__).resolve().parent
ROOT = MACOS.parent
OWNER = "owen31302"
PROJECT = "codex-context-meter"
REPO = f"{OWNER}/{PROJECT}"
API = f"repos/{REPO}"
ORIGIN = f"https://github.com/{REPO}.git"
TITLE = "Codex Context Meter"
HISTORY = Path("Screenshots/usage-history.png")
GIT_ENV = {**os.environ, "GIT_TERMINAL_PROMPT": "0"}


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, env=GIT_ENV, text=True).rstrip("\n")


def run(*args):
    subprocess.run(args, cwd=ROOT, check=True)


class GitHubError(ValueError):
    pass


class GitHub:
    def request(self, endpoint, method="GET", payload=None, *, jq=None, fresh=False):
        args = ["gh", "api", endpoint, "--method", method]
        if jq:
            args += ["--jq", jq]
        if fresh:
            args += ["--header", "Cache-Control: no-cache"]
        if payload is not None:
            args += ["--input", "-"]
        result = subprocess.run(args, cwd=ROOT, text=True, capture_output=True,
                                input=json.dumps(payload) if payload is not None else None)
        if result.returncode:
            raise GitHubError(result.stderr.strip() or f"GitHub request failed: {method} {endpoint}")
        return json.loads(result.stdout)

    def upload(self, release_id, tag, image, name):
        with TemporaryDirectory(prefix="codex-context-asset-") as folder:
            asset = Path(folder) / name
            shutil.copyfile(image, asset)
            run("gh", "release", "upload", tag, str(asset), "--repo", REPO)
        return self.request(API + f"/releases/{release_id}", fresh=True)["assets"]


def current_plist():
    return plistlib.loads((MACOS / "Info.plist").read_bytes())


def version_tuple(value):
    if not re.fullmatch(r"(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)", value):
        raise ValueError("Use a version such as 1.0.5.")
    return tuple(map(int, value.split(".")))


def update_metadata(version, current):
    if version == current["CFBundleShortVersionString"]:
        return
    path = MACOS / "Info.plist"
    source = path.read_text()
    changes = {"CFBundleShortVersionString": version, "CFBundleVersion": str(int(current["CFBundleVersion"]) + 1)}
    for key, value in changes.items():
        source, count = re.subn(
            rf"(<key>{key}</key><string>)[^<]+", lambda match: match[1] + value, source
        )
        if count != 1:
            raise ValueError(f"Expected one {key} in Info.plist.")
    readme = ROOT / "README.md"
    old = f"Codex-Context-Meter-{current['CFBundleShortVersionString']}-Universal.dmg"
    contents = readme.read_text()
    if contents.count(old) != 1:
        raise ValueError("README.md must list the current Universal DMG filename once.")
    path.write_text(source)
    readme.write_text(contents.replace(old, f"Codex-Context-Meter-{version}-Universal.dmg"))


def capture_history():
    with TemporaryDirectory(prefix="codex-context-fixture-") as folder:
        app = MACOS / "build" / f"{TITLE}.app"
        run("open", "-n", str(app), "--args", "--capture-demo", folder)
        source = Path(folder) / HISTORY.name
        for _ in range(60):
            if source.is_file():
                with source.open("rb") as file:
                    if file.read(8) == b"\x89PNG\r\n\x1a\n":
                        shutil.copyfile(source, ROOT / HISTORY)
                        return
            time.sleep(0.5)
    raise ValueError("Fixture capture did not finish. Run the script from a Mac GUI login.")


def verify_dmg(image, version):
    with TemporaryDirectory(prefix="codex-context-release-") as folder:
        run("hdiutil", "attach", str(image), "-readonly", "-nobrowse", "-mountpoint", folder)
        try:
            app = Path(folder) / f"{TITLE}.app"
            info = plistlib.loads((app / "Contents" / "Info.plist").read_bytes())
            metadata = current_plist()
            for key in ("CFBundleIdentifier", "CFBundleVersion", "CFBundleDisplayName",
                        "CFBundleShortVersionString", "LSMinimumSystemVersion"):
                if info[key] != metadata[key]:
                    raise ValueError(f"Unexpected {key} in the mounted DMG.")
            if info["CFBundleShortVersionString"] != version:
                raise ValueError("The DMG contains the wrong version.")
            if os.readlink(Path(folder) / "Applications") != "/Applications":
                raise ValueError("The Applications shortcut has an unexpected target.")
            run("xcrun", "lipo", str(app / "Contents" / "MacOS" / info["CFBundleExecutable"]),
                "-verify_arch", "arm64", "x86_64")
            run("codesign", "--verify", "--strict", str(app))
        finally:
            run("hdiutil", "detach", folder)


def prepare(version, current, capture, image, existing_draft, release_files, notes_file):
    modified = git("status", "--porcelain", "--no-renames", "--untracked-files=all").splitlines()
    notes_path = notes_file.resolve()
    if notes_path.is_relative_to(ROOT):
        untracked_note = "?? " + str(notes_path.relative_to(ROOT))
        modified = [line for line in modified if line != untracked_note]
    unexpected = [line[3:] for line in modified if line[3:] not in release_files]
    if unexpected:
        raise ValueError("Commit intended changes on main before releasing. Pending: " + ", ".join(unexpected))
    if existing_draft:
        if modified or not image.is_file() or current["CFBundleShortVersionString"] != version:
            raise ValueError("An unfinished draft needs the original release commit and local DMG.")
    else:
        update_metadata(version, current)
        run("./macos/check.sh")
        run("./macos/build.sh", "--dmg")
        if capture:
            capture_history()
    verify_dmg(image, version)


def publish(args):
    version = args.version.removeprefix("v")
    current = current_plist()
    if version_tuple(version) < version_tuple(current["CFBundleShortVersionString"]):
        raise ValueError("Use a version at least as new as Info.plist.")
    tag = f"v{version}"
    asset_name = f"Codex-Context-Meter-{version}-Universal.dmg"
    image = MACOS / "build" / f"{TITLE} {version} Universal.dmg"
    if not args.publish:
        print(f"Preview: {tag} → {REPO}\nDMG: {image}\nFixture: {'refresh Usage History' if args.capture_history else 'use checked-in screenshots'}")
        print("With --publish: update metadata, run checks, verify the mounted DMG, push main, upload to a draft, then publish.")
        return

    notes = args.notes_file.read_text().strip()
    if not notes:
        raise ValueError("The release notes file is empty.")
    if git("branch", "--show-current") != "main" or git("remote", "get-url", "origin") != ORIGIN:
        raise ValueError(f"Publish from main with origin set to {ORIGIN}.")
    github = GitHub()
    user = github.request("user", jq="{login, type, id}")
    if user["login"] != OWNER or user["type"] != "User":
        raise ValueError(f"Expected the personal GitHub account {OWNER}.")
    drafts = [item for item in github.request(
        API + "/releases?per_page=100", jq=f'[.[] | select(.tag_name == "{tag}")]'
    )]
    release = drafts[0] if drafts else None
    if release and not release["draft"]:
        raise ValueError(f"{tag} is already published. Use a new version.")
    if not release:
        try:
            github.request(API + "/git/ref/tags/" + tag)
        except GitHubError as error:
            if "HTTP 404" not in str(error):
                raise
        else:
            raise ValueError(f"GitHub already has tag {tag}.")

    git("fetch", "origin", "main")
    run("git", "merge-base", "--is-ancestor", "origin/main", "HEAD")
    release_files = ["macos/Info.plist", "README.md"]
    if args.capture_history:
        release_files.append(str(HISTORY))
    prepare(version, current, args.capture_history, image, release is not None, release_files, args.notes_file)
    data = image.read_bytes()
    digest = hashlib.sha256(data).hexdigest()
    git("add", "--", *release_files)
    git("diff", "--cached", "--check")
    if git("diff", "--cached", "--name-only"):
        email = f'{user["id"]}+{OWNER}@users.noreply.github.com'
        print(git("-c", f"user.email={email}", "commit", "-m", f"Prepare {tag}"))
    sha = git("rev-parse", "HEAD")
    if release and release["target_commitish"] != sha:
        raise ValueError("The draft points to a different commit. Restore its release checkout.")
    git("push", "origin", "main")
    if not release:
        body = (
            f"{notes}\n\nDownload **{asset_name}** and drag **{TITLE}.app** into **Applications**. "
            "Requires macOS 14 or later. The app supports Apple silicon and Intel; "
            "the default build is ad hoc signed and unnotarized.\n\n"
            f"SHA-256: `{digest}`\n"
        )
        release = github.request(API + "/releases", "POST", {
            "tag_name": tag, "target_commitish": sha, "name": f"{TITLE} {version}",
            "body": body, "draft": True, "prerelease": False
        })
    assets = release["assets"]
    if not assets:
        assets = github.upload(release["id"], tag, image, asset_name)
    if (len(assets) != 1 or assets[0]["name"] != asset_name or assets[0]["state"] != "uploaded"
            or assets[0]["size"] != len(data) or assets[0].get("digest", f"sha256:{digest}") != f"sha256:{digest}"):
        raise ValueError("The draft asset does not match the local DMG. Inspect the draft before retrying.")
    github.request(API + f"/releases/{release['id']}", "PATCH", {"draft": False, "make_latest": "true"})
    public = github.request(API + "/releases/tags/" + tag, fresh=True)
    commit = github.request(API + "/commits/" + tag, fresh=True)
    if public["draft"] or commit["sha"] != sha or [item["name"] for item in public["assets"]] != [asset_name]:
        raise ValueError("GitHub did not return the expected public release. Check the release before retrying.")
    print(public["html_url"])
    print(public["assets"][0]["browser_download_url"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("version", help="Release version, e.g. 1.0.5")
    parser.add_argument("--capture-history", action="store_true", help="Refresh the synthetic Usage History screenshot")
    parser.add_argument("--notes-file", type=Path, help="Markdown containing the release changes")
    parser.add_argument("--publish", action="store_true", help="Build and publish. Omit for a read-only preview.")
    args = parser.parse_args()
    if args.publish and not args.notes_file:
        parser.error("--notes-file is required with --publish")
    try:
        publish(args)
    except (OSError, subprocess.CalledProcessError, ValueError) as error:
        parser.exit(1, f"Release stopped: {error}\n")
