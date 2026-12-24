#!/usr/bin/env python3
"""Prepare one reviewable stable approval and the matching public files. Never push or sign."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
APPROVAL = ROOT / "releases/approved-stable.json"
VERSION = r"[0-9]+\.[0-9]+\.[0-9]+"
FEEDS = ("stable.json", "beta.json")


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def render(version, dmg_sha, intel_sha):
    """Update only release fields. Keep historical versions in upgrade instructions."""
    repo = "https://github.com/doulongfei/silkdesk/releases"
    base = f"SilkDesk-{version}-arm64.dmg"
    intel = f"SilkDesk-{version}-x86_64.dmg"
    links = [
        (re.escape(repo) + rf"/download/v{VERSION}/SilkDesk-{VERSION}-x86_64\.dmg", f"{repo}/download/v{version}/{intel}"),
        (re.escape(repo) + rf"/download/v{VERSION}/SilkDesk-{VERSION}-arm64\.dmg", f"{repo}/download/v{version}/{base}"),
        (re.escape(repo) + rf"/tag/v{VERSION}", f"{repo}/tag/v{version}"),
    ]
    rules = {
        "site/index.html": links + [
            (r'<p class="fingerprint intel"><code>[0-9a-f]{64}</code>', f'<p class="fingerprint intel"><code>{intel_sha}</code>'),
            (rf"macOS · {VERSION} 正式版", f"macOS · {version} 正式版"),
            (rf"确认版本为 {VERSION} 后", f"确认版本为 {version} 后"),
            (r'<p class="fingerprint"><code>[0-9a-f]{64}</code>', f'<p class="fingerprint"><code>{dmg_sha}</code>'),
        ],
        "README.md": links + [(rf"正式版 \[{VERSION}\]", f"正式版 [{version}]")],
        "docs/README.en.md": links + [
            (rf"Download {VERSION} for Intel", f"Download {version} for Intel"),
            (rf"Download {VERSION} for Apple Silicon", f"Download {version} for Apple Silicon"),
            (rf"SilkDesk {VERSION} targets", f"SilkDesk {version} targets"),
        ],
        "docs/Guide.md": [
            (rf"可直接更新到 {VERSION}", f"可直接更新到 {version}"),
            (rf"版本应显示为 `v{VERSION}`", f"版本应显示为 `v{version}`"),
            (rf"shasum -a 256 SilkDesk-{VERSION}-x86_64\.dmg", f"shasum -a 256 {intel}"),
            (rf"shasum -a 256 SilkDesk-{VERSION}-arm64\.dmg", f"shasum -a 256 {base}"),
        ],
        "docs/Permissions-Upgrade.zh-CN.md": [
            (rf"# 在线升级到 SilkDesk {VERSION}", f"# 在线升级到 SilkDesk {version}"),
            (rf"核对目标为 `{VERSION}`", f"核对目标为 `{version}`"),
            (rf"应显示 `v{VERSION}`", f"应显示 `v{version}`"),
            (rf"清单都提供 {VERSION}", f"清单都提供 {version}"),
        ],
    }
    for name, edits in rules.items():
        path = ROOT / name
        text = path.read_text(encoding="utf-8")
        for pattern, replacement in edits:
            text, count = re.subn(pattern, lambda _: replacement, text)
            expected = 2 if pattern in (links[0][0], links[1][0]) and name in ("site/index.html", "README.md") else 1
            require(count == expected, f"{name}: expected {expected} matches for {pattern}, got {count}")
        yield path, text.encode()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("dist", type=Path, help="Extracted SilkDesk-macOS artifact")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--run", type=int, help="Build run for the checked-out candidate")
    mode.add_argument("--check", action="store_true", help="Verify the published files without writing")
    args = parser.parse_args()
    dist = args.dist.resolve()
    old = json.loads(APPROVAL.read_bytes())
    product = json.loads((ROOT / "brand/product.json").read_bytes())
    version = product["version"]
    require(product["channel"] == "stable" and re.fullmatch(VERSION, version), "Stable builds only")
    if args.check:
        commit, run, prior = old["commit"], old["buildRun"], old["previous"]
    else:
        commit = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
        run = args.run
        last = json.loads(subprocess.check_output(["git", "show", "HEAD:releases/approved-stable.json"], cwd=ROOT))
        prior = {key: last[key] for key in ("version", "dmgSHA256")}
    require(re.fullmatch(r"[0-9a-f]{40}", commit) and type(run) is int and run > 0, "Invalid build")
    require(re.fullmatch(VERSION, prior["version"]) and re.fullmatch(r"[0-9a-f]{64}", prior["dmgSHA256"]),
            "Invalid previous release")
    require(tuple(map(int, version.split("."))) > tuple(map(int, prior["version"].split("."))), "Version must increase")
    subprocess.run(["node", "scripts/sign-feed.mjs", "verify", str(dist)], cwd=ROOT,
                   env={**os.environ, "EXPECTED_COMMIT": commit}, check=True)
    digest = sha(dist / f"SilkDesk-{version}-arm64.dmg")
    intel_digest = sha(dist / f"SilkDesk-{version}-x86_64.dmg")
    approval = {"intelDmgSHA256": intel_digest, "version": version, "commit": commit, "buildRun": run, "dmgSHA256": digest,
                "feedSHA256": {name: sha(dist / name) for name in FEEDS}, "previous": prior}
    files = dict(render(version, digest, intel_digest))
    for name in FEEDS:
        files[ROOT / "site/updates" / name] = (dist / name).read_bytes()
    files[APPROVAL] = (json.dumps(approval, indent=2) + "\n").encode()
    for path, content in files.items():
        if path.read_bytes() == content:
            continue
        require(not args.check, f"Release file is out of sync: {path.relative_to(ROOT)}")
        path.write_bytes(content)
        print(path.relative_to(ROOT))
    print(f"SilkDesk {version} @ {commit}, run {run}, DMG {digest}")


if __name__ == "__main__":
    main()
