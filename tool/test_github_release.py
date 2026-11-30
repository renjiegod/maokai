import json
from pathlib import Path
import shutil
import struct
import tempfile
import unittest
from zipfile import ZipFile

import github_release
from github_release import collect, fixed_file_version, server_manifest, verify_windows
from release import ASSETS, ROOT, bump_version, read_version

COMMIT = "3233e804500b1ac514eb84fc352e8e1fa3b94794"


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
