import json
import os
from pathlib import Path
import shutil
import struct
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock
from zipfile import ZipFile

import github_release
from github_release import collect, fixed_file_version, server_manifest, verify_windows
from release import ASSETS, ROOT, bump_version, read_version

COMMIT = "3233e804500b1ac514eb84fc352e8e1fa3b94794"
RUN_URL = "https://github.com/renjiegod/maokai/actions/runs/42"


def pe(machine, extra=b""):
    header = bytearray(0x80)
    header[:2] = b"MZ"
    struct.pack_into("<I", header, 0x3C, 0x40)
    header[0x40:0x44] = b"PE\0\0"
    struct.pack_into("<H", header, 0x44, machine)
    return bytes(header) + extra


class ReceiptTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.packages = Path(temporary.name)
        for target, names in ASSETS.items():
            self.write(target, {"version": "0.3.0", "build": 4, "update_url": "", "commit": COMMIT, "dirty": False})
            for name in names:
                (self.packages / target / name).write_bytes(name.encode())

    def write(self, target, receipt):
        directory = self.packages / target
        directory.mkdir(exist_ok=True)
        (directory / "build.json").write_text(json.dumps(receipt), encoding="utf-8")

    def test_matching_clean_receipts(self):
        version, build, commit, files = collect(self.packages)
        self.assertEqual((version, build, commit), ("0.3.0", 4, COMMIT))
        self.assertEqual(sorted(f.name for f in files), sorted(n for names in ASSETS.values() for n in names))

    def test_rejects_mixed_dirty_old_or_custom_builds(self):
        cases = {
            "commit": {"commit": "0" * 40},
            "build": {"build": 5},
            "dirty": {"dirty": True},
            "missing commit": {"commit": None},
            "update url": {"update_url": "https://example.test/latest.json"},
        }
        for label, change in cases.items():
            with self.subTest(label):
                receipt = {"version": "0.3.0", "build": 4, "update_url": "", "commit": COMMIT, "dirty": False, **change}
                for target in ASSETS:
                    if label in ("dirty", "missing commit", "update url") or target == "windows":
                        self.write(target, receipt)
                with self.assertRaises(ValueError):
                    collect(self.packages)
                self.setUp()

    def test_missing_package(self):
        (self.packages / "macos" / ASSETS["macos"][0]).unlink()
        with self.assertRaises(ValueError):
            collect(self.packages)

    def test_draft_retry_uploads_only_missing_or_mismatched_files(self):
        _, _, _, files = collect(self.packages)
        hashes = {path.name: (path.stat().st_size, github_release.file_hash(path)) for path in files}
        checksums = self.packages / "SHA256SUMS"
        checksums.write_text("".join(f"{digest}  {name}\n" for name, (_, digest) in sorted(hashes.items())))
        hashes[checksums.name] = (checksums.stat().st_size, github_release.file_hash(checksums))
        assets = [{"name": name, "size": size, "digest": f"sha256:{digest}", "state": "uploaded"}
                  for name, (size, digest) in hashes.items()]
        notes = self.packages / "notes.md"
        notes.write_text("Release notes\n")
        complete = {"isDraft": True, "targetCommitish": COMMIT, "assets": assets, "url": "https://example.test/draft"}
        partial = {**complete, "assets": [*assets[1:-1], {**assets[-1], "state": "starter"}]}
        with mock.patch.multiple(github_release, require_main=mock.DEFAULT, require_new_version=mock.DEFAULT,
                                 run=mock.DEFAULT, release_view=mock.DEFAULT, version_at=mock.DEFAULT) as fakes:
            fakes["version_at"].return_value = ("0.3.0", 4)
            fakes["release_view"].side_effect = [partial, complete]
            github_release.upload_draft(self.packages, notes)
        upload = fakes["run"].call_args.args
        self.assertEqual(upload[:4], ("gh", "release", "upload", "v0.3.0"))
        self.assertEqual([Path(path).name for path in upload[7:]], [files[0].name, "SHA256SUMS"])


class PublishGateTest(unittest.TestCase):
    def setUp(self):
        assets = [
            {"name": name, "size": 1, "state": "uploaded", "digest": "sha256:" + "0" * 64}
            for name in {name for names in ASSETS.values() for name in names} | {"SHA256SUMS"}
        ]
        self.draft = {"isDraft": True, "targetCommitish": COMMIT, "assets": assets}

    def test_unfinished_or_failed_main_ci_leaves_the_release_draft(self):
        for ci in (None, {"status": "in_progress"}, {"status": "completed", "conclusion": "failure"}):
            with self.subTest(ci=ci):
                with mock.patch.multiple(github_release, require_main=mock.DEFAULT, release_view=mock.DEFAULT,
                                         main_ci_run=mock.DEFAULT, run=mock.DEFAULT, server_push=mock.DEFAULT) as fakes:
                    fakes["release_view"].return_value = self.draft
                    fakes["main_ci_run"].return_value = {"html_url": RUN_URL, **ci} if ci else None
                    with self.assertRaisesRegex(ValueError, "main CI"):
                        github_release.publish_release("v0.3.0", wait=0)
                    fakes["run"].assert_not_called()
                    fakes["server_push"].assert_not_called()

    def test_promotion_allows_a_draft_without_a_git_tag(self):
        with mock.patch.multiple(github_release, require_main=mock.DEFAULT, require_new_version=mock.DEFAULT,
                                 main_ci_run=mock.DEFAULT, release_view=mock.DEFAULT, run=mock.DEFAULT,
                                 gh_api_or_none=mock.DEFAULT, server_push=mock.DEFAULT) as fakes:
            fakes["release_view"].return_value = self.draft
            fakes["main_ci_run"].return_value = {"status": "completed", "conclusion": "success", "html_url": RUN_URL}
            fakes["gh_api_or_none"].return_value = None
            github_release.publish_release("v0.3.0", wait=0)
            fakes["gh_api_or_none"].assert_called_once_with(f"repos/{github_release.REPO}/git/ref/tags/v0.3.0")
            self.assertIn("--draft=false", fakes["run"].call_args.args)
            fakes["server_push"].assert_called_once_with("v0.3.0", allow_older=False)

    @unittest.skipUnless(os.name == "posix", "ship uses POSIX workspaces")
    def test_ship_stops_at_a_failed_macos_launch_check(self):
        with tempfile.TemporaryDirectory() as folder:
            work = Path(folder).resolve()
            notes = work / "notes.md"
            notes.write_text("Release notes\n")
            args = SimpleNamespace(ref=COMMIT, work_dir=work, notes=notes, wait=40)
            with mock.patch.multiple(github_release, commit_sha=mock.DEFAULT, version_at=mock.DEFAULT,
                                     require_main=mock.DEFAULT, release_view=mock.DEFAULT,
                                     require_new_version=mock.DEFAULT, prepare_packages=mock.DEFAULT,
                                     run=mock.DEFAULT, upload_draft=mock.DEFAULT, publish_release=mock.DEFAULT) as fakes:
                fakes["commit_sha"].return_value = COMMIT
                fakes["version_at"].return_value = ("0.3.0", 4)
                fakes["release_view"].return_value = None
                fakes["prepare_packages"].return_value = work / "packages"
                fakes["run"].side_effect = ValueError("macOS launch failed")
                with mock.patch.object(github_release.platform, "system", return_value="Darwin"), \
                     mock.patch.object(github_release.platform, "machine", return_value="arm64"), \
                     mock.patch.object(github_release.workspace, "workspace_root", return_value=work / "managed"):
                    with self.assertRaisesRegex(ValueError, "macOS launch failed"):
                        github_release.ship(args)
                fakes["prepare_packages"].assert_called_once_with(work, COMMIT, "0.3.0", 4, 40, mock.ANY)
                self.assertIn("check-macos", fakes["run"].call_args.args)
                fakes["upload_draft"].assert_not_called()
                fakes["publish_release"].assert_not_called()

    @unittest.skipUnless(os.name == "posix", "ship uses POSIX workspaces")
    def test_managed_retry_records_completion_only_after_server_sync(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder) / "managed"
            work = root / f"v0.3.0-{COMMIT}"
            args = SimpleNamespace(ref=COMMIT, work_dir=None, notes=None, wait=40)
            with mock.patch.multiple(github_release, commit_sha=mock.DEFAULT, version_at=mock.DEFAULT,
                                     require_main=mock.DEFAULT, release_view=mock.DEFAULT,
                                     require_new_version=mock.DEFAULT, prepare_packages=mock.DEFAULT,
                                     server_push=mock.DEFAULT) as fakes:
                fakes["commit_sha"].return_value = COMMIT
                fakes["version_at"].return_value = ("0.3.0", 4)
                fakes["release_view"].return_value = {"isDraft": False}
                fakes["server_push"].side_effect = ValueError("server sync failed")
                with mock.patch.object(github_release.platform, "system", return_value="Darwin"), \
                     mock.patch.object(github_release.platform, "machine", return_value="arm64"), \
                     mock.patch.object(github_release.workspace, "workspace_root", return_value=root):
                    with self.assertRaisesRegex(ValueError, "server sync failed"):
                        github_release.ship(args)
                    self.assertTrue((work / github_release.workspace.LAST_USED).is_file())
                    self.assertFalse((work / github_release.workspace.PUBLISHED).exists())
                    fakes["server_push"].side_effect = None
                    github_release.ship(args)
                self.assertTrue((work / github_release.workspace.PUBLISHED).is_file())
                fakes["prepare_packages"].assert_not_called()


class WindowsTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.dir = Path(temporary.name)

    def make(self, version_info, machine=0x8664, files=("flutter_windows.dll", "data/app.so", "vcruntime140.dll")):
        portable = self.dir / "Maokai-Windows-x64.zip"
        with ZipFile(portable, "w") as archive:
            archive.writestr("maokai.exe", pe(machine, version_info))
            for name in files:
                archive.writestr(name, b"x")
        installer = self.dir / "Maokai-Windows-x64-Setup.exe"
        installer.write_bytes(pe(0x14C))
        return portable, installer

    def test_accepts_matching_x64_build(self):
        verify_windows(*self.make(fixed_file_version("0.2.0", 3)), "0.2.0", 3)
        # Matches the bytes checked by hand for the 0.1.1+2 release.
        self.assertEqual(fixed_file_version("0.1.1", 2), struct.pack("<IIIII", 0xFEEF04BD, 0x10000, 1, (1 << 16) + 2, 1))

    def test_rejects_wrong_version_architecture_or_files(self):
        with self.assertRaises(ValueError):
            verify_windows(*self.make(fixed_file_version("0.1.1", 2)), "0.2.0", 3)
        with self.assertRaises(ValueError):
            verify_windows(*self.make(fixed_file_version("0.2.0", 3), machine=0x14C), "0.2.0", 3)
        with self.assertRaises(ValueError):
            verify_windows(*self.make(fixed_file_version("0.2.0", 3), files=("data/app.so",)), "0.2.0", 3)

    def test_main_ci_artifact_is_used_while_other_jobs_run(self):
        artifact = {"id": 55, "expired": False}
        responses = [
            {"workflow_runs": [{"id": 42, "status": "in_progress", "html_url": RUN_URL}]},
            {"artifacts": [artifact]},
        ]
        with mock.patch.object(github_release, "gh_api", side_effect=responses) as api:
            self.assertEqual(github_release.windows_source(COMMIT, wait=0), (42, artifact))
        self.assertIn(f"event=push&head_sha={COMMIT}", api.call_args_list[0].args[0])
        self.assertEqual(api.call_count, 2)


class ServerManifestTest(unittest.TestCase):
    def test_converts_published_release(self):
        digest = "ab" * 32
        manifest = server_manifest({
            "tag_name": "v0.2.0",
            "draft": False,
            "prerelease": False,
            "body": " 新功能\n",
            "published_at": "2026-11-29T23:47:53Z",
            "assets": [
                {"name": "app-arm64-v8a-tv-release.apk", "size": 10, "state": "uploaded", "digest": f"sha256:{digest}"},
                {"name": "pending.zip", "size": 10, "state": "starter", "digest": f"sha256:{digest}"},
                {"name": "nodigest.zip", "size": 10, "state": "uploaded", "digest": None},
            ],
        })
        self.assertEqual(manifest["schema"], 2)
        self.assertEqual(manifest["version"], "0.2.0")
        self.assertEqual(manifest["notes"], "新功能")
        self.assertEqual(
            manifest["assets"],
            [{
                "name": "app-arm64-v8a-tv-release.apk",
                "size": 10,
                "sha256": digest,
                "url": f"https://github.com/{github_release.REPO}/releases/download/v0.2.0/app-arm64-v8a-tv-release.apk",
            }],
        )

    def test_rejects_drafts(self):
        with self.assertRaises(ValueError):
            server_manifest({"tag_name": "v0.2.0", "draft": True, "assets": []})


class VersionTest(unittest.TestCase):
    def test_bump_updates_every_copy(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            for name in ("pubspec.yaml", "lib/diagnostics.dart", "lib/emby/api.dart", "windows/packaging/Maokai.iss"):
                (root / name).parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(ROOT / name, root / name)
            version, build = read_version(root)
            major, minor, _ = map(int, version.split("."))
            target = f"{major}.{minor + 1}.0"
            self.assertEqual(bump_version(root, target), (target, build + 1))
            self.assertEqual(read_version(root), (target, build + 1))
            with self.assertRaises(ValueError):
                bump_version(root, version)
            api = root / "lib/emby/api.dart"
            api.write_text(api.read_text(encoding="utf-8").replace(target, version), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "api.dart"):
                read_version(root)


if __name__ == "__main__":
    unittest.main()
