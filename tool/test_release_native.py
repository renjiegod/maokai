import hashlib
import json
import os
from pathlib import Path
import re
import stat
import tempfile
import unittest
from unittest.mock import patch

from release_native import ANDROID_LIBMPV_SHA256, _cache_file, _package_path, _prepare_android_libmpv

ROOT = Path(__file__).resolve().parents[1]
GRADLE_ENTRY = (
    '["url": "https://github.com/media-kit/libmpv-android-video-build/releases/download/{version}/{name}", '
    '"md5": "{md5}", "destination": file("$buildDir/{version}/{name}")]'
)


@unittest.skipUnless(os.name == "posix", "需要 POSIX 文件权限")
class NativeCachePermissionsTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name)
        self.cache = root / "cache"
        self.cache.mkdir()
        self.name = "libsqlite3.arm64.macos.dylib"
        self.destination = root / "download" / "libsqlite3.dylib"
        self.contents = b"pinned SQLite binary"

    def valid(self, path):
        return path.read_bytes() == self.contents

    def test_copied_cache_file_has_mode_0644(self):
        source = self.cache / self.name
        source.write_bytes(self.contents)
        source.chmod(0o600)

        _cache_file(self.destination, self.cache, self.name, self.valid)

        self.assertEqual(self.destination.read_bytes(), self.contents)
        self.assertEqual(stat.S_IMODE(self.destination.stat().st_mode), 0o644)

    def test_valid_private_cache_file_is_fixed_without_a_source(self):
        self.destination.parent.mkdir()
        self.destination.write_bytes(self.contents)
        self.destination.chmod(0o600)

        _cache_file(self.destination, None, self.name, self.valid)

        self.assertEqual(self.destination.read_bytes(), self.contents)
        self.assertEqual(stat.S_IMODE(self.destination.stat().st_mode), 0o644)


class AndroidLibmpvTest(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        directory = Path(temporary.name)
        self.root = directory / "source"
        self.cache = directory / "cache"
        self.cache.mkdir()
        self.package = directory / "pub/media_kit_libs_android_video-1.3.8"
        (self.package / "android").mkdir(parents=True)
        config = self.root / ".dart_tool/package_config.json"
        config.parent.mkdir(parents=True)
        packages = [{"name": "media_kit_libs_android_video", "rootUri": self.package.as_uri()}]
        config.write_text(json.dumps({"configVersion": 2, "packages": packages}), encoding="utf-8")
        self.archives = {name: f"libmpv {name}".encode("utf-8") for name in ("default-arm64-v8a.jar", "default-x86.jar")}
        self.write_script("v1.1.7")
        self.pins = {
            f"libmpv-android-video-v1.1.7-{name}": hashlib.sha256(data).hexdigest()
            for name, data in self.archives.items()
        }

    def write_script(self, version):
        entries = ",\n".join(
            GRADLE_ENTRY.format(version=version, name=name, md5=hashlib.md5(data).hexdigest())
            for name, data in self.archives.items()
        )
        script = f"def filesToDownload = [\n{entries}\n]\n"
        (self.package / "android/build.gradle").write_text(script, encoding="utf-8")

    def cache_archives(self, version="v1.1.7"):
        for name, data in self.archives.items():
            (self.cache / f"libmpv-android-video-{version}-{name}").write_bytes(data)

    def seeded(self, name):
        return self.root / "build/media_kit_libs_android_video/v1.1.7" / name

    def test_seeds_every_archive_where_the_gradle_script_looks_first(self):
        self.cache_archives()
        with patch.dict(ANDROID_LIBMPV_SHA256, self.pins, clear=True):
            _prepare_android_libmpv(self.root, self.cache)
            for name, data in self.archives.items():
                self.assertEqual(self.seeded(name).read_bytes(), data)
            # Seeded archives stay usable without the cache.
            _prepare_android_libmpv(self.root, None)

    def test_rejects_an_archive_that_differs_from_the_pinned_sha256(self):
        self.cache_archives()
        pins = {**self.pins, "libmpv-android-video-v1.1.7-default-x86.jar": "0" * 64}
        with patch.dict(ANDROID_LIBMPV_SHA256, pins, clear=True):
            with self.assertRaisesRegex(ValueError, "default-x86.jar"):
                _prepare_android_libmpv(self.root, self.cache)
        self.assertFalse(self.seeded("default-x86.jar").exists())

    def test_rejects_an_archive_that_differs_from_the_gradle_checksum(self):
        self.cache_archives()
        self.archives["default-x86.jar"] = b"other build"
        self.write_script("v1.1.7")
        with patch.dict(ANDROID_LIBMPV_SHA256, self.pins, clear=True):
            with self.assertRaisesRegex(ValueError, "default-x86.jar"):
                _prepare_android_libmpv(self.root, self.cache)

    def test_a_new_libmpv_release_needs_new_pins(self):
        self.write_script("v1.1.8")
        self.cache_archives("v1.1.8")
        with patch.dict(ANDROID_LIBMPV_SHA256, self.pins, clear=True):
            with self.assertRaisesRegex(ValueError, "未锁定 libmpv-android-video-v1.1.8-default-arm64-v8a.jar"):
                _prepare_android_libmpv(self.root, self.cache)

    @unittest.skipUnless((ROOT / ".dart_tool/package_config.json").is_file(), "需要先运行 flutter pub get")
    def test_pins_cover_the_locked_package_downloads(self):
        script = (_package_path(ROOT, "media_kit_libs_android_video") / "android/build.gradle").read_text(encoding="utf-8")
        downloads = re.findall(r'releases/download/([^/]+)/([^"]+)"', script)
        self.assertEqual(
            {f"libmpv-android-video-{version}-{name}" for version, name in downloads},
            set(ANDROID_LIBMPV_SHA256),
        )
        for name, digest in ANDROID_LIBMPV_SHA256.items():
            self.assertRegex(digest, r"^[0-9a-f]{64}$", name)


if __name__ == "__main__":
    unittest.main()
