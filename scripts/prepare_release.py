#!/usr/bin/env python3
"""Prepare a MonitorBlock release the way AGENTS.md "Releases" describes.

  pending            exit 0 and print the number of Unreleased lines if there are any, else exit 1
  version            print the version in scripts/bundle_app.sh
  prepare --bump B   bump the version (B = patch, minor or major) and the build number, and move the
                     Unreleased entries under the new version in CHANGELOG.md; print the new version
  notes VERSION      print the release notes built from that version's CHANGELOG section

It only edits text files. It never builds, signs or runs anything.
"""
import argparse
import datetime
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
VERSION_FILE = "scripts/bundle_app.sh"
CHANGELOG = "CHANGELOG.md"
ZH_HEAD, EN_HEAD = "### 更新内容", "### What's new"


def read(root, rel):
    return (root / rel).read_text(encoding="utf-8")


def write(root, rel, text):
    (root / rel).write_text(text, encoding="utf-8")


def value(text, key):
    """The value of an Info.plist key in the heredoc of scripts/bundle_app.sh."""
    m = re.search(r"<key>%s</key>\s*<string>([^<]*)</string>" % re.escape(key), text)
    if not m:
        raise SystemExit(f"{key} not found in {VERSION_FILE}")
    return m.group(1)


def set_value(text, key, new):
    return re.sub(r"(<key>%s</key>\s*<string>)[^<]*(</string>)" % re.escape(key),
                  lambda m: m.group(1) + new + m.group(2), text, count=1)


def next_version(version, bump):
    major, minor, patch = (int(x) for x in version.split("."))
    if bump == "patch":
        return f"{major}.{minor}.{patch + 1}"
    if bump == "minor":
        return f"{major}.{minor + 1}.0"
    if bump == "major":
        return f"{major + 1}.0.0"
    raise SystemExit(f"Unknown bump {bump!r}: use patch, minor or major.")


def section(changelog, title):
    """(start, end) of the section `## title`, or `## title - DATE`, without its heading."""
    m = re.search(r"^## %s( - .*)?\n" % re.escape(title), changelog, re.M)
    if not m:
        raise SystemExit(f"No `## {title}` section in {CHANGELOG}")
    end = re.compile(r"^## ", re.M).search(changelog, m.end())
    return m.end(), end.start() if end else len(changelog)


def entries(changelog, title):
    """Chinese and English entries of a section. Headings and comments without entries are ignored."""
    a, b = section(changelog, title)
    text = re.sub(r"<!--.*?-->", "", changelog[a:b], flags=re.S)
    bodies = []
    for head in (ZH_HEAD, EN_HEAD):
        m = re.search(r"^%s[ \t]*\n(.*?)(?=^### |\Z)" % re.escape(head), text, re.M | re.S)
        body = m.group(1) if m else ""
        body = re.sub(r"^####+ .*\n\s*(?=^#|\Z)", "", body, flags=re.M)
        bodies.append(body.strip() if re.search(r"^\s*- \S", body, re.M) else "")
    return bodies


def pending(root=ROOT):
    zh, en = entries(read(root, CHANGELOG), "Unreleased")
    return len(re.findall(r"^\s*- \S", zh + "\n" + en, re.M))


def prepare(root, bump, today=None):
    script = read(root, VERSION_FILE)
    new = next_version(value(script, "CFBundleShortVersionString"), bump)
    build = int(value(script, "CFBundleVersion")) + 1

    changelog = read(root, CHANGELOG)
    zh, en = entries(changelog, "Unreleased")
    if not zh or not en:
        raise SystemExit(f"Unreleased in {CHANGELOG} needs entries under both `{ZH_HEAD}` and `{EN_HEAD}`.")
    today = today or datetime.date.today().isoformat()
    a, b = section(changelog, "Unreleased")
    write(root, CHANGELOG, changelog[:a] + f"\n{ZH_HEAD}\n\n{EN_HEAD}\n\n"
          f"## v{new} - {today}\n\n{ZH_HEAD}\n{zh}\n\n{EN_HEAD}\n{en}\n\n" + changelog[b:])

    script = set_value(script, "CFBundleShortVersionString", new)
    write(root, VERSION_FILE, set_value(script, "CFBundleVersion", str(build)))
    return new


def notes(root, version):
    zh, en = entries(read(root, CHANGELOG), f"v{version}")
    if not zh or not en:
        raise SystemExit(f"v{version} in {CHANGELOG} needs entries in Chinese and English.")
    return f"""Apple Silicon macOS 菜单栏工具 MonitorBlock v{version}。下载解压后将 MonitorBlock.app 拖入 /Applications 即可使用（首次打开如提示未知开发者，右键点击打开或在系统设置 -> 隐私与安全性中允许）。

## 更新内容
{zh}

## What's new
{en}

## 升级注意事项
- 需要 Apple Silicon 和 macOS 13 或更高版本。软件音量功能需要 macOS 14.2 或更高版本。
- 应用使用自签证书，未经 Apple 公证；自 v1.5.5 起各版本沿用同一签名。首次启动新版本时，可能需要右键点击应用并选择“打开”，或前往“系统设置 → 隐私与安全性”允许打开。
- 升级后 macOS 可能会再次请求授权，包括软件音量功能使用的音频捕获权限。从 v1.5.4 或更早版本升级时尤其如此。

## Upgrade notes
- Requires Apple Silicon and macOS 13 or later. Software volume control requires macOS 14.2 or later.
- The app is self-signed and not notarized by Apple. Releases since v1.5.5 use the same signature. On first launch of a new version, you may need to right-click the app and choose Open or allow it in System Settings → Privacy & Security.
- macOS may ask you to grant permissions again after upgrading, including audio capture access for software volume control. This is most likely when upgrading from v1.5.4 or earlier.

Download `MonitorBlock-macos-arm64.zip`, unzip, and drag MonitorBlock.app into /Applications. If macOS warns about an unidentified developer on first launch, right-click → Open, or allow it in System Settings → Privacy & Security.
"""


def main(argv=None):
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("--root", type=Path, default=ROOT)
    sub = p.add_subparsers(dest="cmd", required=True)
    sub.add_parser("pending")
    sub.add_parser("version")
    pp = sub.add_parser("prepare")
    pp.add_argument("--bump", choices=["patch", "minor", "major"], default="patch")
    pn = sub.add_parser("notes")
    pn.add_argument("version")
    args = p.parse_args(argv)

    if args.cmd == "pending":
        n = pending(args.root)
        print(n)
        return 0 if n else 1
    if args.cmd == "version":
        print(value(read(args.root, VERSION_FILE), "CFBundleShortVersionString"))
    elif args.cmd == "prepare":
        print(prepare(args.root, args.bump))
    elif args.cmd == "notes":
        sys.stdout.write(notes(args.root, args.version.removeprefix("v")))
    return 0


if __name__ == "__main__":
    sys.exit(main())
