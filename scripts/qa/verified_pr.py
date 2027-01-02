"""Reuse only successful PR checks for the exact Git tree of a release."""
import http.client
import os
import re

from scripts import release


def verified_run(get, repository, tag, commit, tree):
    """Look up metadata only. A missing or ambiguous match means full testing."""
    if not all(re.fullmatch("[0-9a-f]{40}", sha) for sha in (commit, tree)):
        return None
    branch = "dev/master" if release.core(tag)[2] else "master"
    # A closed PR can disappear from run.pull_requests after branch cleanup.
    # The merge commit still links to it for both merge and squash merges.
    pulls = [
        pr for pr in get(f"commits/{commit}/pulls")
        if pr["merged_at"] and pr["merge_commit_sha"] == commit
        and pr["base"]["ref"] == branch
        and pr["base"]["repo"]["full_name"] == repository
        and pr["head"]["repo"] and pr["head"]["repo"]["full_name"] == repository
    ]
    if len(pulls) != 1:
        return None
    pr = pulls[0]
    head = pr["head"]["sha"]
    if not re.fullmatch("[0-9a-f]{40}", head):
        return None
    runs = get(f"actions/workflows/verify.yml/runs?event=pull_request&head_sha={head}&per_page=100")
    if len(runs["workflow_runs"]) != runs["total_count"]:
        return None
    title = f"Verify PR #{pr['number']} to {branch}"
    # A rerun keeps its original run_number. Require a unique latest completion
    # and no queued/in-flight attempts, including retries of older runs.
    matches = [r for r in runs["workflow_runs"] if r["display_title"] == title]
    if not matches or any(r["status"] != "completed" or not r["updated_at"] for r in matches):
        return None
    latest = max(r["updated_at"] for r in matches)
    candidates = [r for r in matches if r["updated_at"] == latest]
    if len(candidates) != 1:
        return None
    run = candidates[0]
    if (run["conclusion"] != "success"
            or run["event"] != "pull_request" or run["path"] != ".github/workflows/verify.yml"
            or run["head_sha"] != head or run["head_repository"]["full_name"] != repository):
        return None
    # PRs build a synthetic merge, so the PR head alone isn't a sufficient key.
    # Use the required job from this exact attempt, never a PR-supplied artifact.
    jobs = get(f"actions/runs/{run['id']}/attempts/{run['run_attempt']}/jobs")
    for job in jobs["jobs"]:
        if job["name"] == "CineIsle / lint, test, types and build" and job["conclusion"] == "success":
            if any(step["name"] == f"Verify source tree {tree}" and step["conclusion"] == "success"
                   for step in job["steps"]):
                return run["id"]
    return None


def lookup(get, repository, tag, commit, tree):
    try:
        return verified_run(get, repository, tag, commit, tree)
    except (OSError, http.client.HTTPException, RuntimeError, KeyError, TypeError, ValueError) as exc:
        print(f"PR verification lookup unavailable ({type(exc).__name__}).")
        return None


if __name__ == "__main__":
    repo = os.environ["GITHUB_REPOSITORY"]
    result = lookup(lambda path: release.github("GET", path, timeout=10), repo,
                    os.environ["RELEASE_TAG"], os.environ["RELEASE_COMMIT"], os.environ["RELEASE_TREE"])
    message = (f"Reusing source checks from [PR verification](https://github.com/{repo}/actions/runs/{result})."
               if result else "No matching PR verification. Running the full test suite.")
    print(message)
    with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf8") as summary:
        print(message, file=summary)
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf8") as output:
        print(f"verified={'true' if result else 'false'}", file=output)
