import subprocess
import unittest
from unittest.mock import patch

from ci_plan import branch_changes, needs_smoke, plan


class PlanTests(unittest.TestCase):
    def test_only_docs_and_one_bundle_skip_smoke(self):
        for paths in (["docs/guide.md"], ["plugins/example.json"],
                      ["PluginBundles/A/a.swift", "PluginBundles/A/en.lproj/a", "docs/a"]):
            self.assertFalse(needs_smoke(paths))
        for paths in ([], ["docs/a", "Pop/A.swift"], ["PluginBundles/A/a", "PluginBundles/B/b"],
                      ["PluginBundles/shared.swift"], ["docs-old/a"], [".github/workflows/ci.yml"]):
            self.assertTrue(needs_smoke(paths))

    def test_main_schedule_dispatch_and_labeled_pull_request_are_full(self):
        for event, ref, labeled in (("push", "refs/heads/main", False), ("schedule", "main", False),
                                    ("workflow_dispatch", "branch", False), ("pull_request", "refs/pull/1/merge", True),
                                    ("push", "refs/heads/branch", True)):
            result = plan(event, ref, ["docs/a.md"], labeled)
            self.assertEqual(result["xcode"], ["16.4", "latest"])
            self.assertEqual(result["systems"], ["macos-15", "macos-26"])
            self.assertTrue(result["smoke"] and result["screenshots"])

    def test_branch_keeps_latest_xcode_and_launch_for_product_changes(self):
        result = plan("push", "refs/heads/feature", ["Pop/App.swift"])
        self.assertEqual(result["xcode"], ["latest"])
        self.assertTrue(result["smoke"])
        self.assertFalse(result["screenshots"])
        self.assertFalse(plan("push", "refs/heads/feature", ["plugins/example.json"])["smoke"])

    def test_unknown_base_keeps_smoke_and_renamed_paths_are_not_lost(self):
        error = subprocess.CompletedProcess([], 128, stdout=b"")
        with patch("ci_plan.subprocess.run", return_value=error):
            self.assertTrue(needs_smoke(branch_changes()))
        moved = subprocess.CompletedProcess([], 0, stdout=b"docs/new\nfile\0Pop/Old.swift\0")
        with patch("ci_plan.subprocess.run", return_value=moved) as diff:
            self.assertTrue(needs_smoke(branch_changes()))
            args = diff.call_args.args[0]
            self.assertIn("--no-renames", args)
            self.assertIn("origin/main...HEAD", args)
