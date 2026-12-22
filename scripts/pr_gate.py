#!/usr/bin/env python3
"""Check a pull request against the merge bar in AGENTS.md.

Input: the JSON array from `gh api repos/{repo}/pulls/{n}/files` (filename, status, patch).
Output: one JSON object, {"verdict": ..., "reasons": [...]}, where verdict is
  ready    nothing in the rules stops it (CI and the review still have to pass),
  changes  the author has something small to fix,
  owner    the owner must decide (protected files on a maintainer's PR, an unusual release PR),
  blocked  an external PR touches files only the owner may change.

The rules only look at file names and changed lines, never run PR code.
"""
import argparse
import fnmatch
import json
import re
import sys

VERSION_FILE = "scripts/bundle_app.sh"
# LICENSE, CI, and the scripts that build, sign, release and check pull requests.
PROTECTED = ["LICENSE", ".github/*", "scripts/*"]
# Files users would notice a change in.
USER_VISIBLE = ["Sources/*", "Resources/*"]
JUNK = ["build/*", ".build/*", ".swiftpm/*", "*.DS_Store", "*.xcuserstate", "*xcuserdata/*",
        ".claude/settings.local.json", "*.zip", "*.pyc"]
CJK = re.compile(r"[\u4e00-\u9fff]")


def matches(name, patterns):
    return any(fnmatch.fnmatchcase(name, p) for p in patterns)


def changed_lines(file, signs):
    # GitHub's patch has no +++/--- header lines.
    return [l[1:].strip() for l in (file.get("patch") or "").splitlines() if l[:1] and l[0] in signs]


def check(files, external, release=None, no_changelog=False):
    """release: the version of a release/vX.Y.Z PR from this repository, else None."""
    by_name = {f["filename"]: f for f in files}
    # A rename also touches the old path.
    names = sorted(set(by_name) | {f["previous_filename"] for f in files if f.get("previous_filename")})
    changelog = by_name.get("CHANGELOG.md", {})
    script = by_name.get(VERSION_FILE, {})
    blocked, owner, changes = [], [], []

    if release:
        extra = [n for n in names if n not in ("CHANGELOG.md", VERSION_FILE)]
        if extra:
            owner.append("The release PR changes files a release should not touch: " + ", ".join(extra))
        if any(not re.fullmatch(r"<string>[\d.]+</string>", l) for l in changed_lines(script, "+-")):
            owner.append(f"The release PR changes more than the version lines in {VERSION_FILE}.")
        if (f"<string>{release}</string>" not in changed_lines(script, "+")
                or not any(l.startswith(f"## v{release} - ") for l in changed_lines(changelog, "+"))):
            changes.append(f"The branch name says {release}, but {VERSION_FILE} and CHANGELOG.md do not both add "
                           "that version. Use scripts/prepare_release.py prepare.")
        return verdict(blocked, owner, changes)

    protected = [n for n in names if matches(n, PROTECTED)]
    if protected:
        msg = "Touches protected files: " + ", ".join(protected)
        (blocked if external else owner).append(msg)

    junk = [n for n in names if matches(n, JUNK)]
    if junk:
        changes.append("Remove generated or local files: " + ", ".join(junk))

    # A maintainer's `no-changelog` label says users cannot notice the change. Only this rule is skipped.
    if not no_changelog and any(matches(n, USER_VISIBLE) for n in names):
        bullets = [l for l in changed_lines(changelog, "+") if l.startswith("- ")]
        has_zh = any(CJK.search(b) for b in bullets)
        has_en = any(not CJK.search(b) for b in bullets)
        if not (has_zh and has_en):
            changes.append("Add one line to both lists under Unreleased in CHANGELOG.md "
                           "(更新内容 and What's new), unless users cannot notice the change.")

    return verdict(blocked, owner, changes)


def verdict(blocked, owner, changes):
    for name, reasons in (("blocked", blocked), ("owner", owner), ("changes", changes)):
        if reasons:
            return {"verdict": name, "reasons": blocked + owner + changes}
    return {"verdict": "ready", "reasons": []}


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("files", help="JSON file from the pulls/{n}/files API, or - for stdin")
    p.add_argument("--external", action="store_true", help="the author is not a maintainer")
    p.add_argument("--release-pr", metavar="VERSION", help="the PR is the release PR of this version")
    p.add_argument("--no-changelog", action="store_true",
                   help="a maintainer labelled the PR no-changelog: users cannot notice the change")
    args = p.parse_args(argv)
    text = sys.stdin.read() if args.files == "-" else open(args.files, encoding="utf-8").read()
    data = json.loads(text)
    # `gh api --paginate --slurp` gives a list of pages.
    if data and isinstance(data[0], list):
        data = [f for page in data for f in page]
    print(json.dumps(check(data, args.external, args.release_pr, args.no_changelog), ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
