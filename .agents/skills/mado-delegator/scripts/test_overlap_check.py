import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path


SCRIPT = Path(__file__).with_name("overlap-check.py")
ENV = {**os.environ, "GIT_AUTHOR_NAME": "t", "GIT_AUTHOR_EMAIL": "t@example.invalid",
       "GIT_COMMITTER_NAME": "t", "GIT_COMMITTER_EMAIL": "t@example.invalid"}


def git(cwd, *args):
    return subprocess.run(["git", *args], cwd=cwd, check=True, capture_output=True, text=True, env=ENV).stdout


class OverlapCheckTests(unittest.TestCase):
    """overlap-check.py: trial-merge in-flight branches onto origin/main, and check a new brief's files."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = Path(self.tmp.name)
        # #930 fix2 (opus N2): every claim reads the claims directory; point it at this test's own empty one so a
        # host's live records in ~/.mado/herdr/claims cannot change a result.
        ENV["MADO_CLAIMS_DIR"] = str(root / "claims")
        self.origin, self.repo = root / "origin", root / "work"
        self.origin.mkdir()
        git(self.origin, "init", "-q", "-b", "main")
        (self.origin / "App").mkdir()
        (self.origin / "docs").mkdir()
        self.files(self.origin, **{
            "App/Coordinator.swift": "".join(f"line {i}\n" for i in range(1, 21)),
            "App/Grid.swift": "grid\n", "App/Viewer.swift": "viewer\n", "App/Other.swift": "other\n",
            "App/CanvasWindowController.swift": "canvas\n",
            "docs/feature-ledger.md": "rows\n", "docs/feature-ledger.html": "<p>rows</p>\n"})
        git(self.origin, "commit", "-qm", "init")
        git(root, "clone", "-q", str(self.origin), str(self.repo))
        self.base = git(self.repo, "rev-parse", "HEAD").strip()

    def tearDown(self):
        self.tmp.cleanup()

    def files(self, repo, **contents):
        for path, text in contents.items():
            (repo / path).write_text(text)
        git(repo, "add", *contents)

    def branch(self, name, **contents):
        git(self.repo, "switch", "-qc", name, self.base)
        self.files(self.repo, **contents)
        git(self.repo, "commit", "-qm", f"work on {name}")
        git(self.repo, "switch", "-q", "--detach", self.base)

    def main_moves(self, **contents):
        self.files(self.origin, **contents)
        git(self.origin, "commit", "-qm", "main moves")
        git(self.repo, "fetch", "-q", "origin")

    def run_check(self, *args):
        result = subprocess.run(["python3", str(SCRIPT), "--json", *args], cwd=self.repo, capture_output=True,
                                text=True, env=ENV)
        return result.returncode, (json.loads(result.stdout) if result.stdout.strip() else None), result

    def coordinator(self, changed_line, text):
        lines = [f"line {i}\n" for i in range(1, 21)]
        lines[changed_line - 1] = text + "\n"
        return "".join(lines)

    def test_branch_untouched_by_main_is_clean(self):
        self.branch("p/clean", **{"App/Grid.swift": "grid 2\n"})
        self.main_moves(**{"App/Viewer.swift": "viewer 2\n"})

        rc, report, result = self.run_check("trial", "p/clean")

        self.assertEqual(rc, 0, result.stderr)
        self.assertEqual(report[0]["status"], "CLEAN")
        self.assertEqual(report[0]["overlap"], [])

    def test_textual_code_conflict_is_reported_with_its_files(self):
        self.branch("p/conflict", **{"App/Grid.swift": "grid branch\n"})
        self.main_moves(**{"App/Grid.swift": "grid main\n"})

        rc, report, _ = self.run_check("trial", "p/conflict")

        self.assertEqual(rc, 2)
        self.assertEqual(report[0]["status"], "CODE")
        self.assertEqual(report[0]["conflicts"], ["App/Grid.swift"])

    def test_conflict_only_in_generated_ledger_html_is_ignorable(self):
        self.branch("p/ledger", **{"docs/feature-ledger.html": "<p>branch</p>\n", "App/Grid.swift": "grid 2\n"})
        self.main_moves(**{"docs/feature-ledger.html": "<p>main</p>\n"})

        rc, report, _ = self.run_check("trial", "p/ledger")

        self.assertEqual(rc, 0)
        self.assertEqual(report[0]["status"], "LEDGER")
        self.assertEqual(report[0]["conflicts"], ["docs/feature-ledger.html"])

    def test_same_file_changed_in_different_hunks_is_an_overlap_without_a_conflict(self):
        # The #134 x #108 shape: git merges it cleanly, but the two changes meet in one module.
        self.branch("p/overlap", **{"App/Coordinator.swift": self.coordinator(2, "branch change")})
        self.main_moves(**{"App/Coordinator.swift": self.coordinator(18, "main change")})

        rc, report, _ = self.run_check("trial", "p/overlap")

        self.assertEqual(rc, 1)
        self.assertEqual(report[0]["status"], "OVERLAP")
        self.assertEqual(report[0]["conflicts"], [])
        self.assertEqual(report[0]["overlap"], ["App/Coordinator.swift"])

    def test_ledger_files_alone_are_not_an_overlap(self):
        self.branch("p/rows", **{"docs/feature-ledger.md": "rows branch\nrows\n", "App/Grid.swift": "grid 2\n"})
        self.main_moves(**{"docs/feature-ledger.md": "rows\nrows main\n"})

        rc, report, _ = self.run_check("trial", "p/rows")

        self.assertEqual(rc, 0)
        self.assertEqual(report[0]["overlap"], [])

    def test_branch_with_no_commits_of_its_own_is_empty_not_merged(self):
        git(self.repo, "branch", "p/started", self.base)
        self.main_moves(**{"App/Viewer.swift": "viewer 2\n"})

        rc, report, _ = self.run_check("trial", "p/started")

        self.assertEqual(rc, 0)
        self.assertEqual(report[0]["status"], "EMPTY")

    def test_rebase_merged_branch_is_merged(self):
        # gh pr merge --rebase puts new SHAs on main; the branch's patches are there, its commits are not.
        self.branch("p/done", **{"App/Grid.swift": "grid 2\n"})
        sha = git(self.repo, "rev-parse", "p/done").strip()
        git(self.origin, "fetch", "-q", str(self.repo), "p/done")
        self.main_moves(**{"App/Viewer.swift": "viewer 2\n"})
        git(self.origin, "cherry-pick", sha)
        git(self.repo, "fetch", "-q", "origin")

        rc, report, _ = self.run_check("trial", "p/done")

        self.assertEqual(rc, 0)
        self.assertEqual(report[0]["status"], "MERGED")

    def test_uncommitted_work_in_a_branch_worktree_is_flagged(self):
        # A trial merge only sees commits; uncommitted edits must be reported, not reported as clean.
        git(self.repo, "branch", "p/wip", self.base)
        wt = Path(self.tmp.name) / "wip"
        git(self.repo, "worktree", "add", "-q", str(wt), "p/wip")
        (wt / "App/Grid.swift").write_text("grid edited\n")

        rc, report, _ = self.run_check("trial")

        wip = next(r for r in report if r["branch"] == "p/wip")
        self.assertEqual(wip["status"], "EMPTY")
        self.assertTrue(wip["uncommitted"])

    def test_claim_names_in_flight_branches_that_already_change_the_planned_files(self):
        self.branch("p/watch", **{"App/Coordinator.swift": self.coordinator(5, "watch")})
        self.branch("p/grid", **{"App/Grid.swift": "grid 2\n"})

        rc, report, _ = self.run_check("claim", "--branches", "p/watch", "p/grid", "--",
                                       "App/Coordinator.swift", "App/Viewer.swift")

        self.assertEqual(rc, 1)
        self.assertEqual(report, [{"branch": "p/watch", "shared": ["App/Coordinator.swift"]}])

    def test_claim_with_no_shared_files_is_clear(self):
        self.branch("p/grid", **{"App/Grid.swift": "grid 2\n"})

        rc, report, _ = self.run_check("claim", "--branches", "p/grid", "--", "App/Other.swift")

        self.assertEqual(rc, 0)
        self.assertEqual(report, [])

    def test_claim_hotspot_refuses_and_says_to_sequence(self):
        self.branch("p/canvas", **{"App/CanvasWindowController.swift": "new canvas\n"})
        result = subprocess.run(["python3", str(SCRIPT), "claim", "--branches", "p/canvas", "--",
                                 "App/CanvasWindowController.swift"], cwd=self.repo,
                                capture_output=True, text=True, env=ENV)
        self.assertEqual(result.returncode, 1)
        self.assertIn("HOTSPOT", result.stdout)
        self.assertIn("sequence", result.stdout.lower())

    def test_record_rejects_ambiguous_paths_before_writing_even_against_a_hotspot(self):
        self.branch("p/canvas", **{"App/CanvasWindowController.swift": "new canvas\n"})
        claim_file = Path(ENV["MADO_CLAIMS_DIR"]) / "953.json"
        for bad in ("./App/CanvasWindowController.swift", "App//CanvasWindowController.swift",
                    "App/../App/CanvasWindowController.swift", "App/./CanvasWindowController.swift",
                    "/App/CanvasWindowController.swift"):
            rc, _, result = self.run_check("claim", "--branches", "p/canvas", "--record", "953", "--", bad)
            self.assertEqual(rc, 3, (bad, result.stdout, result.stderr))
            self.assertIn("invalid repository-relative claim path", result.stderr)
            self.assertFalse(claim_file.exists(), bad)

    def test_record_preserves_canonical_paths_and_directory_overlap(self):
        self.branch("p/canvas", **{"App/CanvasWindowController.swift": "new canvas\n"})
        rc, _, result = self.run_check("claim", "--branches", "p/canvas", "--record", "953", "--", "App/")
        self.assertEqual(rc, 1, result.stderr)
        self.assertIn("App/CanvasWindowController.swift", result.stdout)
        rc, _, result = self.run_check("claim", "--branches", "p/canvas", "--record", "953", "--", "App/With Space.swift")
        self.assertEqual(rc, 0, result.stderr)
        record = json.loads((Path(ENV["MADO_CLAIMS_DIR"]) / "953.json").read_text())
        self.assertEqual(record["paths"], ["App/With Space.swift"])
        rc, _, result = self.run_check("claim", "--branches", "p/canvas", "--record", "954", "--", "app/With Space.swift")
        self.assertEqual(rc, 0, result.stderr)

    def test_claim_ledger_hotspot_warns_without_refusal(self):
        self.branch("p/ledger", **{"docs/feature-ledger.md": "other row\n"})
        result = subprocess.run(["python3", str(SCRIPT), "claim", "--branches", "p/ledger", "--",
                                 "docs/feature-ledger.md"], cwd=self.repo,
                                capture_output=True, text=True, env=ENV)
        self.assertEqual(result.returncode, 0)
        self.assertIn("HOTSPOT-LEDGER", result.stdout)

    def test_claim_without_explicit_branches_checks_worktree_branch(self):
        self.branch("p/canvas", **{"App/CanvasWindowController.swift": "new canvas\n"})
        wt = Path(self.tmp.name) / "canvas-worktree"
        git(self.repo, "worktree", "add", "-q", str(wt), "p/canvas")
        result = subprocess.run(["python3", str(SCRIPT), "claim", "--", "App/CanvasWindowController.swift"],
                                cwd=self.repo, capture_output=True, text=True, env=ENV)
        self.assertEqual(result.returncode, 1)
        self.assertIn("HOTSPOT", result.stdout)

    def test_claim_sees_uncommitted_hotspot_in_other_worktree(self):
        self.branch("p/wip", **{"App/Grid.swift": "grid changed\n"})
        wt = Path(self.tmp.name) / "wip-worktree"
        git(self.repo, "worktree", "add", "-q", str(wt), "p/wip")
        (wt / "App/CanvasWindowController.swift").write_text("uncommitted canvas\n")
        result = subprocess.run(["python3", str(SCRIPT), "claim", "--", "App/CanvasWindowController.swift"],
                                cwd=self.repo, capture_output=True, text=True, env=ENV)
        self.assertEqual(result.returncode, 1)
        self.assertIn("HOTSPOT", result.stdout)

    def test_claim_committed_hotspot_rename_refuses_old_and_new_paths(self):
        git(self.repo, "switch", "-qc", "p/rename", self.base)
        git(self.repo, "mv", "App/CanvasWindowController.swift", "App/RenamedCanvas.swift")
        git(self.repo, "commit", "-qm", "rename canvas")
        git(self.repo, "switch", "-q", "--detach", self.base)
        for path in ("App/CanvasWindowController.swift", "App/RenamedCanvas.swift"):
            result = subprocess.run(["python3", str(SCRIPT), "claim", "--branches", "p/rename", "--", path],
                                    cwd=self.repo, capture_output=True, text=True, env=ENV)
            self.assertEqual(result.returncode, 1, path)
            self.assertIn("HOTSPOT", result.stdout, path)

    def test_claim_pending_hotspot_rename_refuses_old_path(self):
        git(self.repo, "branch", "p/pending", self.base)
        wt = Path(self.tmp.name) / "pending-worktree"
        git(self.repo, "worktree", "add", "-q", str(wt), "p/pending")
        git(wt, "mv", "App/CanvasWindowController.swift", "App/RenamedCanvas.swift")
        result = subprocess.run(["python3", str(SCRIPT), "claim", "--", "App/CanvasWindowController.swift"],
                                cwd=self.repo, capture_output=True, text=True, env=ENV)
        self.assertEqual(result.returncode, 1)
        self.assertIn("HOTSPOT", result.stdout)

    def test_claim_pending_hotspot_rename_new_path_has_one_hotspot_label(self):
        git(self.repo, "branch", "p/pending", self.base)
        wt = Path(self.tmp.name) / "pending-new-worktree"
        git(self.repo, "worktree", "add", "-q", str(wt), "p/pending")
        git(wt, "mv", "App/CanvasWindowController.swift", "App/RenamedCanvas.swift")
        result = subprocess.run(["python3", str(SCRIPT), "claim", "--", "App/RenamedCanvas.swift"],
                                cwd=self.repo, capture_output=True, text=True, env=ENV)
        self.assertEqual(result.returncode, 1)
        self.assertIn("HOTSPOT", result.stdout)
        self.assertNotIn("SHARED", result.stdout)

    def test_claim_hotspot_reports_both_other_branches(self):
        self.branch("p/first", **{"App/CanvasWindowController.swift": "first\n"})
        self.branch("p/second", **{"App/CanvasWindowController.swift": "second\n"})
        result = subprocess.run(["python3", str(SCRIPT), "claim", "--branches", "p/first", "p/second", "--",
                                 "App/CanvasWindowController.swift"], cwd=self.repo,
                                capture_output=True, text=True, env=ENV)
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout.count("HOTSPOT"), 2)

    def test_unknown_branch_is_a_usage_error(self):
        rc, _, result = self.run_check("trial", "p/nope")

        self.assertEqual(rc, 3)
        self.assertIn("p/nope", result.stderr)


if __name__ == "__main__":
    unittest.main()
