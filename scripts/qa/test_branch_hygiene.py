"""Exercise cleanup against a disposable, local Git remote."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

from scripts.qa import branch_hygiene as hygiene


BRANCH = "feature/player/timeline"
REF = "refs/heads/" + BRANCH


def event(sha, branch=BRANCH, source=1, target="dev/master", merged=True):
    return {
        "action": "closed",
        "repository": {"id": 1},
        "pull_request": {
            "merged": merged,
            "base": {"ref": target, "repo": {"id": 1}},
            "head": {"ref": branch, "sha": sha, "repo": {"id": source} if source else None},
        },
    }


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
                    hygiene.cleanup(event("a" * 40, **params))
            reopened = event("a" * 40)
            reopened["action"] = "reopened"
            hygiene.cleanup(reopened)
            git.assert_not_called()

    def test_remote_errors_are_not_reported_as_missing_branches(self):
        with patch.object(hygiene, "git", side_effect=[
            None, subprocess.CalledProcessError(128, "ls-remote")
        ]), self.assertRaises(subprocess.CalledProcessError):
            hygiene.cleanup(event("a" * 40))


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
        hygiene.cleanup(event(self.sha))
        self.assertEqual(self.git("ls-remote", "origin", REF), "")
        self.assertEqual(self.git("rev-parse", REF), self.sha)
        self.assertIn("already removed", hygiene.cleanup(event(self.sha)))

    def test_only_remote_development_history_counts(self):
        self.git("merge", "--ff-only", BRANCH)
        self.assertIn("not contained", hygiene.cleanup(event(self.sha)))
        self.assertTrue(self.git("ls-remote", "origin", REF).startswith(self.sha))

    def test_branch_advanced_before_the_job(self):
        self.merge()
        later = self.advance()
        self.assertIn("changed", hygiene.cleanup(event(self.sha)))
        self.assertTrue(self.git("ls-remote", "origin", REF).startswith(later))

    def test_push_between_ancestry_check_and_deletion_is_preserved(self):
        self.merge()
        run_git = hygiene.git

        def concurrent_push(*args, **kwargs):
            if args[0] == "push":
                self.advance()
            return run_git(*args, **kwargs)

        with patch.object(hygiene, "git", concurrent_push), self.assertRaises(subprocess.CalledProcessError):
            hygiene.cleanup(event(self.sha))
        self.assertTrue(self.git("ls-remote", "origin", REF).startswith(self.git("rev-parse", "HEAD")))


if __name__ == "__main__":
    unittest.main()
