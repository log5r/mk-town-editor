"""Exercise the push decision against local merges without contacting GitHub."""

import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import ci_reuse


class MergeCheckTests(unittest.TestCase):
    def git(self, *args):
        return subprocess.check_output(["git", *args], stderr=subprocess.PIPE, text=True).strip()

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.addCleanup(os.chdir, os.getcwd())
        os.chdir(temp.name)
        env = patch.dict(os.environ, {"PATH": os.environ["PATH"], "HOME": temp.name,
                                     "GIT_CONFIG_NOSYSTEM": "1", "GITHUB_EVENT_PATH": "event.json",
                                     "GITHUB_OUTPUT": "output"}, clear=True)
        env.start()
        self.addCleanup(env.stop)
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.name", "CI")
        self.git("config", "user.email", "ci@example.com")
        self.git("commit", "-qm", "base", "--allow-empty")
        self.base = self.git("rev-parse", "HEAD")

    def merge(self, path="source.swift", squash=False):
        self.git("switch", "-qc", "feature")
        Path(path).parent.mkdir(parents=True, exist_ok=True)
        Path(path).write_text("new")
        self.git("add", path)
        self.git("commit", "-qm", "change")
        head = self.git("rev-parse", "HEAD")
        self.git("switch", "-q", "main")
        if squash:
            self.git("merge", "-q", "--squash", "feature")
            self.git("commit", "-qm", "squashed")
        else:
            self.git("merge", "-q", "--no-ff", "-m", "merge", "feature")
        merge = self.git("rev-parse", "HEAD")
        self.push = dict(ref="refs/heads/main", before=self.base, after=merge, forced=False, deleted=False)
        self.pr = dict(number=42, merged_at="2026-12-20T14:00:00Z", merge_commit_sha=merge,
                       base={"ref": "main"}, head={"sha": head})
        self.tested = dict(sha="a" * 40, parents=[{"sha": self.base}, {"sha": head}],
                           tree={"sha": self.git("rev-parse", "HEAD^{tree}")})
        self.run = dict(id=123, status="completed", conclusion="success", event="pull_request",
                        head_sha=head, path=".github/workflows/ci.yml", updated_at="2026-12-20T13:59:00Z",
                        display_title="PR #42 merge " + self.tested["sha"])
        self.responses = {
            f"commits/{merge}/pulls": [self.pr],
            f"actions/workflows/ci.yml/runs?event=pull_request&head_sha={head}&status=success":
                {"workflow_runs": [self.run]},
            "git/commits/" + self.tested["sha"]: self.tested,
        }

    def check(self):
        return ci_reuse.verified_run(self.push, self.responses.__getitem__)

    def test_matching_merge_tree_and_successful_run_emit_verified(self):
        self.merge()
        Path("event.json").write_text(json.dumps(self.push))
        with patch.object(ci_reuse, "github", self.responses.__getitem__), patch("sys.stdout"):
            ci_reuse.main()
        self.assertEqual(Path("output").read_text(), "verified=true\n")

    def test_unverified_pushes_never_reuse_ci(self):
        self.merge()
        for item, alternatives in [
            (self.push, dict(ref="refs/heads/other", forced=True, deleted=True, before="other", after="other")),
            (self.pr, dict(merged_at=None, number=43, merge_commit_sha="other",
                           head={"sha": "other"}, base={"ref": "other"})),
            (self.run, dict(status="queued", conclusion="failure", event="push", head_sha="other",
                            display_title="Old PR title", path=".github/workflows/other.yml",
                            updated_at="2026-12-20T14:01:00Z")),
            (self.tested, dict(sha="other", tree={"sha": "other"}, parents=self.tested["parents"][::-1])),
        ]:
            for field, value in alternatives.items():
                with self.subTest(field=field, value=value), patch.dict(item, {field: value}):
                    self.assertIsNone(self.check())
        self.responses[f"commits/{self.push['after']}/pulls"] = []
        self.assertIsNone(self.check())

    def test_squash_still_requires_the_tested_tree_and_base(self):
        self.merge(squash=True)
        self.assertEqual(self.check(), 123)
        with patch.dict(self.tested, tree={"sha": "different"}):
            self.assertIsNone(self.check())
        self.tested["parents"][0]["sha"] = "outdated"
        self.assertIsNone(self.check())

    def test_direct_push_cannot_reuse_checks_from_its_commit_message(self):
        self.git("commit", "-qm", "Merge pull request #42", "--allow-empty")
        push = dict(ref="refs/heads/main", before=self.base, after=self.git("rev-parse", "HEAD"),
                    forced=False, deleted=False)
        self.assertIsNone(ci_reuse.verified_run(push, lambda _: []))

    def test_workflow_change_requires_main_checks(self):
        self.merge(".github/workflows/ci.yml")
        self.assertIsNone(ci_reuse.verified_run(self.push, self.fail))

    def test_swiftpm_lockfile_change_requires_main_cache(self):
        self.merge("Package.resolved")
        self.assertIsNone(ci_reuse.verified_run(self.push, self.fail))

    def test_xcode_lockfile_change_requires_main_cache(self):
        self.merge("MKTownEditor.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
        self.assertIsNone(ci_reuse.verified_run(self.push, self.fail))

    def test_unavailable_or_incomplete_api_does_not_emit_verified(self):
        self.merge()
        Path("event.json").write_text(json.dumps(self.push))
        for error in (subprocess.CalledProcessError(1, "gh"), subprocess.TimeoutExpired("gh", 20), KeyError()):
            with self.subTest(error=error), patch.object(ci_reuse, "github", side_effect=error), patch("sys.stdout"):
                ci_reuse.main()
                self.assertFalse(Path("output").exists())


if __name__ == "__main__":
    unittest.main()
