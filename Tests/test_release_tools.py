"""The PR gate, the release preparation and the release decision follow AGENTS.md."""
from pathlib import Path
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest

project = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(project / "scripts"))
import pr_gate  # noqa: E402
import pr_report  # noqa: E402
import prepare_release  # noqa: E402
import release_check  # noqa: E402


def f(name, patch="", **more):
    return {"filename": name, "status": "modified", "patch": patch, **more}


BOTH = f("CHANGELOG.md", "@@ -9,2 +9,4 @@\n ### 更新内容\n+- 修复菜单栏。\n \n ### What's new\n+- Fix the menu bar.")
CODE = f("Sources/MonitorBlockCore/DisplayManager.swift")


class Gate(unittest.TestCase):
    def verdict(self, files, external=True, **options):
        return pr_gate.check(files, external, **options)["verdict"]

    def test_docs_only_is_ready(self):
        self.assertEqual(self.verdict([f("README.md")]), "ready")

    def test_user_visible_change_needs_both_changelog_lines(self):
        self.assertEqual(self.verdict([CODE]), "changes")
        self.assertEqual(self.verdict([CODE, f("CHANGELOG.md", "+- Fix it.")]), "changes")
        self.assertEqual(self.verdict([CODE, f("CHANGELOG.md", "+- 修复。")]), "changes")
        self.assertEqual(self.verdict([CODE, BOTH]), "ready")

    def test_no_changelog_label_skips_only_the_changelog_rule(self):
        self.assertEqual(self.verdict([CODE], no_changelog=True), "ready")
        self.assertEqual(self.verdict([f("LICENSE")], no_changelog=True), "blocked")
        self.assertEqual(self.verdict([f("build/x")], no_changelog=True), "changes")

    def test_protected_files(self):
        for name in ["LICENSE", ".github/workflows/ci.yml", ".github/import-macos-key.sh",
                     "scripts/bundle_app.sh", "scripts/release_check.py"]:
            self.assertEqual(self.verdict([f(name)], external=True), "blocked", name)
            self.assertEqual(self.verdict([f(name)], external=False), "owner", name)
        self.assertEqual(self.verdict([f("COPYING", previous_filename="LICENSE")]), "blocked")

    def test_release_pr(self):
        script = f("scripts/bundle_app.sh", "@@ -50,5 +50,5 @@\n     <key>CFBundleShortVersionString</key>\n"
                   "-    <string>1.5.5</string>\n+    <string>1.5.6</string>\n     <key>CFBundleVersion</key>\n"
                   "-    <string>17</string>\n+    <string>18</string>")
        log = f("CHANGELOG.md", "+## v1.5.6 - 2026-12-22")
        self.assertEqual(self.verdict([script, log], False, release="1.5.6"), "ready")
        self.assertEqual(self.verdict([script, log], False, release="1.5.7"), "changes")
        self.assertEqual(self.verdict([script], False, release="1.5.6"), "changes")
        self.assertEqual(self.verdict([script, log, CODE], False, release="1.5.6"), "owner")
        signing = dict(script, patch=script["patch"] + "\n-codesign --verify x")
        self.assertEqual(self.verdict([signing, log], False, release="1.5.6"), "owner")


class Report(unittest.TestCase):
    def test_owner_approval_only_overrides_owner(self):
        self.assertEqual(pr_report.final_verdict({"verdict": "owner"}, owner_approved=True), "ready")
        for verdict in ("owner", "changes", "blocked"):
            self.assertEqual(pr_report.final_verdict({"verdict": verdict}), verdict)
        self.assertEqual(pr_report.final_verdict({"verdict": "changes"}, owner_approved=True), "changes")
        self.assertEqual(pr_report.final_verdict({"verdict": "blocked"}, owner_approved=True), "blocked")

    def test_body_has_marker_and_reasons(self):
        text = pr_report.body("changes", ["Add a CHANGELOG line."])
        self.assertTrue(text.startswith(pr_report.MARKER))
        self.assertIn("- Add a CHANGELOG line.", text)
        # The workflow finds its comment by this marker.
        self.assertIn(pr_report.MARKER, (project / ".github/workflows/pr-review.yml").read_text(encoding="utf-8"))


class Prepare(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)
        (self.root / "scripts").mkdir()
        shutil.copy(project / prepare_release.VERSION_FILE, self.root / prepare_release.VERSION_FILE)
        # Start from an empty Unreleased section, whatever the real CHANGELOG holds today.
        self.unreleased("### 更新内容\n\n### What's new")

    def unreleased(self, body):
        text = (project / "CHANGELOG.md").read_text(encoding="utf-8")
        a, b = prepare_release.section(text, "Unreleased")
        (self.root / "CHANGELOG.md").write_text(f"{text[:a]}\n{body}\n\n{text[b:]}", encoding="utf-8")

    def plist(self):
        text = (self.root / prepare_release.VERSION_FILE).read_text(encoding="utf-8")
        return plistlib.loads(text.split("<<'EOF'\n")[1].split("\nEOF\n")[0].encode())

    def test_next_version(self):
        self.assertEqual(prepare_release.next_version("1.5.9", "patch"), "1.5.10")
        self.assertEqual(prepare_release.next_version("1.5.9", "minor"), "1.6.0")
        self.assertEqual(prepare_release.next_version("1.5.9", "major"), "2.0.0")

    def test_prepare_moves_entries_and_bumps(self):
        self.unreleased("### 更新内容\n- 修复一个问题。\n\n### What's new\n\n#### Empty\n\n#### Fixes\n- Fix a thing.")
        before, old_log = self.plist(), (self.root / "CHANGELOG.md").read_text(encoding="utf-8")
        self.assertEqual(prepare_release.pending(self.root), 2)
        new = prepare_release.prepare(self.root, "patch", today="2026-12-24")
        after, log = self.plist(), (self.root / "CHANGELOG.md").read_text(encoding="utf-8")

        self.assertEqual(new, prepare_release.next_version(before["CFBundleShortVersionString"], "patch"))
        self.assertEqual(after, {**before, "CFBundleShortVersionString": new,
                                 "CFBundleVersion": str(int(before["CFBundleVersion"]) + 1)})
        self.assertIn("## Unreleased\n\n### 更新内容\n\n### What's new\n\n"
                      f"## v{new} - 2026-12-24\n\n### 更新内容\n- 修复一个问题。\n\n"
                      "### What's new\n#### Fixes\n- Fix a thing.\n\n## v", log)
        old = f"## v{before['CFBundleShortVersionString']} - "
        self.assertEqual(log[log.index(old):], old_log[old_log.index(old):])
        self.assertEqual(prepare_release.pending(self.root), 0)

        notes = prepare_release.notes(self.root, new)
        order = [f"MonitorBlock v{new}。", "## 更新内容\n- 修复一个问题。", "## What's new\n#### Fixes\n- Fix a thing.",
                 "## 升级注意事项", "未经 Apple 公证", "## Upgrade notes", "not notarized", "Download `MonitorBlock"]
        self.assertEqual(sorted(order, key=notes.index), order)

    def test_prepare_refuses_empty_or_one_language(self):
        for body in ["### 更新内容\n\n### What's new", "", "### 更新内容\n- 修复。\n\n### What's new",
                     "### 更新内容\n<!--\n- 示例\n-->\n\n### What's new\n#### Fixes\n"]:
            self.unreleased(body)
            before = (self.root / "CHANGELOG.md").read_text(encoding="utf-8")
            with self.assertRaises(SystemExit):
                prepare_release.prepare(self.root, "patch")
            self.assertEqual((self.root / "CHANGELOG.md").read_text(encoding="utf-8"), before)

    def test_notes_exist_for_the_current_version(self):
        version = self.plist()["CFBundleShortVersionString"]
        self.assertIn(f"MonitorBlock v{version}", prepare_release.notes(project, version))


class Decide(unittest.TestCase):
    PASSED = ("completed", "success")

    def decide(self, published=False, tag_sha=None, ci=PASSED):
        return release_check.decide("abc", "v1.5.6", published, tag_sha, ci)[0]

    def test_already_published(self):
        self.assertEqual(self.decide(published=True, tag_sha="abc"), "nothing")
        self.assertEqual(self.decide(published=True, tag_sha="abc", ci=("completed", "failure")), "nothing")

    def test_not_yet_released(self):
        self.assertEqual(self.decide(), "release")

    def test_tag_without_release(self):
        self.assertEqual(self.decide(tag_sha="abc"), "release")
        self.assertEqual(self.decide(tag_sha="def"), "fail")

    def test_ci_still_running(self):
        self.assertEqual(self.decide(ci=("in_progress", "null")), "wait")
        self.assertEqual(self.decide(ci=("queued", "null")), "wait")

    def test_ci_failed_or_missing(self):
        self.assertEqual(self.decide(ci=("completed", "failure")), "fail")
        self.assertEqual(self.decide(ci=("completed", "cancelled")), "fail")
        self.assertEqual(self.decide(ci=None), "fail")


class ReleaseCommit(unittest.TestCase):
    def setUp(self):
        root = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, root)
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(root)
        self.git("init", "-q", "-b", "main")
        (root / "scripts").mkdir()

    def git(self, *args):
        return release_check.run("git", "-c", "user.name=t", "-c", "user.email=t@example.com",
                                 "-c", "commit.gpgsign=false", *args)

    def commit(self, version, extra=""):
        Path(prepare_release.VERSION_FILE).write_text(
            f"<key>CFBundleShortVersionString</key>\n<string>{version}</string>\n{extra}", encoding="utf-8")
        self.git("add", "-A")
        self.git("commit", "-q", "--allow-empty", "-m", version + extra)
        return self.git("rev-parse", "HEAD")

    def test_first_commit_with_the_current_version(self):
        first = self.commit("1.0.0")
        self.assertEqual(release_check.release_commit(), (first, "1.0.0"))
        release = self.commit("1.0.1")
        self.commit("1.0.1", "# a later change to the same file")
        self.commit("1.0.1", "# a later change to the same file")
        self.assertEqual(release_check.release_commit(), (release, "1.0.1"))

    def test_merge_commit_is_the_release_commit(self):
        self.commit("1.0.0")
        self.git("switch", "-q", "-c", "release/v1.0.1")
        self.commit("1.0.1")
        self.git("switch", "-q", "main")
        self.git("merge", "-q", "--no-ff", "-m", "merge", "release/v1.0.1")
        self.assertEqual(release_check.release_commit(), (self.git("rev-parse", "HEAD"), "1.0.1"))


if __name__ == "__main__":
    unittest.main()
