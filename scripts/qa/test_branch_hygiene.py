"""Exercise cleanup against a disposable, local Git remote."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from scripts.qa import branch_hygiene as hygiene


BRANCH = "feature/player/timeline"
REF = "refs/heads/" + BRANCH
DEV_REF = "refs/heads/dev/master"
RETRY = {"inputs": {"pr_number": "12"}, "repository": {"id": 1, "full_name": "owner/test"}}


def event(sha, branch=BRANCH, source=1, target="dev/master", merged=True):
    return {
        "action": "closed",
        "repository": {"id": 1},
        "pull_request": {
            "number": 12,
            "state": "closed",
            "merged": merged,
            "base": {"ref": target, "repo": {"id": 1}},
            "head": {"ref": branch, "sha": sha, "repo": {"id": source} if source else None},
        },
    }


def automatic(payload):
    return hygiene.cleanup(payload, "pull_request", DEV_REF)


class CleanupTest(unittest.TestCase):
    def test_only_merged_same_repo_features_can_reach_git(self):
        cases = [
            {"branch": name} for name in ("feature/test", "feature/Test", "dev/master",
                                          "master", "main", "fix/bug", "Feature/demo")
        ] + [{"source": 2}, {"source": None}, {"target": "master"}, {"target": "main"},
             {"merged": False}]
        with patch.object(hygiene, "git") as git:
            for params in cases:
                with self.subTest(params=params):
                    automatic(event("a" * 40, **params))
            reopened = event("a" * 40)
            reopened["action"] = "reopened"
            with self.assertRaises(ValueError):
                automatic(reopened)
            git.assert_not_called()

    def test_retries_require_the_protected_ref_and_a_positive_pr_number(self):
        with patch.object(subprocess, "check_output") as lookup:
            with self.assertRaises(ValueError):
                hygiene.cleanup(RETRY, "workflow_dispatch", "refs/heads/feature/demo")
            for number in ("0", "12/commits", "1?foo", "-1", ""):
                payload = dict(RETRY, inputs={"pr_number": number})
                with self.assertRaises(ValueError):
                    hygiene.cleanup(payload, "workflow_dispatch", DEV_REF)
            lookup.assert_not_called()

    def test_retry_rechecks_github_metadata_before_touching_git(self):
        for params in ({"branch": "feature/test"}, {"source": 2}, {"merged": False},
                       {"target": "master"}):
            pr = event("a" * 40, **params)["pull_request"]
            with patch.object(subprocess, "check_output", return_value=json.dumps(pr)) as lookup, \
                    patch.object(hygiene, "git") as git:
                hygiene.cleanup(RETRY, "workflow_dispatch", DEV_REF)
                lookup.assert_called_once_with(["gh", "api", "repos/owner/test/pulls/12"])
                git.assert_not_called()

    def test_remote_errors_are_not_reported_as_missing_branches(self):
        with patch.object(hygiene, "git", side_effect=[
            None, subprocess.CalledProcessError(128, "ls-remote")
        ]), self.assertRaises(subprocess.CalledProcessError):
            automatic(event("a" * 40))


class GitCleanupTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.addCleanup(os.chdir, Path.cwd())
        os.chdir(directory.name)
        self.git("init", "--bare", "remote.git")
        self.git("init", "-b", "dev/master", "work")
        os.chdir("work")
        self.git("config", "user.name", "CineIsle test")
        self.git("config", "user.email", "qa@example.org")
        self.git("config", "commit.gpgsign", "false")
        self.git("remote", "add", "origin", "../remote.git")
        self.git("commit", "--allow-empty", "-m", "base")
        self.git("push", "origin", "dev/master")
        self.git("switch", "-c", BRANCH)
        self.git("commit", "--allow-empty", "-m", "feature")
        self.sha = self.git("rev-parse", "HEAD")
        self.git("push", "origin", BRANCH)
        self.git("switch", "dev/master")

    @staticmethod
    def git(*args):
        return subprocess.run(["git", *args], check=True, capture_output=True,
                              text=True).stdout.strip()

    def merge(self):
        self.git("merge", "--no-ff", BRANCH, "-m", "merge")
        self.git("push", "origin", "dev/master")

    def advance(self):
        self.git("commit", "--allow-empty", "-m", "later work")
        self.git("push", "origin", "HEAD:" + REF)
        return self.git("rev-parse", "HEAD")

    def test_merged_head_is_removed_once_and_local_branch_is_untouched(self):
        self.merge()
        automatic(event(self.sha))
        self.assertEqual(self.git("ls-remote", "origin", REF), "")
        self.assertEqual(self.git("rev-parse", REF), self.sha)
        self.assertIn("already removed", automatic(event(self.sha)))

    def test_retry_uses_the_merged_head_from_github(self):
        self.merge()
        pr = event(self.sha)["pull_request"]
        with patch.object(subprocess, "check_output", return_value=json.dumps(pr)):
            hygiene.cleanup(RETRY, "workflow_dispatch", DEV_REF)
        self.assertEqual(self.git("ls-remote", "origin", REF), "")

    def test_only_remote_development_history_counts(self):
        self.git("merge", "--ff-only", BRANCH)
        self.assertIn("not contained", automatic(event(self.sha)))
        self.assertTrue(self.git("ls-remote", "origin", REF).startswith(self.sha))

    def test_branch_advanced_before_the_job(self):
        self.merge()
        later = self.advance()
        self.assertIn("changed", automatic(event(self.sha)))
        self.assertTrue(self.git("ls-remote", "origin", REF).startswith(later))

    def test_push_between_ancestry_check_and_deletion_is_preserved(self):
        self.merge()
        run_git = hygiene.git

        def concurrent_push(*args, **kwargs):
            if args[0] == "push":
                self.advance()
            return run_git(*args, **kwargs)

        with patch.object(hygiene, "git", concurrent_push), self.assertRaises(subprocess.CalledProcessError):
            automatic(event(self.sha))
        self.assertTrue(self.git("ls-remote", "origin", REF).startswith(self.git("rev-parse", "HEAD")))


if __name__ == "__main__":
    unittest.main()
