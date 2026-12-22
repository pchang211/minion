"""Verify and submit a commit-bound approval using the watcher's GitHub login."""

import base64
import json
from pathlib import Path
import re
import subprocess
import sys

# Use one snapshot for the head, review blockers, effective base branch rules,
# and actual check results. The configured check names matter: a missing check
# might never appear in GitHub's rollup.
SNAPSHOT = """
query($owner: String!, $repo: String!, $number: Int!) {
  viewer { login }
  repository(owner: $owner, name: $repo) {
    id
    pullRequest(number: $number) {
      state isDraft headRefOid viewerDidAuthor reviewDecision
      baseRef {
        branchProtectionRule {
          requiresStatusChecks requiredStatusCheckContexts
          requiredStatusChecks { context app { databaseId } }
        }
        refUpdateRule { requiredStatusCheckContexts }
        rules(first: 100) {
          pageInfo { hasNextPage }
          nodes {
            type
            parameters {
              ... on RequiredStatusChecksParameters {
                requiredStatusChecks { context integrationId }
              }
            }
          }
        }
      }
      reviewThreads(first: 100) {
        pageInfo { hasNextPage }
        nodes { isResolved }
      }
      latestOpinionatedReviews(first: 100) {
        pageInfo { hasNextPage }
        nodes { state }
      }
      reviews(first: 100, states: [APPROVED, DISMISSED, COMMENTED]) {
        pageInfo { hasNextPage }
        nodes { state body url viewerDidAuthor commit { oid } }
      }
      statusCheckRollup {
        commit { oid }
        contexts(first: 100) {
          pageInfo { hasNextPage }
          nodes {
            __typename
            ... on CheckRun {
              name status conclusion isRequired(pullRequestNumber: $number)
              checkSuite { app { databaseId } }
            }
            ... on StatusContext {
              context state isRequired(pullRequestNumber: $number)
            }
          }
        }
      }
    }
  }
}
"""


class Ineligible(Exception):
    pass


def require(condition, reason):
    if not condition:
        raise Ineligible(reason)


def api(*args, payload=None):
    result = subprocess.run(
        ["gh", "api", "--hostname", "github.com", *args],
        input=payload, capture_output=True, text=True, timeout=15, check=True,
    )
    return json.loads(result.stdout)


def nodes(connection):
    require(connection["pageInfo"]["hasNextPage"] is False
            and isinstance(connection["nodes"], list),
            "GitHub returned an incomplete list")
    return connection["nodes"]


def required_checks(base):
    pairs = set()
    classic = base["branchProtectionRule"]
    if classic is not None:
        require(type(classic["requiresStatusChecks"]) is bool,
                "classic required check settings could not be verified")
    if classic and classic["requiresStatusChecks"]:
        for check in classic["requiredStatusChecks"]:
            app = check["app"]
            require(app is None or type(app["databaseId"]) is int,
                    "a required check source could not be verified")
            pairs.add((check["context"], app["databaseId"] if app else None))
        require({name for name, _ in pairs} == set(classic["requiredStatusCheckContexts"]),
                "classic required check settings could not be verified")
    update_rule = base["refUpdateRule"]
    if update_rule and update_rule["requiredStatusCheckContexts"]:
        require(set(update_rule["requiredStatusCheckContexts"]) <= {name for name, _ in pairs},
                "classic required check settings could not be verified")
    for rule in nodes(base["rules"]):
        require(rule["type"] not in ("WORKFLOWS", "REQUIRED_WORKFLOW_STATUS_CHECKS", "UNKNOWN"),
                "a branch ruleset needs manual verification")
        if rule["type"] == "REQUIRED_STATUS_CHECKS":
            pairs.update((check["context"], check["integrationId"])
                         for check in rule["parameters"]["requiredStatusChecks"])
    return pairs


def check_results(pr, head):
    required = required_checks(pr["baseRef"])
    rollup = pr["statusCheckRollup"]
    require(required and rollup and rollup["commit"]["oid"] == head,
            "no required checks could be verified on the reviewed commit")
    passed = set()
    required_names = {name for name, _ in required}
    for check in nodes(rollup["contexts"]):
        if check["__typename"] == "CheckRun":
            name = check["name"]
            app = check["checkSuite"]["app"]
            integration = app["databaseId"] if app else None
            success = check["status"] == "COMPLETED" and check["conclusion"] == "SUCCESS"
        elif check["__typename"] == "StatusContext":
            name = check["context"]
            integration = None
            success = check["state"] == "SUCCESS"
        else:
            raise Ineligible("GitHub returned an unknown type of check")
        if check["isRequired"] is True or name in required_names:
            require(success and name in required_names, "a required check has not passed")
            passed.add((name, integration))
            passed.add((name, None))
    require(required <= passed, "a required check is missing or its source could not be verified")


def review_url(url, pr_url):
    require(isinstance(url, str) and re.fullmatch(
        re.escape(pr_url) + r"#pullrequestreview-[0-9]+", url, re.IGNORECASE
    ), "GitHub did not return a verifiable approval link")
    return url


def approve(pr_url, head, journal):
    match = re.fullmatch(r"https://github\.com/([\w.-]+)/([\w.-]+)/pull/([1-9][0-9]*)", pr_url, re.ASCII)
    require(match and not {".", ".."}.intersection(match.groups()[:2])
            and re.fullmatch(r"[0-9a-f]{40}", head), "the reviewed commit could not be verified")
    owner, repo, number = match.groups()
    result = api("graphql", "-f", "query=" + SNAPSHOT, "-f", "owner=" + owner,
                 "-f", "repo=" + repo, "-F", "number=" + number)
    require(not result.get("errors"), "GitHub eligibility could not be verified")
    data = result["data"]
    login = data["viewer"]["login"]
    require(re.fullmatch(r"[a-zA-Z0-9_-]+", login), "the GitHub login could not be verified")
    repository = data["repository"]
    pr = repository["pullRequest"]
    require(pr["state"] == "OPEN" and pr["isDraft"] is False, "the PR is closed or a draft")
    require(pr["headRefOid"] == head, "the PR head changed after the review")
    require(pr["viewerDidAuthor"] is False, "the GitHub login is the PR author")

    marker = f"<!-- minion-auto-approve:{head} -->"
    reviews = nodes(pr["reviews"])
    for review in reviews:
        if (review["viewerDidAuthor"] is True and review["commit"]
                and review["commit"]["oid"] == head and marker in review["body"]):
            require(review["state"] == "APPROVED", "Minion's previous approval is no longer active")
            return "GitHub approval already submitted " + review_url(review["url"], pr_url)

    require(pr["reviewDecision"] in (None, "APPROVED", "REVIEW_REQUIRED")
            and all(review["state"] in ("APPROVED", "DISMISSED", "COMMENTED")
                    for review in nodes(pr["latestOpinionatedReviews"])),
            "there is an outstanding change request or review state could not be verified")
    require(all(thread["isResolved"] is True for thread in nodes(pr["reviewThreads"])),
            "a GitHub review thread is unresolved")
    require(not any(review["state"] == "COMMENTED" and review["body"].strip() for review in reviews),
            "a GitHub review has a comment without a resolution state")
    check_results(pr, head)

    # GitHub's create-review endpoint has no idempotency key. Reserve exactly
    # one attempt per repository, PR and commit before making the write. Keep
    # the reservation even when a timeout makes the result ambiguous.
    repo_id = base64.urlsafe_b64encode(repository["id"].encode()).decode()
    journal.mkdir(parents=True, exist_ok=True)
    attempt = journal / f"{repo_id}-{number}-{head}"
    try:
        attempt.touch(exist_ok=False)
    except FileExistsError:
        raise Ineligible("an approval was already attempted for this commit")
    body = ("Approved after Minion's low-risk review.\n\n"
            f"<sub>Posted by an AI agent (minion) on behalf of {login}</sub>\n\n{marker}")
    try:
        review = api(f"repos/{owner}/{repo}/pulls/{number}/reviews", "--method", "POST", "--input", "-",
                     payload=json.dumps({"event": "APPROVE", "commit_id": head, "body": body}))
        if review["state"] == "APPROVED" and review["commit_id"] == head:
            return "GitHub approval submitted " + review_url(review["html_url"], pr_url)
    except (subprocess.SubprocessError, KeyError, ValueError, TypeError, AttributeError, Ineligible):
        pass
    return "GitHub approval could not be confirmed. Check the PR before approving manually"


def main():
    url, head, state_dir = sys.argv[1:]
    try:
        print(approve(url, head, Path(state_dir) / "review-approvals"))
    except Ineligible as exc:
        print(f"GitHub approval skipped because {exc}")
    except (subprocess.SubprocessError, OSError, KeyError, ValueError, TypeError, AttributeError):
        print("GitHub approval skipped because eligibility could not be verified")


if __name__ == "__main__":
    main()
