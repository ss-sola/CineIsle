"""Offline coverage for release-time reuse of PR checks."""
import re
import unittest

from scripts import release
from scripts.qa import verified_pr


REPO = "owner/CineIsle"
COMMIT, HEAD, TREE = (c * 40 for c in "abc")
RUNS_PATH = f"actions/workflows/verify.yml/runs?event=pull_request&head_sha={HEAD}&per_page=100"


class VerifiedPRTests(unittest.TestCase):
    def setUp(self):
        self.pr = {
            "number": 7, "merged_at": "2026-12-30T00:00:00Z", "merge_commit_sha": COMMIT,
            "base": {"repo": {"full_name": REPO}, "ref": "dev/master"},
            "head": {"repo": {"full_name": REPO}, "sha": HEAD},
        }
        self.run = {
            "id": 123, "run_number": 10, "run_attempt": 2, "pull_requests": [],
            "updated_at": "2026-12-29T23:50:00Z",
            "path": ".github/workflows/verify.yml", "display_title": "Verify PR #7 to dev/master",
            "head_sha": HEAD, "head_repository": {"full_name": REPO},
            "event": "pull_request", "status": "completed", "conclusion": "success",
        }
        self.step = {"name": f"Verify source tree {TREE}", "conclusion": "success"}
        self.job = {"name": "CineIsle / lint, test, types and build",
                    "conclusion": "success", "steps": [self.step]}
        self.pulls = [self.pr]
        self.runs = [self.run]
        self.responses = {
            f"commits/{COMMIT}/pulls": self.pulls,
            RUNS_PATH: {"workflow_runs": self.runs},
            "actions/runs/123/attempts/2/jobs": {"jobs": [self.job]},
        }

    def lookup(self, tag="v1.2.1", tree=TREE):
        def get(path):
            self.assertIn(path, self.responses)
            response = self.responses[path]
            if path == RUNS_PATH:
                return {"total_count": len(self.runs), **response}
            return response
        return verified_pr.lookup(get, REPO, tag, COMMIT, tree)

    def test_verification_workflow_emits_the_expected_metadata(self):
        # Detect a renamed run, job or step that would silently disable reuse.
        source = (release.ROOT / self.run["path"]).read_text(encoding="utf8")
        title = re.search(r"format\('([^']+)',\s*github\.event\.number,\s*github\.base_ref\)", source)
        self.assertIsNotNone(title)
        self.assertEqual(title[1].format(self.pr["number"], self.pr["base"]["ref"]),
                         self.run["display_title"])
        self.assertIn(f"'{self.job['name']}'", source)
        self.assertIn("- name: " + self.step["name"].replace(TREE, "${{ needs.plan.outputs.tree }}"),
                      source)

    def test_merge_commit_after_branch_cleanup_and_metadata_edit(self):
        self.runs.insert(0, dict(self.run, display_title="PR metadata only", run_number=11))
        self.assertEqual(self.lookup(), 123)
        self.assertEqual(self.lookup("v1.2.1-rc.1"), 123)

    def test_squash_commit_on_master(self):
        self.pr["base"]["ref"] = "master"
        self.run["display_title"] = "Verify PR #7 to master"
        self.assertEqual(self.lookup("v1.3.0"), 123)
        self.assertIsNone(self.lookup("v1.2.1"))

    def test_merge_tree_not_just_head_must_match(self):
        self.assertIsNone(self.lookup(tree=HEAD))
        self.assertIsNone(self.lookup(tree=""))

    def test_missing_or_ambiguous_merge(self):
        self.pulls.append(self.pr.copy())
        self.assertIsNone(self.lookup())
        self.pulls.clear()
        self.assertIsNone(self.lookup())

    def test_fork_wrong_commit_or_unmerged_pr(self):
        for key, value in (("head", {"repo": {"full_name": "fork/CineIsle"}, "sha": HEAD}),
                           ("head", {"repo": None}), ("merged_at", None), ("merge_commit_sha", HEAD)):
            with self.subTest(key=key):
                self.pulls[0] = dict(self.pr, **{key: value})
                self.assertIsNone(self.lookup())

    def test_unrelated_workflow_or_run(self):
        for key, value in (("event", "push"), ("path", ".github/workflows/other.yml"),
                           ("display_title", "Verify PR #8 to dev/master"), ("head_sha", COMMIT),
                           ("head_repository", {"full_name": "fork/CineIsle"})):
            with self.subTest(key=key):
                self.runs[0] = dict(self.run, **{key: value})
                self.assertIsNone(self.lookup())

    def test_newer_unsuccessful_attempt_including_reruns_forces_full_checks(self):
        for number in (9, 11):
            for status, result in (("queued", None), ("in_progress", None),
                                   ("completed", "cancelled"), ("completed", "failure")):
                with self.subTest(number=number, status=status, result=result):
                    self.runs[1:] = [dict(self.run, id=124, run_number=number, run_attempt=3,
                                          updated_at="2026-12-29T23:52:00Z",
                                          status=status, conclusion=result)]
                    self.assertIsNone(self.lookup())

    def test_successful_rerun_supersedes_a_newer_numbered_failure(self):
        self.runs.append(dict(self.run, id=124, run_number=11, run_attempt=1,
                              updated_at="2026-12-29T23:40:00Z", conclusion="failure"))
        self.assertEqual(self.lookup(), 123)

    def test_ambiguous_or_incomplete_execution_history_forces_full_checks(self):
        self.runs.append(dict(self.run, id=124, run_number=9))
        self.assertIsNone(self.lookup())
        self.runs.pop()
        self.responses[RUNS_PATH]["total_count"] = 101
        self.assertIsNone(self.lookup())

    def test_required_gate_and_tree_step_must_both_succeed(self):
        for item in (self.job, self.step):
            for key, value in (("name", "other"), ("conclusion", "skipped"), ("conclusion", "failure")):
                with self.subTest(key=key, value=value):
                    original = item[key]
                    item[key] = value
                    self.assertIsNone(self.lookup())
                    item[key] = original

    def test_unavailable_or_incomplete_api_forces_full_checks(self):
        for error in (TimeoutError(), RuntimeError("HTTP 403"), ValueError("Invalid JSON")):
            def unavailable(path):
                raise error
            self.assertIsNone(verified_pr.lookup(unavailable, REPO, "v1.2.1", COMMIT, TREE))
        self.run.clear()
        self.assertIsNone(self.lookup())
