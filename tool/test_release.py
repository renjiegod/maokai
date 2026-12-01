import argparse
import json
import os
from pathlib import Path
import plistlib
import shutil
import signal
import stat
import tempfile
import unittest
from unittest.mock import patch
from zipfile import ZipFile

from release import ANDROID_X64_ASSETS, ASSETS, LSREGISTER, build_macos, build_windows, check_macos, file_hash, publish


class PublishTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        directory = Path(temporary.name)
        self.packages = directory / "packages"
        self.root = directory / "http"
        self.args = argparse.Namespace(packages=self.packages, root=self.root, notes=None)
        self.latest = self.root / "latest.json"
        self.archive = self.root / "releases/0.1.2+3"
        self.make_packages()

    def make_packages(self, version="0.1.2", build=3):
        info = {"version": version, "build": build, "update_url": "https://downloads.example.test/latest.json"}
        for platform, names in ASSETS.items():
            directory = self.packages / platform
            directory.mkdir(parents=True, exist_ok=True)
            (directory / "build.json").write_text(json.dumps(info), encoding="utf-8")
            for name in names:
                (directory / name).write_bytes(name.encode("utf-8"))

    def test_publish_and_retry_preserve_package_checksums(self):
        publish(self.args)
        manifest = self.latest.read_bytes()
        self.assertEqual((self.archive / "release.json").read_bytes(), manifest)
        for asset in json.loads(manifest)["assets"]:
            package = self.archive / asset["name"]
            self.assertEqual(package.stat().st_size, asset["size"])
            self.assertEqual(file_hash(package), asset["sha256"])
        publish(self.args)
        self.assertEqual(self.latest.read_bytes(), manifest)

    def test_recovers_after_version_directory_is_published(self):
        with patch.object(Path, "replace", side_effect=OSError("interrupted manifest write")):
            with self.assertRaises(OSError):
                publish(self.args)
        self.assertTrue(self.archive.is_dir())
        self.assertFalse(self.latest.exists())
        publish(self.args)
        self.assertEqual(self.latest.read_bytes(), (self.archive / "release.json").read_bytes())

    def test_mixed_builds_and_missing_packages_leave_current_feed(self):
        publish(self.args)
        manifest = self.latest.read_bytes()
        self.make_packages(version="0.1.3", build=4)
        receipt = self.packages / "windows/build.json"
        newer_receipt = receipt.read_text(encoding="utf-8")
        receipt.write_text(newer_receipt.replace("0.1.3", "0.1.2"), encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "必须一致"):
            publish(self.args)
        self.assertEqual(self.latest.read_bytes(), manifest)
        receipt.write_text(newer_receipt, encoding="utf-8")
        (self.packages / "windows" / ASSETS["windows"][0]).unlink()
        with self.assertRaisesRegex(ValueError, "缺少有效的安装包"):
            publish(self.args)
        self.assertEqual(self.latest.read_bytes(), manifest)

    def test_older_version_cannot_replace_feed(self):
        publish(self.args)
        manifest = self.latest.read_bytes()
        self.make_packages(version="0.1.1", build=2)
        with self.assertRaisesRegex(ValueError, "同时高于"):
            publish(self.args)
        self.assertEqual(self.latest.read_bytes(), manifest)

    def test_optional_android_x64_requires_both_flavors(self):
        android = self.packages / "android"
        receipt = android / "build.json"
        info = json.loads(receipt.read_text(encoding="utf-8"))
        info["android_x64"] = True
        receipt.write_text(json.dumps(info), encoding="utf-8")
        with self.assertRaisesRegex(ValueError, "缺少有效的安装包"):
            publish(self.args)
        self.assertFalse(self.latest.exists())
        for name in ANDROID_X64_ASSETS:
            (android / name).write_bytes(name.encode("utf-8"))
        publish(self.args)
        names = {asset["name"] for asset in json.loads(self.latest.read_bytes())["assets"]}
        self.assertTrue(set(ANDROID_X64_ASSETS).issubset(names))


class WindowsPackageTest(unittest.TestCase):
    def test_portable_zip_and_installer_use_the_same_windows_build(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            stage = root / "packages"
            stage.mkdir()
            program_files = root / "Program Files (x86)"
            compiler = program_files / "Inno Setup 6/ISCC.exe"
            compiler.parent.mkdir(parents=True)
            compiler.touch()
            studio = root / "Visual Studio"
            redist = studio / "VC/Redist/MSVC/14.36.0/x64/Microsoft.VC143.CRT"
            redist.mkdir(parents=True)
            (redist / "vcruntime140.dll").write_bytes(b"runtime")
            runner = root / "build/windows/x64/runner/Release"
            (runner / "data").mkdir(parents=True)
            (runner / "maokai.exe").write_bytes(b"launcher")
            (runner / "data/app.so").write_bytes(b"application")

            def invoke(*command, **kwargs):
                if command[0].name == "vswhere.exe":
                    return str(studio)
                self.assertEqual(command, (compiler, "/DAppVersion=0.1.2", f"/O{stage}", root / "windows/packaging/Maokai.iss"))
                self.assertEqual((runner / "vcruntime140.dll").read_bytes(), b"runtime")
                (stage / ASSETS["windows"][1]).write_bytes(b"installer fixture")

            with patch.dict(os.environ, {"ProgramFiles(x86)": str(program_files), "MAOKAI_INNO_SETUP": str(compiler)}):
                with patch("release.ROOT", root), patch("release.run", side_effect=invoke):
                    build_windows(None, "", stage, {"version": "0.1.2"}, True)
            with ZipFile(stage / ASSETS["windows"][0]) as portable:
                self.assertEqual(set(portable.namelist()), {"maokai.exe", "data/app.so", "vcruntime140.dll"})
            self.assertTrue((stage / ASSETS["windows"][1]).is_file())


@unittest.skipUnless(os.name == "posix", "需要 POSIX 文件权限")
class MacPackagePermissionsTest(unittest.TestCase):
    def test_rejects_private_bundle_files_and_directories_before_packaging(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            app = root / "build/macos/Build/Products/Release/maokai.app"
            sqlite = app / "Contents/Frameworks/sqlite3.framework/Versions/A/sqlite3"
            sqlite.parent.mkdir(parents=True)
            sqlite.write_bytes(b"SQLite")
            receipt = {"version": "0.5.2", "build": 8}
            info = {"CFBundleShortVersionString": receipt["version"], "CFBundleVersion": str(receipt["build"])}
            (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
            stage = root / "packages"
            stage.mkdir()

            for path, mode in ((sqlite, 0o600), (sqlite.parent, 0o744), (app, 0o700)):
                with self.subTest(path=path.relative_to(app.parent)):
                    original_mode = stat.S_IMODE(path.stat().st_mode)
                    path.chmod(mode)
                    try:
                        with patch("release.ROOT", root), patch("release.run") as run:
                            with self.assertRaisesRegex(ValueError, rf"{path.name}.*{mode:04o}"):
                                build_macos(None, "", stage, receipt, reuse=True)
                            run.assert_not_called()
                    finally:
                        path.chmod(original_mode)


class MacLaunchCheckTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        dmg = Path(temporary.name) / ASSETS["macos"][0]
        dmg.write_bytes(b"disk image")
        self.args = argparse.Namespace(dmg=dmg, expect="0.5.2+8", seconds=3)
        self.bundle = {"CFBundleIdentifier": "io.github.renjiegod.maokai", "CFBundleShortVersionString": "0.5.2", "CFBundleVersion": "8"}
        self.sqlite_mode = 0o644
        self.processes = {}
        self.commands = []

    def invoke(self, *command, **kwargs):
        command = tuple(str(part) for part in command)
        self.commands.append(command)
        if command[0] == "ps":
            return "\n".join(f"{pid} {path}" for pid, path in self.processes.items())
        if command[:2] == ("hdiutil", "attach"):
            contents = Path(command[command.index("-mountpoint") + 1]) / "maokai.app/Contents"
            sqlite = contents / "Frameworks/sqlite3.framework/Versions/A/sqlite3"
            sqlite.parent.mkdir(parents=True)
            sqlite.write_bytes(b"SQLite")
            sqlite.chmod(self.sqlite_mode)
            (contents / "Info.plist").write_bytes(plistlib.dumps(self.bundle))
        elif command[:2] == ("hdiutil", "detach"):
            shutil.rmtree(Path(command[2]) / "maokai.app")
        elif command[0] == "ditto":
            shutil.copytree(command[-2], command[-1])
        elif command[0] == "open":
            self.processes[4242] = f"{command[-1]}/Contents/MacOS/maokai"
        return ""

    def kill(self, pid, number):
        if pid not in self.processes:
            raise ProcessLookupError(pid)
        if number in (signal.SIGTERM, signal.SIGKILL):
            del self.processes[pid]

    def check(self, sleep=None):
        with patch("release.platform.system", return_value="Darwin"), patch("release.run", side_effect=self.invoke):
            with patch("release.os.kill", side_effect=self.kill), patch("release.time.sleep", side_effect=sleep):
                check_macos(self.args)

    def test_runs_a_copy_spotlight_skips_and_removes_it(self):
        self.check()
        opened = Path(next(command[-1] for command in self.commands if command[0] == "open"))
        self.assertTrue(opened.parent.name.endswith(".noindex"))
        self.assertNotIn("Applications", opened.parts)
        self.assertIn((LSREGISTER, "-u", str(opened)), self.commands)
        self.assertFalse(opened.parent.exists())
        self.assertEqual(self.processes, {})

    def test_refuses_while_maokai_is_running(self):
        self.processes[7] = "/Applications/maokai.app/Contents/MacOS/maokai"
        with self.assertRaisesRegex(ValueError, "请先退出"):
            self.check()
        self.assertEqual([command[0] for command in self.commands], ["ps"])
        self.assertIn(7, self.processes)

    @unittest.skipUnless(os.name == "posix", "需要 POSIX 文件权限")
    def test_rejects_a_private_library_in_the_dmg_before_copying_or_launching(self):
        self.sqlite_mode = 0o600
        with self.assertRaisesRegex(ValueError, r"sqlite3.*0600"):
            self.check()
        self.assertFalse(any(command[0] in {"ditto", "open"} for command in self.commands))
        detached = Path(next(command[2] for command in self.commands if command[:2] == ("hdiutil", "detach")))
        self.assertFalse(detached.parent.exists())

    def test_other_version_is_removed_without_starting(self):
        self.bundle["CFBundleVersion"] = "7"
        with self.assertRaisesRegex(ValueError, "应为"):
            self.check()
        self.assertFalse(any(command[0] == "open" for command in self.commands))
        copied = Path(next(command[-1] for command in self.commands if command[0] == "ditto"))
        self.assertFalse(copied.parent.exists())

    def test_copy_is_removed_when_the_app_quits_early(self):
        def sleep(seconds):
            if seconds == self.args.seconds:
                self.processes.clear()

        with self.assertRaisesRegex(ValueError, "就退出了"):
            self.check(sleep)
        opened = Path(next(command[-1] for command in self.commands if command[0] == "open"))
        self.assertFalse(opened.parent.exists())
