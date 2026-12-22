import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch


ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("review_approval", ROOT / "lib/review-approval.py")
approval = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(approval)
FIXTURE = ROOT / "tests/data/review-approval.json"
PR = "https://github.com/example/demo/pull/5"
URL = PR + "#pullrequestreview-42"
HEAD = "0123456789012345678901234567890123456789"


class ApprovalTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.journal = Path(tmp.name)
        self.snapshot = json.loads(FIXTURE.read_text())
        self.pr = self.snapshot["data"]["repository"]["pullRequest"]
        self.submission = {"state": "APPROVED", "commit_id": HEAD, "html_url": URL}

    def test_submit_once_and_recover_link_from_github(self):
        with patch.object(approval, "api", side_effect=[self.snapshot, self.submission]) as api:
            self.assertEqual(approval.approve(PR, HEAD, self.journal), "GitHub approval submitted " + URL)
        request = api.call_args
        self.assertEqual(request.args, ("repos/example/demo/pulls/5/reviews", "--method", "POST", "--input", "-"))
        payload = json.loads(request.kwargs["payload"])
        self.assertEqual((payload["event"], payload["commit_id"]), ("APPROVE", HEAD))
        self.assertIn("Posted by an AI agent (minion) on behalf of review-owner", payload["body"])
        self.pr["reviews"]["nodes"].append({
            "state": "APPROVED", "body": payload["body"], "url": URL,
            "viewerDidAuthor": True, "commit": {"oid": HEAD},
        })
        with patch.object(approval, "api", return_value=self.snapshot) as api:
            self.assertEqual(approval.approve(PR, HEAD, self.journal), "GitHub approval already submitted " + URL)
            self.assertEqual(api.call_count, 1)

    def test_ambiguous_submission_is_never_replayed(self):
        lost_response = subprocess.TimeoutExpired("gh", 15)
        with patch.object(approval, "api", side_effect=[self.snapshot, lost_response, self.snapshot]) as api:
            self.assertIn("could not be confirmed", approval.approve(PR, HEAD, self.journal))
            with self.assertRaisesRegex(approval.Ineligible, "already attempted"):
                approval.approve(PR, HEAD, self.journal)
            self.assertEqual(api.call_count, 3)

    def test_unverifiable_or_blocked_snapshots_never_submit(self):
        cases = [
            ("state", "CLOSED", "closed or a draft"),
            ("state", "MERGED", "closed or a draft"),
            ("isDraft", True, "closed or a draft"),
            ("headRefOid", "f" * 40, "head changed"),
            ("viewerDidAuthor", True, "PR author"),
            ("reviewDecision", "CHANGES_REQUESTED", "change request"),
            ("latestOpinionatedReviews.nodes", [{"state": "CHANGES_REQUESTED"}], "change request"),
            ("reviewThreads.nodes", [{"isResolved": False}], "unresolved"),
            ("reviewThreads.pageInfo.hasNextPage", True, "incomplete list"),
            ("reviews.nodes", [{"state": "COMMENTED", "body": "Please fix this",
                                "viewerDidAuthor": False}], "without a resolution state"),
            ("statusCheckRollup", None, "no required checks"),
            ("statusCheckRollup.commit.oid", "f" * 40, "no required checks"),
            ("statusCheckRollup.contexts.nodes.0.status", "IN_PROGRESS", "has not passed"),
            ("statusCheckRollup.contexts.nodes.0.conclusion", "FAILURE", "has not passed"),
            ("statusCheckRollup.contexts.nodes.0.conclusion", "SKIPPED", "has not passed"),
            ("statusCheckRollup.contexts.nodes.0.checkSuite.app.databaseId", 8, "source"),
            ("statusCheckRollup.contexts.nodes.1.context", "different", "has not passed"),
            ("statusCheckRollup.contexts.nodes", [], "missing"),
            ("baseRef.rules.nodes.0.type", "REQUIRED_WORKFLOW_STATUS_CHECKS", "manual verification"),
        ]
        for path, value, reason in cases:
            with self.subTest(path=path, value=value):
                snapshot = json.loads(FIXTURE.read_text())
                obj = snapshot["data"]["repository"]["pullRequest"]
                *parents, key = (int(key) if key.isdigit() else key for key in path.split("."))
                for parent in parents:
                    obj = obj[parent]
                obj[key] = value
                with patch.object(approval, "api", return_value=snapshot) as api:
                    with self.assertRaisesRegex(approval.Ineligible, reason):
                        approval.approve(PR, HEAD, self.journal)
                    self.assertEqual(api.call_count, 1)
                    self.assertEqual(list(self.journal.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
