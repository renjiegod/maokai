#!/usr/bin/env python3
"""Build Maokai packages and publish them to a static HTTP directory."""

import argparse
from contextlib import contextmanager
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
from urllib.parse import urlsplit
from zipfile import ZIP_DEFLATED, ZipFile

from build_transcoder import SOURCE_ASSET, build as build_transcoder, source_bundle
from release_native import file_hash, prepare_native_assets


ROOT = Path(__file__).resolve().parents[1]
VERSION = r"(?:0|[1-9]\d{0,8})(?:\.(?:0|[1-9]\d{0,8})){2}"
APK_ABI_CODES = {"arm64-v8a": 2, "armeabi-v7a": 1, "x86_64": 4}
ASSETS = {
    "android": tuple(
        f"app-{abi}-{flavor}-release.apk"
        for flavor in ("mobile", "tv")
        for abi in ("arm64-v8a", "armeabi-v7a")
    ),
    "macos": ("Maokai-macOS-arm64.dmg", "Maokai-macOS-arm64.pkg"),
    "windows": ("Maokai-Windows-x64.zip", "Maokai-Windows-x64-Setup.exe"),
}
ANDROID_X64_ASSETS = tuple(f"app-x86_64-{flavor}-release.apk" for flavor in ("mobile", "tv"))
MAX_PACKAGE_SIZE = 1024 * 1024 * 1024
# Installed APKs only accept updates signed with the same certificate.
ANDROID_CERTIFICATE = "android/release-certificate.sha256"
# Every place that carries the app version, besides pubspec.yaml.
VERSION_DEFAULTS = (
    ("lib/diagnostics.dart", r"('APP_VERSION',\s*defaultValue:\s*')([^']+)(')"),
    ("lib/emby/api.dart", r"('APP_VERSION',\s*defaultValue:\s*')([^']+)(')"),
    ("windows/packaging/Maokai.iss", r'(#define AppVersion ")([^"]+)(")'),
)
PUBSPEC_VERSION = rf"^(version:\s*)({VERSION})\+([1-9]\d*)([ \t]*)$"
MACOS_APP_ID = "io.github.renjiegod.maokai"
LSREGISTER = (
    "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
)


def run(*command, cwd=ROOT, capture=False, env=None):
    result = subprocess.run(command, cwd=cwd, env=env, check=True, text=True, capture_output=capture)
    return result.stdout.strip() if capture else None


def version_parts(version):
    if not isinstance(version, str) or not re.fullmatch(VERSION, version):
        raise ValueError("正式版版本号需要采用 X.Y.Z。")
    return tuple(int(number) for number in version.split("."))


def read_version(root=ROOT):
    """Returns (version, build) from pubspec.yaml after checking the other copies agree."""
    pubspec = (root / "pubspec.yaml").read_text(encoding="utf-8")
    match = re.search(PUBSPEC_VERSION, pubspec, re.MULTILINE)
    if match is None:
        raise ValueError("请在 pubspec.yaml 配置 X.Y.Z+构建号。")
    version = match[2]
    stale = []
    for name, pattern in VERSION_DEFAULTS:
        found = re.findall(pattern, (root / name).read_text(encoding="utf-8"))
        if not found or any(value != version for _, value, _ in found):
            stale.append(name)
    if stale:
        raise ValueError(f"版本号与 pubspec.yaml 的 {version} 不一致：{', '.join(stale)}。请用 release.py bump 修改版本。")
    return version, int(match[3])


def bump_version(root, version):
    """Sets the version everywhere and increments the build number."""
    current, number = read_version(root)
    if version_parts(version) <= version_parts(current):
        raise ValueError(f"新版本号必须高于当前的 {current}。")
    pubspec = root / "pubspec.yaml"
    text = pubspec.read_text(encoding="utf-8")
    text = re.sub(PUBSPEC_VERSION, lambda m: f"{m[1]}{version}+{number + 1}{m[4]}", text, count=1, flags=re.MULTILINE)
    pubspec.write_text(text, encoding="utf-8")
    for name, pattern in VERSION_DEFAULTS:
        path = root / name
        path.write_text(
            re.sub(pattern, lambda m: f"{m[1]}{version}{m[3]}", path.read_text(encoding="utf-8")),
            encoding="utf-8",
        )
    read_version(root)
    return version, number + 1


def source_state(root=ROOT):
    """The commit being built and whether the work tree has changes."""
    try:
        commit = run("git", "rev-parse", "HEAD", cwd=root, capture=True)
        dirty = bool(run("git", "status", "--porcelain", "--untracked-files=no", cwd=root, capture=True))
    except (OSError, subprocess.CalledProcessError):
        return {"commit": None, "dirty": True}
    return {"commit": commit, "dirty": dirty}


def check_update_url(value):
    if not value:
        return
    uri = urlsplit(value)
    loopback = uri.hostname in {"localhost", "127.0.0.1", "::1"}
    if (
        not uri.hostname
        or uri.username is not None
        or not uri.path.endswith("/latest.json")
        or not re.fullmatch(r"[A-Za-z0-9._~:/%+\[\]@-]+", value)
        or not 1 <= (uri.port if uri.port is not None else 443) <= 65535
        or not (uri.scheme == "https" or (uri.scheme == "http" and loopback))
    ):
        raise ValueError("更新地址需要指向 HTTPS 的 latest.json，本机回环测试可使用 HTTP。")


def package_names(target, receipt):
    names = ASSETS[target]
    if target == "android" and receipt.get("android_x64"):
        return names + ANDROID_X64_ASSETS
    return names


def build_android(flutter, update_flag, stage, receipt, reuse):
    if not reuse:
        run(flutter, "analyze", "--no-pub")
        run(flutter, "test", "--no-pub")
        environment = {**os.environ, "MAOKAI_RELEASE_OFFLINE": "1"}
        target_platforms = "android-arm,android-arm64"
        if receipt.get("android_x64"):
            target_platforms += ",android-x64"
        for flavor in ("mobile", "tv"):
            run(
                flutter, "build", "apk", "--release", "--no-pub", "--flavor", flavor,
                "--split-per-abi", "--target-platform", target_platforms, update_flag,
                env=environment,
            )
        wrapper = "gradlew.bat" if sys.platform == "win32" else "gradlew"
        android = ROOT / "android"
        run(android / wrapper, "--offline", ":app:testMobileDebugUnitTest", ":app:testTvDebugUnitTest", cwd=android)

    properties = (ROOT / "android/local.properties").read_text(encoding="utf-8")
    sdk = re.search(r"^sdk.dir=(.+)$", properties, re.MULTILINE)
    if sdk is None:
        raise ValueError("找不到 Android SDK。")
    sdk_path = Path(sdk[1].replace(r"\:", ":").replace("\\\\", "\\"))
    tools = max(
        (path for path in (sdk_path / "build-tools").iterdir() if re.fullmatch(VERSION, path.name)),
        key=lambda path: version_parts(path.name),
    )
    aapt = tools / ("aapt2.exe" if sys.platform == "win32" else "aapt2")
    signer = tools / ("apksigner.bat" if sys.platform == "win32" else "apksigner")
    certificates = set()
    for name in package_names("android", receipt):
        apk = ROOT / "build/app/outputs/flutter-apk" / name
        abi, flavor = re.fullmatch(r"app-(.+)-(mobile|tv)-release\.apk", name).groups()
        package = "io.github.renjiegod.maokai" + (".tv" if flavor == "tv" else "")
        badging = run(aapt, "dump", "badging", apk, capture=True)
        code = APK_ABI_CODES[abi] * 1000 + receipt["build"]
        if (
            f"package: name='{package}' " not in badging
            or f"versionName='{receipt['version']}'" not in badging
            or f"versionCode='{code}'" not in badging
        ):
            raise ValueError(f"APK 的应用标识、版本或构建号不匹配：{name}")
        with ZipFile(apk) as archive:
            if f"lib/{abi}/libapp.so" not in archive.namelist():
                raise ValueError(f"APK 缺少指定架构的应用文件：{name}")
            if f"lib/{abi}/libmaokai_transcoder.so" not in archive.namelist():
                raise ValueError(f"APK 缺少指定架构的本机转码器：{name}")
            if f"lib/{abi}/libffmpegJNI.so" not in archive.namelist():
                raise ValueError(f"APK 缺少指定架构的 FFmpeg 音频解码器：{name}")
        signing = run(signer, "verify", "--print-certs", apk, capture=True)
        certificate = re.findall(r"certificate SHA-256 digest: ([a-fA-F0-9]{64})", signing)
        if not certificate:
            raise ValueError(f"APK 签名校验失败：{name}")
        certificates.add(frozenset(digest.lower() for digest in certificate))
        shutil.copyfile(apk, stage / name)
    if len(certificates) != 1:
        raise ValueError("Android 手机和电视安装包须使用同一构建签名。")
    pinned = {
        line.strip().lower()
        for line in (ROOT / ANDROID_CERTIFICATE).read_text(encoding="ascii").splitlines()
        if line.strip() and not line.startswith("#")
    }
    if not certificates.pop() & pinned and os.environ.get("MAOKAI_ANDROID_NEW_CERTIFICATE") != "1":
        raise ValueError(
            f"APK 签名证书与 {ANDROID_CERTIFICATE} 不符，已安装的用户将无法覆盖更新。"
            "请使用原签名密钥构建；确需换证书时设置 MAOKAI_ANDROID_NEW_CERTIFICATE=1。"
        )


def _check_macos_app_permissions(app):
    """Check access for group and other users after the PKG gives root ownership."""
    paths = [app]
    while paths:
        path = paths.pop()
        mode = path.lstat().st_mode
        if stat.S_ISLNK(mode):
            continue  # The framework's real entries are checked separately.
        directory = stat.S_ISDIR(mode)
        required = (stat.S_IXGRP | stat.S_IXOTH) if directory else (stat.S_IRGRP | stat.S_IROTH)
        if (mode & required) != required:
            access = "可进入" if directory else "可读"
            relative = path.relative_to(app.parent)
            raise ValueError(f"macOS 应用内路径必须对其他用户{access}：{relative}（权限 {stat.S_IMODE(mode):04o}）")
        if directory:
            paths.extend(path.iterdir())


def build_macos(flutter, update_flag, stage, receipt, reuse):
    if not reuse:
        run(flutter, "build", "macos", "--release", "--no-pub", update_flag)
    app = ROOT / "build/macos/Build/Products/Release/maokai.app"
    _check_macos_app_permissions(app)
    if not os.access(app / "Contents/Helpers/ffmpeg", os.X_OK):
        raise ValueError("macOS 应用缺少本机转码器。")
    with (app / "Contents/Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    if info["CFBundleShortVersionString"] != receipt["version"] or str(info["CFBundleVersion"]) != str(receipt["build"]):
        raise ValueError("macOS 应用的版本或构建号不匹配。")
    run("codesign", "--verify", "--deep", "--strict", app)
    for binary in (app / "Contents").rglob("*"):
        if not binary.is_file() or binary.is_symlink():
            continue
        if "Mach-O" in run("file", "-b", binary, capture=True) and run("lipo", "-archs", binary, capture=True) != "arm64":
            raise ValueError(f"macOS 安装包需要 arm64 文件：{binary.name}")
    with tempfile.TemporaryDirectory(prefix="dmg-", dir=stage) as folder:
        package = Path(folder)
        run("ditto", app, package / "maokai.app")
        (package / "Applications").symlink_to("/Applications")
        run("hdiutil", "create", "-volname", "Maokai", "-format", "UDZO", "-srcfolder", package, stage / ASSETS["macos"][0])
    run("bash", ROOT / "macos/packaging/build-update-package.sh", app, stage / ASSETS["macos"][1])
    source_bundle(stage)


def build_windows(flutter, update_flag, stage, receipt, reuse):
    program_files = Path(os.environ["ProgramFiles(x86)"])
    inno = Path(os.environ.get("MAOKAI_INNO_SETUP", program_files / "Inno Setup 6/ISCC.exe"))
    if not inno.is_file():
        raise ValueError("找不到 Inno Setup 6。可用 MAOKAI_INNO_SETUP 指定 ISCC.exe。")
    if not reuse:
        run(flutter, "build", "windows", "--release", "--no-pub", update_flag)
    release = ROOT / "build/windows/x64/runner/Release"
    if not (release / "maokai.exe").is_file() or not (release / "data/app.so").is_file():
        raise ValueError("Windows x64 构建缺少应用文件。")
    vswhere = program_files / "Microsoft Visual Studio/Installer/vswhere.exe"
    visual_studio = run(
        vswhere, "-latest", "-products", "*", "-requires",
        "Microsoft.VisualStudio.Component.VC.Tools.x86.x64", "-property", "installationPath", capture=True,
    )
    if not visual_studio:
        raise ValueError("找不到 Visual Studio x64 C++ 工具链。")
    redist = max(
        (directory for directory in (Path(visual_studio) / "VC/Redist/MSVC").glob("*/x64/Microsoft.VC*.CRT") if directory.is_dir()),
        key=lambda directory: tuple(int(part) for part in directory.parent.parent.name.split(".")),
        default=None,
    )
    if redist is None:
        raise ValueError("找不到 Visual C++ x64 运行库。")
    for dll in redist.glob("*.dll"):
        shutil.copyfile(dll, release / dll.name)
    with ZipFile(stage / ASSETS["windows"][0], "w", ZIP_DEFLATED) as portable:
        for filename in sorted(release.rglob("*")):
            if filename.is_file():
                portable.write(filename, filename.relative_to(release))
    run(inno, f"/DAppVersion={receipt['version']}", f"/O{stage}", ROOT / "windows/packaging/Maokai.iss")


def _running_apps():
    """Maps the pid of every running Maokai to its executable."""
    found = {}
    for line in run("ps", "-axo", "pid=,comm=", capture=True).splitlines():
        pid, _, command = line.strip().partition(" ")
        if command.strip().endswith(".app/Contents/MacOS/maokai"):
            found[int(pid)] = command.strip()
    return found


def _alive(pid):
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        pass
    return True


def _stop(pid):
    for number, seconds in ((signal.SIGTERM, 10), (signal.SIGKILL, 5)):
        try:
            os.kill(pid, number)
        except ProcessLookupError:
            return
        deadline = time.monotonic() + seconds
        while _alive(pid) and time.monotonic() < deadline:
            time.sleep(0.2)
    if _alive(pid):
        raise ValueError(f"无法结束启动检查的 Maokai 进程 {pid}。")


def _discard(folder, app):
    try:
        if app.exists():
            try:
                run(LSREGISTER, "-u", app, capture=True)
            except subprocess.CalledProcessError:
                pass  # Never registered: the check stopped before opening it.
    finally:
        shutil.rmtree(folder, ignore_errors=True)


def check_macos(args):
    """Starts the app in a DMG from a temporary copy, then unregisters and deletes the copy."""
    if platform.system() != "Darwin":
        raise ValueError("macOS 启动检查需要在 Mac 上运行。")
    if args.seconds < 1:
        raise ValueError("--seconds 至少为 1。")
    expected = args.expect or "%s+%d" % read_version()
    if not re.fullmatch(rf"{VERSION}\+[1-9]\d*", expected):
        raise ValueError("--expect 需要采用 X.Y.Z+构建号。")
    # The check shares the app's data container with the user's copy.
    if running := _running_apps():
        raise ValueError(f"请先退出正在运行的 Maokai：{'、'.join(sorted(set(running.values())))}")
    dmg = args.dmg.resolve()
    # Spotlight skips folders whose names end in .noindex, so the copy is never listed as
    # another app. Nothing goes into /Applications or ~/Applications.
    folder = Path(tempfile.mkdtemp(prefix="maokai-check-", suffix=".noindex")).resolve()
    volume = folder / "volume"
    app = folder / "maokai.app"
    executable = app / "Contents/MacOS/maokai"
    pid = None
    try:
        volume.mkdir()
        run("hdiutil", "attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", volume, dmg, capture=True)
        try:
            mounted_app = volume / "maokai.app"
            if not mounted_app.is_dir():
                raise ValueError("DMG 中没有 maokai.app。")
            _check_macos_app_permissions(mounted_app)
            # Without quarantine Gatekeeper does not translocate the copy before starting it.
            run("ditto", "--noqtn", mounted_app, app)
        finally:
            run("hdiutil", "detach", volume, "-force", capture=True)
        with (app / "Contents/Info.plist").open("rb") as stream:
            info = plistlib.load(stream)
        found = f"{info.get('CFBundleShortVersionString')}+{info.get('CFBundleVersion')}"
        if info.get("CFBundleIdentifier") != MACOS_APP_ID or found != expected:
            raise ValueError(f"DMG 中的应用是 {info.get('CFBundleIdentifier')} {found}，应为 {MACOS_APP_ID} {expected}。")
        run("codesign", "--verify", "--deep", "--strict", app)
        run("open", "-n", "-g", app)
        deadline = time.monotonic() + 30
        while pid is None:
            pid = next(
                (number for number, command in _running_apps().items() if Path(command).resolve() == executable),
                None,
            )
            if pid is None:
                if time.monotonic() > deadline:
                    raise ValueError("Maokai 没有在 30 秒内启动。")
                time.sleep(0.5)
        time.sleep(args.seconds)
        if not _alive(pid):
            raise ValueError(f"Maokai {expected} 启动后不到 {args.seconds} 秒就退出了。")
    finally:
        try:
            if pid is not None:
                _stop(pid)
        finally:
            _discard(folder, app)
    if folder.exists():
        raise ValueError(f"临时副本没有删除：{folder}")
    print(f"macOS 启动检查通过：{expected} 运行了 {args.seconds} 秒，临时副本已注销并删除。")


def build(args):
    target = args.platform
    host = platform.system()
    if args.android_x64 and target != "android":
        raise ValueError("--android-x64 仅适用于 Android 构建。")
    if target == "macos" and (host != "Darwin" or platform.machine() != "arm64"):
        raise ValueError("macOS arm64 包需要在 Apple Silicon Mac 上构建。")
    if target == "windows" and (host != "Windows" or platform.machine().lower() not in {"amd64", "x86_64"}):
        raise ValueError("Windows 包需要在安装了 Visual Studio 和 Inno Setup 的 x64 Windows 上构建。")
    if target == "android":
        signing = [
            os.environ.get(f"MAOKAI_ANDROID_{name}")
            for name in ("KEYSTORE", "STORE_PASSWORD", "KEY_ALIAS", "KEY_PASSWORD")
        ]
        if any(signing) and not all(signing):
            raise ValueError("请完整配置 Android 分发签名的四个环境变量。")
    check_update_url(args.update_url)
    version, number = read_version()
    receipt = {"version": version, "build": number, "update_url": args.update_url, **source_state()}
    if args.android_x64:
        receipt["android_x64"] = True
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    destination = output / target
    if destination.exists():
        raise ValueError(f"打包目录已存在：{destination}。请为本次构建使用新目录。")

    flutter = shutil.which("flutter")
    if not args.reuse_build:
        if not flutter:
            raise ValueError("请先将已安装的 Flutter SDK 加入 PATH。")
        run(flutter, "pub", "get", "--enforce-lockfile", "--offline")
        prepare_native_assets(ROOT, args.native_cache, target, android_x64=args.android_x64)
        if target != "windows":
            build_transcoder(target, android_x64=args.android_x64)

    update_flag = f"--dart-define=MAOKAI_UPDATE_URL={args.update_url}"
    builder = {"android": build_android, "macos": build_macos, "windows": build_windows}[target]
    with tempfile.TemporaryDirectory(prefix=f".{target}-", dir=output) as directory:
        stage = Path(directory) / target
        stage.mkdir()
        builder(flutter, update_flag, stage, receipt, args.reuse_build)
        for name in package_names(target, receipt):
            _package_size(stage / name)
        if target == "macos":
            _package_size(stage / SOURCE_ASSET)
            receipt["transcoder_source"] = SOURCE_ASSET
        (stage / "build.json").write_text(json.dumps(receipt) + "\n", encoding="utf-8")
        stage.rename(destination)
    print(destination)


def _package_size(path):
    if not path.is_file() or not 0 < (size := path.stat().st_size) <= MAX_PACKAGE_SIZE:
        raise ValueError(f"缺少有效的安装包：{path}")
    return size


@contextmanager
def _publish_lock(root):
    with (root / ".publish.lock").open("a+b") as lock:
        if sys.platform == "win32":
            import msvcrt

            if lock.tell() == 0:
                lock.write(b"\0")
                lock.flush()
            lock.seek(0)
            msvcrt.locking(lock.fileno(), msvcrt.LK_LOCK, 1)
        else:
            import fcntl

            fcntl.flock(lock, fcntl.LOCK_EX)
        yield lock.fileno()


def publish(args):
    packages = args.packages.resolve()
    receipts = {
        target: json.loads((packages / target / "build.json").read_text(encoding="utf-8"))
        for target in ASSETS
    }
    identities = {(receipt["version"], receipt["build"], receipt["update_url"]) for receipt in receipts.values()}
    if len(identities) != 1:
        raise ValueError("各平台的版本号、构建号和更新地址必须一致。")
    version, number, update_url = identities.pop()
    parts = version_parts(version)
    if type(number) is not int or number < 1:
        raise ValueError("构建号必须为正整数。")
    check_update_url(update_url)
    sources = [
        packages / target / name
        for target, receipt in receipts.items()
        for name in package_names(target, receipt)
    ]
    for source in sources:
        _package_size(source)
    notes = args.notes.read_text(encoding="utf-8") if args.notes else ""
    root = args.root.resolve()
    releases = root / "releases"
    releases.mkdir(parents=True, exist_ok=True)
    destination = releases / f"{version}+{number}"
    latest = root / "latest.json"

    with _publish_lock(root), tempfile.TemporaryDirectory(prefix=".publish-", dir=root) as temporary:
        stage = Path(temporary) / "release"
        stage.mkdir(mode=0o755)
        assets = []
        for source in sources:
            package = stage / source.name
            shutil.copyfile(source, package)
            package.chmod(0o644)
            assets.append({"name": package.name, "size": _package_size(package), "sha256": file_hash(package)})
        manifest = {"schema": 1, "version": version, "build": number, "notes": notes, "assets": assets}
        encoded = json.dumps(manifest, ensure_ascii=False, indent=2) + "\n"
        if len(encoded.encode("utf-8")) > 512 * 1024:
            raise ValueError("更新清单超出 512 KiB，请缩短发布说明。")

        if latest.exists():
            previous = json.loads(latest.read_text(encoding="utf-8"))
            if previous != manifest and (
                parts <= version_parts(previous["version"]) or number <= previous["build"]
            ):
                raise ValueError("新发布的版本和构建号必须同时高于当前版本。")

        if destination.exists():
            archived = json.loads((destination / "release.json").read_text(encoding="utf-8"))
            if archived != manifest or any(
                _package_size(destination / asset["name"]) != asset["size"]
                or file_hash(destination / asset["name"]) != asset["sha256"]
                for asset in assets
            ):
                raise ValueError("该版本目录已有不同的文件。请使用新版本号发布。")
        else:
            (stage / "release.json").write_text(encoded, encoding="utf-8")
            checksums = "".join(f"{asset['sha256']}  {asset['name']}\n" for asset in assets)
            (stage / "SHA256SUMS").write_bytes(checksums.encode("ascii"))
            for name in ("release.json", "SHA256SUMS"):
                (stage / name).chmod(0o644)
            stage.chmod(0o755)
            stage.rename(destination)

        staged_manifest = Path(temporary) / "latest.json"
        shutil.copyfile(destination / "release.json", staged_manifest)
        staged_manifest.chmod(0o644)
        staged_manifest.replace(latest)
    print(latest)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(required=True)
    build_command = commands.add_parser("build", help="在当前构建机生成该平台的安装包")
    build_command.add_argument("platform", choices=ASSETS)
    build_command.add_argument("--output", type=Path, required=True)
    build_command.add_argument("--update-url", default=os.environ.get("MAOKAI_UPDATE_URL", ""))
    build_command.add_argument(
        "--native-cache",
        type=Path,
        default=os.environ.get("MAOKAI_NATIVE_CACHE") or None,
        help="本地原生依赖文件目录，默认取 MAOKAI_NATIVE_CACHE",
    )
    build_command.add_argument("--android-x64", action="store_true", help="额外构建 x64 APK")
    build_command.add_argument("--reuse-build", action="store_true", help="打包已使用该更新地址构建的应用")
    build_command.set_defaults(action=build)
    publish_command = commands.add_parser("publish", help="汇总三端安装包并更新静态目录的 latest.json")
    publish_command.add_argument("--packages", type=Path, required=True)
    publish_command.add_argument("--root", type=Path, required=True)
    publish_command.add_argument("--notes", type=Path)
    publish_command.set_defaults(action=publish)
    check_command = commands.add_parser(
        "check-macos", help="在不被 Spotlight 收录的临时目录启动 DMG 中的应用，结束后注销并删除这份副本"
    )
    check_command.add_argument("--dmg", type=Path, required=True)
    check_command.add_argument("--expect", help="应用的 X.Y.Z+构建号，默认取 pubspec.yaml")
    check_command.add_argument("--seconds", type=int, default=8, help="启动后保持运行的秒数，默认 8")
    check_command.set_defaults(action=check_macos, failure="启动检查失败")
    bump_command = commands.add_parser("bump", help="修改所有位置的版本号，并把构建号加一")
    bump_command.add_argument("version")
    bump_command.set_defaults(action=lambda args: print("%s+%d" % bump_version(ROOT, args.version)))
    args = parser.parse_args()
    try:
        args.action(args)
    except subprocess.CalledProcessError as error:
        if error.stderr:
            print(error.stderr, file=sys.stderr)
        print(f"打包命令失败：{Path(error.cmd[0]).name}（退出码 {error.returncode}）", file=sys.stderr)
        return 1
    except (OSError, ValueError, KeyError, IndexError) as error:
        print(f"{getattr(args, 'failure', '发布失败')}：{error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
