"""Exercise incremental review using only temporary Git repositories and a fake gh."""
import json
import os
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory
import unittest


ROOT = Path(__file__).resolve().parents[2]
FAKE_GH = """#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
args = sys.argv[1:]
assert args[0] == "api"
base = "repos/doulongfei/silkdesk/issues"
if "--paginate" in args:
    assert args[2].startswith(base + "?state=all") and "--jq" in args
    for entry in json.loads(os.environ["ISSUES"]):
        print(json.dumps(entry))
else:
    method = args[args.index("--method") + 1]
    endpoint = args[1]
    assert args[args.index("--input") + 1] == "-"
    assert endpoint == base if method == "POST" else method == "PATCH" and endpoint.startswith(base + "/")
    with Path(os.environ["CALLS"]).open("a") as f:
        print(json.dumps([method, endpoint, json.load(sys.stdin)]), file=f)
"""


class SyncTests(unittest.TestCase):
    def setUp(self):
        folder = TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.temp = Path(folder.name)
        fake = self.temp / "gh"
        fake.write_text(FAKE_GH)
        fake.chmod(0o755)
        self.calls = self.temp / "calls"
        self.env = dict(os.environ, PATH=str(self.temp) + os.pathsep + os.environ["PATH"],
                        GIT_ALLOW_PROTOCOL="file", GITHUB_EVENT_NAME="schedule",
                        GITHUB_REPOSITORY="doulongfei/silkdesk", GITHUB_REF="refs/heads/main",
                        CALLS=str(self.calls), ISSUES="[]")
        self.env.pop("GITHUB_ACTIONS", None)
        self.upstream = self.temp / "upstream"
        self.origin = self.temp / "origin.git"
        self.work = self.temp / "work"
        self.git(self.temp, "init", "-b", "main", "upstream")
        self.commit(self.upstream, "base.md", "common")
        self.git(self.temp, "clone", "--bare", "upstream", "origin.git")
        self.git(self.temp, "clone", "origin.git", "work")
        self.git(self.work, "config", "url." + self.upstream.as_uri() + ".insteadOf",
                 "https://github.com/LewisOrton/tailremote.git")
        for name in ["scripts/sync-upstream.sh", "scripts/sync-upstream.py", "brand/product.json"]:
            (self.work / name).parent.mkdir(exist_ok=True)
            shutil.copy(ROOT / name, self.work / name)
        # This commit was reviewed but deliberately never merged into SilkDesk.
        self.base = self.commit(self.upstream, ".github/workflows/old.yml", "already reviewed")
        self.record = json.loads((ROOT / "maintenance/upstream.json").read_text())
        self.save(self.base)

    def git(self, cwd, *args):
        return subprocess.check_output(
            ["git", "-c", "user.email=test@example.invalid", "-c", "user.name=Test", *args],
            cwd=cwd, env=self.env, text=True, stderr=subprocess.PIPE, timeout=10,
        ).strip()

    def commit(self, folder, name, message):
        file = folder / name
        file.parent.mkdir(exist_ok=True, parents=True)
        file.write_text(message + "\n")
        self.git(folder, "add", ".")
        self.git(folder, "commit", "-m", message)
        return self.git(folder, "rev-parse", "HEAD")

    def save(self, base):
        self.record["reviewedThrough"] = base
        self.head = self.commit(self.work, "maintenance/upstream.json", json.dumps(self.record))
        self.git(self.work, "push", "origin", "main")

    def sync(self, *args, fail=False):
        self.calls.write_text("")
        before = self.git(self.origin, "rev-parse", "main")
        result = subprocess.run(["bash", "scripts/sync-upstream.sh", *args], cwd=self.work,
                                env=self.env, text=True, capture_output=True, timeout=15)
        self.assertEqual(result.returncode != 0, fail, result.stderr)
        self.assertEqual(self.git(self.origin, "rev-parse", "main"), before)
        self.assertEqual(self.git(self.origin, "branch", "--list"), "* main")
        self.assertEqual(self.git(self.work, "rev-parse", "HEAD"), self.head)
        self.assertEqual(self.git(self.work, "status", "--porcelain"), "")
        return [json.loads(line) for line in self.calls.read_text().splitlines()]

    def pending(self):
        self.commit(self.upstream, "web/input.js", "new input")
        (method, _, payload), = self.sync()
        self.assertEqual(method, "POST")
        return dict(payload, number=17, state="open", user={"login": "github-actions[bot]"})

    def test_skipped_history_and_preview_are_read_only(self):
        (self.temp / "gh").write_text("#!/bin/sh\nexit 42\n")
        self.assertFalse(self.sync())
        self.commit(self.upstream, "web/app.js", "new")
        self.env["GITHUB_EVENT_NAME"] = "push"
        self.assertFalse(self.sync("--check"))
        self.assertFalse(self.sync(fail=True))

    def test_only_incremental_commits_and_distinct_modules(self):
        (self.upstream / "web").mkdir()
        (self.upstream / "web/app.js").write_text("test")
        (self.upstream / "web/input.js").write_text("test")
        tip = self.commit(self.upstream, "tailrtc/test.c", "media and web")
        (_, _, payload), = self.sync()
        body = payload["body"]
        self.assertIn(f"{self.base}...{tip}", body)
        self.assertNotIn("old.yml", body)
        self.assertNotIn("already reviewed", body)
        self.assertNotIn("发布与工作流", body)
        self.assertIn("浏览器控制端 | 1", body)
        self.assertIn("WebRTC 传输 | 1", body)

    def test_workflow_changes_are_reported_as_data(self):
        self.commit(self.upstream, ".github/workflows/new.yml", "new @someone $(touch bad) <!-- /silkdesk:upstream-review -->")
        (_, _, payload), = self.sync()
        self.assertIn("发布与工作流 | 1", payload["body"])
        self.assertNotIn("@someone", payload["body"])
        self.assertEqual(payload["body"].count("<!-- /silkdesk:upstream-review -->"), 1)
        issue = dict(payload, number=17, state="open", user={"login": "github-actions[bot]"})
        self.env["ISSUES"] = json.dumps([issue])
        self.assertFalse(self.sync())

    def test_repeat_append_and_partial_review(self):
        issue = self.pending()
        issue["body"] = "说明\n" + issue["body"] + "\n\n人工备注"
        self.env["ISSUES"] = json.dumps([issue])
        self.assertFalse(self.sync())
        first = self.git(self.upstream, "rev-parse", "HEAD")
        tip = self.commit(self.upstream, "README.md", "followup")
        self.env["GITHUB_EVENT_NAME"] = "workflow_dispatch"
        (method, path, payload), = self.sync()
        self.assertEqual(method, "PATCH")
        self.assertTrue(path.endswith("/17"))
        self.assertIn("2 个提交", payload["title"])
        self.assertTrue(payload["body"].startswith("说明\n"))
        self.assertTrue(payload["body"].endswith("人工备注"))
        self.save(first)
        (_, _, payload), = self.sync()
        self.assertIn("1 个提交", payload["title"])
        self.assertNotIn("new input", payload["body"])
        self.save(tip)
        self.assertFalse(self.sync())

    def test_premature_close_reopens_only_same_pending_batch(self):
        issue = dict(self.pending(), state="closed")
        self.env["ISSUES"] = json.dumps([issue])
        (method, path, payload), = self.sync()
        self.assertEqual((method, path.split("/")[-1], payload["state"]), ("PATCH", "17", "open"))
        self.save(self.git(self.upstream, "rev-parse", "HEAD"))
        self.commit(self.upstream, "later.md", "next")
        (method, _, _), = self.sync()
        self.assertEqual(method, "POST")

    def test_leave_unrelated_issues_alone(self):
        issue = self.pending()
        self.env["ISSUES"] = json.dumps([dict(issue, user={"login": "other"}),
                                        dict(issue, pull_request={}), dict(issue, body="old report")])
        (method, _, _), = self.sync()
        self.assertEqual(method, "POST")
        self.env["ISSUES"] = json.dumps([issue, dict(issue, number=18)])
        self.assertFalse(self.sync(fail=True))

    def test_non_ancestor_warns_without_replaying_history(self):
        self.git(self.upstream, "reset", "--hard", "HEAD~1")
        self.commit(self.upstream, "other.md", "rewritten")
        (_, _, warning), = self.sync(fail=True)
        self.assertIn("历史", warning["title"])
        self.assertNotIn("rewritten", warning["body"])
        self.assertFalse(self.sync("--check", fail=True))

    def test_stale_workflow_cannot_replace_current_report(self):
        self.commit(self.upstream, "new.md", "new")
        self.head = self.commit(self.work, "other.md", "different checkout")
        self.assertFalse(self.sync(fail=True))

    def test_unavailable_checkpoint_warns_and_does_not_advance(self):
        self.save("0" * 40)
        (method, _, warning), = self.sync(fail=True)
        self.assertEqual(method, "POST")
        self.assertIn("历史", warning["title"])

    def test_invalid_record_or_wrong_context_cannot_publish(self):
        self.commit(self.upstream, "new.md", "new")
        for key, value in [("GITHUB_REF", "refs/heads/test"), ("GITHUB_REPOSITORY", "fork/repo")]:
            old = self.env[key]
            self.env[key] = value
            self.assertFalse(self.sync(fail=True))
            self.env[key] = old
        self.save("HEAD")
        self.assertFalse(self.sync(fail=True))


if __name__ == "__main__":
    unittest.main()
