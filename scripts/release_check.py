#!/usr/bin/env python3
"""Decide whether the version on main should be released now. Used by .github/workflows/release.yml.

Run it in a full clone of main with GH_TOKEN and GITHUB_REPOSITORY set. It only reads. It prints the
decision, writes release, sha, version, tag and tag_exists to GITHUB_OUTPUT, and exits 1 when a person
has to act. DRY_RUN=true always answers release=true and only reports what a real run would do.
"""
import os
import subprocess
import sys

import prepare_release

RELEASE, NOTHING, WAIT, FAIL = "release", "nothing", "wait", "fail"


def run(*cmd):
    return subprocess.run(cmd, check=True, stdout=subprocess.PIPE, text=True).stdout.strip()


def version_at(commit):
    shown = subprocess.run(["git", "show", f"{commit}:{prepare_release.VERSION_FILE}"],
                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    if shown.returncode != 0:
        return None
    return prepare_release.value(shown.stdout, "CFBundleShortVersionString")


def release_commit():
    """The commit on main that introduced the current version, and that version."""
    version, found = version_at("HEAD"), None
    commits = run("git", "rev-list", "--first-parent", "HEAD", "--", prepare_release.VERSION_FILE)
    for commit in commits.splitlines():
        if version_at(commit) != version:
            break
        found = commit
    return found, version


def decide(sha, tag, published, tag_sha, ci):
    """published: a public release exists. tag_sha: the commit the tag points at, or None.
    ci: (status, conclusion) of the latest CI push run for sha, or None."""
    if published:
        return NOTHING, f"{tag} is already published."
    if tag_sha and tag_sha != sha:
        return FAIL, (f"Tag {tag} points at {tag_sha}, not at the release commit {sha}, and has no published "
                      "release. Release the next patch version instead.")
    if ci is None:
        return FAIL, f"No CI run on main for the release commit {sha}."
    status, conclusion = ci
    if status != "completed":
        return WAIT, f"CI for the release commit {sha} has not finished. {tag} is released when it passes."
    if conclusion != "success":
        return FAIL, (f"CI for the release commit {sha} concluded {conclusion}. Re-run it, or release the next "
                      "patch version with a fix.")
    return RELEASE, f"{'Resuming' if tag_sha else 'Releasing'} {tag} from {sha}."


def main():
    repo = os.environ["GITHUB_REPOSITORY"]
    dry_run = os.environ.get("DRY_RUN") == "true"
    sha, version = release_commit()
    tag = f"v{version}"

    published = tag in run("gh", "api", f"repos/{repo}/releases?per_page=100", "--paginate",
                           "--jq", ".[] | select(.draft | not) | .tag_name").splitlines()
    # An annotated tag has a second line, `^{}`, with the commit.
    refs = run("git", "ls-remote", "origin", f"refs/tags/{tag}", f"refs/tags/{tag}^{{}}").splitlines()
    tag_sha = refs[-1].split()[0] if refs else None
    ci = run("gh", "api", f"repos/{repo}/actions/workflows/ci.yml/runs?head_sha={sha}&event=push&branch=main",
             "--jq", '.workflow_runs[0] // empty | "\\(.status) \\(.conclusion)"')

    action, message = decide(sha, tag, published, tag_sha, tuple(ci.split()) if ci else None)
    if dry_run:
        print(f"::notice::Dry run of {tag} from {sha}. A real run would decide: {action}. {message}")
        action = RELEASE
    else:
        print({FAIL: "::error::", WAIT: "::notice::"}.get(action, "") + message)
    if action == RELEASE and os.environ.get("GITHUB_OUTPUT"):
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
            out.write(f"release=true\nsha={sha}\nversion={version}\ntag={tag}\n"
                      f"tag_exists={'true' if tag_sha else 'false'}\n")
    return 1 if action == FAIL else 0


if __name__ == "__main__":
    sys.exit(main())
