"""Exercise upstream review policy using temporary Git repositories and a fake gh."""
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
import unittest


ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts/sync-upstream.sh"
FAKE_GH = """#!/bin/bash
set -eu
echo "$@" >> "$CALLS"
case "$1 $2" in
  "pr list") if test "$EXIST" == yes; then echo 42; fi ;;
  "pr create") [[ " $* " == *" --draft "* ]] && [[ " $* " == *" --base main "* ]] ;;
  "issue create"|"issue list") exit 0 ;;
  *) exit 1 ;;
esac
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
        self.env = dict(
            os.environ,
            PATH=str(self.temp) + os.pathsep + os.environ["PATH"],
            GIT_ALLOW_PROTOCOL="file",
            GITHUB_EVENT_NAME="schedule",
            GITHUB_REPOSITORY="doulongfei/silkdesk",
            GITHUB_REF="refs/heads/main",
            CALLS=str(self.calls),
            EXIST="no",
        )
        self.original = self.temp / "original"
        self.origin = self.temp / "origin.git"
        self.work = self.temp / "work"
        self.git(self.temp, "init", "-b", "main", "original")
        self.commit(self.original, "base.md", "base")
        self.git(self.temp, "clone", "--bare", "original", "origin.git")
        self.git(self.temp, "clone", "origin.git", "work")
        self.git(self.work, "config", "url." + self.original.as_uri() + ".insteadOf",
                 "https://github.com/LewisOrton/tailremote.git")
        self.commit(self.work, "base.md", "local")
        self.git(self.work, "push", "origin", "main")
        self.base = self.git(self.work, "rev-parse", "main")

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

    def check_sync(self, *, draft=False, issue=False):
        result = subprocess.run(
            ["bash", str(SCRIPT)], cwd=self.work, env=self.env, text=True,
            capture_output=True, timeout=15,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        log = self.calls.read_text() if self.calls.exists() else ""
        for repo in [self.origin, self.work]:
            self.assertEqual(self.git(repo, "rev-parse", "main"), self.base)
        self.assertEqual(log.count("pr create"), int(draft))
        self.assertEqual(log.count("issue create"), int(issue))
        self.assertNotIn("pr merge", log)
        self.assertNotIn("pr review", log)
        branches = self.git(self.origin, "branch", "--list", "upstream-sync/*")
        self.assertEqual(bool(branches), draft)
        if draft:
            self.assertIn("--draft", log)
            upstream = self.git(self.original, "rev-parse", "main")
            self.git(self.origin, "merge-base", "--is-ancestor", upstream, branches.strip())

    def test_unchanged(self):
        self.check_sync()

    def test_clean_merge_creates_only_a_draft(self):
        self.commit(self.original, "contribution.md", "upstream")
        self.check_sync(draft=True)

    def test_conflict_is_reported(self):
        self.commit(self.original, "base.md", "conflict")
        self.check_sync(issue=True)

    def test_workflow_change_is_reported(self):
        self.commit(self.original, ".github/workflows/job.yml", "new workflow")
        self.check_sync(issue=True)

    def test_existing_pull_is_not_duplicated(self):
        self.env["EXIST"] = "yes"
        self.commit(self.original, "contribution.md", "upstream")
        self.check_sync()


if __name__ == "__main__":
    unittest.main()
