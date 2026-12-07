import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
from types import SimpleNamespace
import unittest
from unittest import mock

import workspace


@unittest.skipUnless(os.name == "posix", "Temporary workspaces use POSIX locks")
class WorkspaceTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.parent = Path(temporary.name).resolve()
        self.root = self.parent / "managed"
        self.root.mkdir(mode=0o700)
        patch = mock.patch.object(workspace, "workspace_root", return_value=self.root)
        self.addCleanup(patch.stop)
        patch.start()

    def make_release(self, patch, *, published, days_ago):
        work = workspace.release_workspace(self.root, f"v0.1.{patch}", "a" * 40)
        bundle = work / "packages"
        bundle.mkdir()
        (bundle / "app.apk").write_bytes(b"package")
        (work / "build.log").write_text("build output")
        used = work / workspace.LAST_USED
        used.touch()
        stamp = work / workspace.PUBLISHED if published else used
        stamp.touch()
        timestamp = time.time() - days_ago * workspace.DAY
        os.utime(stamp, (timestamp, timestamp))
        return bundle

    def test_clean_previews_and_expires_only_managed_packages(self):
        oldest = self.make_release(1, published=True, days_ago=10)
        recent = self.make_release(2, published=True, days_ago=5)
        latest = self.make_release(3, published=True, days_ago=1)
        retry = self.make_release(4, published=False, days_ago=6)
        expired = self.make_release(5, published=False, days_ago=8)
        unmanaged = self.root / f"v0.1.6-{'a' * 40}" / "packages"
        unmanaged.mkdir(parents=True)
        outside = self.parent / "legacy"
        outside.mkdir()
        (self.root / "qa-aaaaaaaa.noindex").symlink_to(outside, target_is_directory=True)

        self.assertEqual(workspace.clean(), 0)
        self.assertTrue(oldest.is_dir())
        self.assertTrue(expired.is_dir())
        self.assertEqual(workspace.clean(apply=True), 0)
        for bundle in (oldest, expired):
            self.assertFalse(bundle.exists())
            self.assertTrue((bundle.parent / "build.log").is_file())
        for bundle in (recent, latest, retry, unmanaged, outside):
            self.assertTrue(bundle.is_dir())

    def test_clean_respects_lock_inherited_by_a_child(self):
        expired = self.make_release(1, published=False, days_ago=8)
        with workspace.workspace_lock() as (_, lease):
            child = subprocess.Popen([sys.executable, "-c", "import sys; sys.stdin.read()"],
                                     stdin=subprocess.PIPE, pass_fds=(lease,))
        try:
            self.assertEqual(workspace.clean(apply=True), 0)
            self.assertTrue(expired.is_dir())
        finally:
            child.communicate(timeout=10)
        self.assertEqual(workspace.clean(apply=True), 0)
        self.assertFalse(expired.exists())

    def test_clean_keeps_checkout_with_open_files_until_it_is_idle(self):
        scratch = self.root / "qa-aaaaaaaa.noindex"
        scratch.mkdir()
        fresh = self.root / "build-bbbbbbbb.noindex"
        fresh.mkdir()
        stale = time.time() - 2 * workspace.DAY
        os.utime(scratch, (stale, stale))
        with mock.patch.object(workspace, "open_paths", return_value={scratch / "avd" / "userdata.img"}):
            self.assertEqual(workspace.clean(apply=True), 0)
        self.assertTrue(scratch.is_dir())
        with mock.patch.object(workspace, "open_paths", return_value=set()):
            self.assertEqual(workspace.clean(apply=True), 0)
        self.assertFalse(scratch.exists())
        self.assertTrue(fresh.is_dir())

    def test_qa_returns_failure_after_removing_checkout_and_avd(self):
        repo = self.parent / "repo"
        repo.mkdir()
        subprocess.run(["git", "init", "-q"], cwd=repo, check=True)
        subprocess.run(["git", "-c", "user.name=QA", "-c", "user.email=qa@example.invalid",
                        "commit", "-q", "--allow-empty", "-m", "QA fixture"], cwd=repo, check=True)
        evidence = self.parent / "evidence.txt"
        script = (
            "from pathlib import Path; import os, sys\n"
            "scratch = Path(os.environ['MAOKAI_QA_DIR'])\n"
            "assert Path.cwd() == scratch / 'source'\n"
            "avd = Path(os.environ['ANDROID_AVD_HOME'])\n"
            "assert avd == scratch / 'avd'\n"
            "(avd / 'userdata.img').write_bytes(b'qa')\n"
            "Path(sys.argv[1]).write_text(str(scratch))\n"
            "sys.exit(7)\n"
        )
        command = ["--", sys.executable, "-c", script, str(evidence)]
        with mock.patch.object(workspace, "ROOT", repo), mock.patch.object(workspace, "open_paths", return_value=set()):
            self.assertEqual(workspace.qa(SimpleNamespace(command=command, ref="HEAD")), 7)
        scratch = Path(evidence.read_text())
        self.assertFalse(scratch.exists())
        self.assertNotIn(str(scratch), subprocess.check_output(["git", "worktree", "list"], cwd=repo, text=True))
