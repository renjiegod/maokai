"""Prepare the pinned native binaries from local files before Flutter builds."""

import hashlib
import json
import os
from pathlib import Path
import platform
import re
import shutil
import tempfile
from urllib.parse import urljoin, urlsplit
from urllib.request import url2pathname
from zipfile import is_zipfile


def file_hash(path, algorithm="sha256"):
    digest = hashlib.new(algorithm)
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _cache_file(destination, cache, name, valid):
    if destination.is_file() and valid(destination):
        return
    source = cache / name if cache else None
    if source is None or not source.is_file() or not valid(source):
        raise ValueError(f"缺少可校验的原生依赖 {name}，请从内部镜像放入 --native-cache。")
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=destination.parent, delete=False) as staged:
        temporary = Path(staged.name)
    try:
        shutil.copyfile(source, temporary)
        if not valid(temporary):
            raise ValueError(f"复制过程中原生依赖发生变化：{name}")
        os.replace(temporary, destination)
    finally:
        temporary.unlink(missing_ok=True)


def _package_path(root, name):
    config = root / ".dart_tool/package_config.json"
    packages = json.loads(config.read_text(encoding="utf-8"))["packages"]
    package = next((item for item in packages if item["name"] == name), None)
    if package is None:
        raise ValueError(f"Flutter 缓存缺少依赖 {name}。")
    uri = urlsplit(urljoin(config.as_uri(), package["rootUri"]))
    return Path(url2pathname(uri.path if not uri.netloc else f"//{uri.netloc}{uri.path}"))


def _prepare_sqlite(root, cache, target, android_x64):
    names = {
        "macos": "libsqlite3.arm64.macos.dylib",
        "windows": "sqlite3.x64.windows.dll",
    }
    if target == "android":
        binaries = ["libsqlite3.arm.android.so", "libsqlite3.arm64.android.so"]
        if android_x64:
            binaries.append("libsqlite3.x64.android.so")
        host = {"Darwin": "macos", "Linux": "linux", "Windows": "windows"}[platform.system()]
        machine = platform.machine().lower()
        arch = {"aarch64": "arm64", "arm64": "arm64", "amd64": "x64", "x86_64": "x64"}[machine]
        host_file = {
            "macos": f"libsqlite3.{arch}.macos.dylib",
            "linux": f"libsqlite3.{arch}.linux.so",
            "windows": f"sqlite3.{arch}.windows.dll",
        }
        binaries.append(host_file[host])
    else:
        binaries = [names[target]]
    package = _package_path(root, "sqlite3")
    hashes = dict(
        re.findall(r"'([^']+)':\s*'([0-9a-f]{64})'", (package / "lib/src/hook/asset_hashes.dart").read_text(encoding="utf-8"))
    )
    for name in binaries:
        expected = hashes.get(name)
        if expected is None:
            raise ValueError(f"锁定的 SQLite 依赖未提供 {name} 的校验值。")
        suffix = Path(name).suffix
        bundled = "sqlite3.dll" if suffix == ".dll" else f"libsqlite3{suffix}"
        destination = root / f".dart_tool/hooks_runner/shared/sqlite3/build/download-{expected[:8]}" / bundled
        _cache_file(destination, cache, name, lambda file: file_hash(file) == expected)


def _prepare_gradle(root, cache):
    properties = (root / "android/gradle/wrapper/gradle-wrapper.properties").read_text(encoding="utf-8")
    url = re.search(r"^distributionUrl=(.+)$", properties, re.MULTILINE)[1].replace(r"\:", ":")
    name = Path(urlsplit(url).path).name
    # Gradle Wrapper uses the URL's MD5 as an unsigned, base-36 cache key.
    number = int(hashlib.md5(url.encode("ascii")).hexdigest(), 16)
    key = ""
    while number:
        number, digit = divmod(number, 36)
        key = "0123456789abcdefghijklmnopqrstuvwxyz"[digit] + key
    home = Path(os.environ.get("GRADLE_USER_HOME", Path.home() / ".gradle"))
    directory = home / "wrapper/dists" / name.removesuffix(".zip") / key
    if (directory / (name + ".ok")).is_file() and any(directory.glob("gradle-*/bin/gradle*")):
        return
    _cache_file(directory / name, cache, name, is_zipfile)


def _prepare_media_kit(root, cache, target):
    if target == "macos":
        package = _package_path(root, "media_kit_libs_macos_video") / "macos"
        makefile = (package / "Makefile").read_text(encoding="utf-8")
        version = re.search(r"^MPV_XCFRAMEWORKS_VERSION=(\S+)", makefile, re.MULTILINE)[1]
        expected = re.search(r"^MPV_XCFRAMEWORKS_SHA256SUM=([0-9a-f]{64})", makefile, re.MULTILINE)[1]
        name = f"libmpv-xcframeworks-{version}-macos-universal.tar.gz"
        _cache_file(package / ".cache/xcframeworks" / name, cache, name, lambda file: file_hash(file) == expected)
    else:
        package = _package_path(root, "media_kit_libs_windows_video") / "windows"
        cmake = (package / "CMakeLists.txt").read_text(encoding="utf-8")
        for variable in ("LIBMPV", "ANGLE"):
            name = re.search(r'set\(' + variable + r' "([^"]+)"\)', cmake)[1]
            expected = re.search(r'set\(' + variable + r'_MD5 "([0-9a-f]{32})"\)', cmake)[1]
            _cache_file(root / "build/windows/x64" / name, cache, name, lambda file: file_hash(file, "md5") == expected)


def prepare_native_assets(root, cache, target, *, android_x64=False):
    _prepare_sqlite(root, cache, target, android_x64)
    if target == "android":
        _prepare_gradle(root, cache)
    else:
        _prepare_media_kit(root, cache, target)
