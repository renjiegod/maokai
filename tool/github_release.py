#!/usr/bin/env python3
"""Publish Maokai packages as a GitHub Release and announce it on maokai-server.

Steps, after `release.py build android|macos` on the release commit:

  windows      build and verify the Windows packages on GitHub Actions
  draft        upload every package and SHA256SUMS to a draft release
  publish      once CI passed, make the draft the latest release, then server-push
  server-push  send a published release's version info to maokai-server

Needs an authenticated `gh` and, for server-push, the maokai-server admin token in
MAOKAI_ADMIN_TOKEN or the macOS keychain item "maokai-server-admin".
"""

import argparse
import base64
import json
import os
from pathlib import Path
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import time
from urllib.parse import quote
from zipfile import ZipFile

from release import ASSETS, VERSION, file_hash, package_names, version_parts

REPO = os.environ.get("MAOKAI_GITHUB_REPOSITORY", "renjiegod/maokai")
SERVER = os.environ.get("MAOKAI_SERVER_URL", "https://123.57.160.164/maokai").rstrip("/")
WINDOWS_WORKFLOW = "windows-package.yml"
WINDOWS_ARTIFACT = "maokai-windows-x64"
WINDOWS_FILES = ("Maokai-Windows-x64.zip", "Maokai-Windows-x64-Setup.exe")
KEYCHAIN_SERVICE = "maokai-server-admin"
CHECKSUMS = "SHA256SUMS"
COMMIT = re.compile(r"^[0-9a-f]{40}$")
DIGEST = re.compile(r"^[0-9a-f]{64}$")


def run(*command, capture=True, stdin=None):
    result = subprocess.run(command, check=True, text=True, capture_output=capture, input=stdin)
    return result.stdout.strip() if capture else ""


def gh_api(path):
    return json.loads(run("gh", "api", "-H", "Accept: application/vnd.github+json", path))


def gh_api_or_none(path):
    try:
        return gh_api(path)
    except subprocess.CalledProcessError as error:
        if "HTTP 404" in (error.stderr or ""):
            return None
        raise


def commit_sha(ref):
    return gh_api(f"repos/{REPO}/commits/{quote(ref, safe='')}")["sha"]


def version_at(commit):
    """(version, build) from pubspec.yaml at a commit on GitHub."""
    content = gh_api(f"repos/{REPO}/contents/pubspec.yaml?ref={commit}")
    text = base64.b64decode(content["content"]).decode("utf-8")
    match = re.search(rf"^version:\s*({VERSION})\+([1-9]\d*)\s*$", text, re.MULTILINE)
    if match is None:
        raise ValueError(f"{commit[:7]} 的 pubspec.yaml 没有 X.Y.Z+构建号。")
    return match[1], int(match[2])


# ---- Windows ----


def pe_machine(data):
    if data[:2] != b"MZ":
        raise ValueError("不是 Windows 可执行文件。")
    offset = struct.unpack_from("<I", data, 0x3C)[0]
    if data[offset : offset + 4] != b"PE\0\0":
        raise ValueError("不是 Windows 可执行文件。")
    return struct.unpack_from("<H", data, offset + 4)[0]


def fixed_file_version(version, build):
    """The VS_FIXEDFILEINFO prefix Flutter writes for version+build."""
    major, minor, patch = version_parts(version)
    high = (major << 16) | minor
    return struct.pack("<IIIII", 0xFEEF04BD, 0x10000, high, (patch << 16) | build, high)


def verify_windows(portable, installer, version, build):
    with ZipFile(portable) as archive:
        if archive.testzip() is not None:
            raise ValueError("Windows 便携版 ZIP 已损坏。")
        missing = {"maokai.exe", "flutter_windows.dll", "data/app.so", "vcruntime140.dll"} - set(archive.namelist())
        if missing:
            raise ValueError(f"Windows 便携版缺少文件：{', '.join(sorted(missing))}")
        executable = archive.read("maokai.exe")
    if pe_machine(executable) != 0x8664:
        raise ValueError("maokai.exe 不是 x64 程序。")
    if fixed_file_version(version, build) not in executable:
        raise ValueError(f"maokai.exe 的版本资源不是 {version}+{build}。")
    if pe_machine(installer.read_bytes()) not in (0x14C, 0x8664):
        raise ValueError("Windows 安装程序无效。")


def _windows_runs():
    return json.loads(
        run(
            "gh", "run", "list", "-R", REPO, "--workflow", WINDOWS_WORKFLOW,
            "--event", "workflow_dispatch", "--limit", "20", "--json", "databaseId,displayTitle",
        )
    )


def windows(args):
    commit = commit_sha(args.ref)
    version, build = version_at(commit)
    output = args.output.resolve()
    destination = output / "windows"
    if destination.exists():
        raise ValueError(f"打包目录已存在：{destination}")
    known = {entry["databaseId"] for entry in _windows_runs()}
    run("gh", "workflow", "run", WINDOWS_WORKFLOW, "-R", REPO, "--ref", "main", "-f", f"ref={commit}")
    title = f"Windows packages {commit}"
    run_id = None
    for _ in range(30):
        time.sleep(4)
        run_id = next(
            (entry["databaseId"] for entry in _windows_runs()
             if entry["databaseId"] not in known and entry["displayTitle"] == title),
            None,
        )
        if run_id:
            break
    if run_id is None:
        raise ValueError("没有找到刚启动的 Windows 构建。")
    print(f"Windows 构建 {version}+{build}：https://github.com/{REPO}/actions/runs/{run_id}", flush=True)
    run("gh", "run", "watch", str(run_id), "-R", REPO, "--exit-status", "--interval", "30", capture=False)
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".windows-", dir=output) as temporary:
        received = Path(temporary) / "received"
        run("gh", "run", "download", str(run_id), "-R", REPO, "-n", WINDOWS_ARTIFACT, "-D", str(received))
        stage = Path(temporary) / "windows"
        stage.mkdir()
        for name in WINDOWS_FILES:
            found = list(received.rglob(name))
            if len(found) != 1:
                raise ValueError(f"Windows 构建产物缺少 {name}。")
            shutil.copyfile(found[0], stage / name)
        verify_windows(stage / WINDOWS_FILES[0], stage / WINDOWS_FILES[1], version, build)
        receipt = {"version": version, "build": build, "update_url": "", "commit": commit, "dirty": False,
                   "workflow_run": run_id}
        (stage / "build.json").write_text(json.dumps(receipt) + "\n", encoding="utf-8")
        stage.rename(destination)
    print(destination)


# ---- draft and publish ----


def collect(packages):
    """Checks the per-platform receipts and returns (version, build, commit, package files)."""
    receipts = {}
    for target in ASSETS:
        path = packages / target / "build.json"
        if not path.is_file():
            raise ValueError(f"缺少 {target} 安装包：{path.parent}")
        receipts[target] = json.loads(path.read_text(encoding="utf-8"))
    identities = {(r.get("version"), r.get("build"), r.get("commit")) for r in receipts.values()}
    if len(identities) != 1:
        detail = "；".join(f"{t} {r.get('version')}+{r.get('build')} @ {str(r.get('commit'))[:7]}" for t, r in receipts.items())
        raise ValueError(f"各平台安装包的版本、构建号或源码提交不一致：{detail}")
    version, build, commit = identities.pop()
    if not isinstance(commit, str) or not COMMIT.match(commit):
        raise ValueError("构建回执缺少源码提交，请用当前的 release.py 重新构建。")
    dirty = [target for target, receipt in receipts.items() if receipt.get("dirty") is not False]
    if dirty:
        raise ValueError(f"{', '.join(dirty)} 构建时工作区有未提交的改动，请在干净的发布提交上重新构建。")
    custom = [target for target, receipt in receipts.items() if receipt.get("update_url")]
    if custom:
        raise ValueError(f"{', '.join(custom)} 指定了 --update-url，GitHub Release 的安装包不应指定。")
    files = []
    for target, receipt in receipts.items():
        for name in package_names(target, receipt):
            path = packages / target / name
            if not path.is_file() or path.stat().st_size == 0:
                raise ValueError(f"缺少安装包：{path}")
            files.append(path)
    return version, build, commit, files


def release_view(tag):
    try:
        return json.loads(
            run("gh", "release", "view", tag, "-R", REPO, "--json", "isDraft,targetCommitish,assets,url")
        )
    except subprocess.CalledProcessError as error:
        if "release not found" in (error.stderr or ""):
            return None
        raise


def check_assets(view, expected):
    assets = {asset["name"]: asset for asset in view["assets"]}
    for name, (size, digest) in expected.items():
        asset = assets.get(name)
        if (
            asset is None
            or asset.get("state") != "uploaded"
            or asset.get("size") != size
            or asset.get("digest") != f"sha256:{digest}"
        ):
            raise ValueError(f"GitHub 上的 {name} 与本地文件不一致或未上传完成。")


def draft(args):
    version, build, commit, files = collect(args.packages.resolve())
    tag = f"v{version}"
    if version_at(commit) != (version, build):
        raise ValueError(f"{commit[:7]} 的 pubspec.yaml 不是 {version}+{build}。")
    status = gh_api(f"repos/{REPO}/compare/{commit}...main")["status"]
    if status not in ("identical", "ahead"):
        raise ValueError(f"发布提交 {commit[:7]} 尚未合并到 main。")
    latest = gh_api_or_none(f"repos/{REPO}/releases/latest")
    if latest and version_parts(version) <= version_parts(latest["tag_name"].removeprefix("v")):
        raise ValueError(f"{tag} 不高于当前正式版 {latest['tag_name']}。")
    notes = args.notes.read_text(encoding="utf-8").strip()
    if not notes:
        raise ValueError("发布说明为空。")

    expected = {path.name: (path.stat().st_size, file_hash(path)) for path in files}
    with tempfile.TemporaryDirectory() as temporary:
        checksums = Path(temporary) / CHECKSUMS
        checksums.write_text("".join(f"{digest}  {name}\n" for name, (_, digest) in sorted(expected.items())), encoding="ascii")
        expected[CHECKSUMS] = (checksums.stat().st_size, file_hash(checksums))
        uploads = [str(path) for path in files] + [str(checksums)]
        existing = release_view(tag)
        if existing is None:
            run(
                "gh", "release", "create", tag, "-R", REPO, "--draft", "--target", commit,
                "--title", f"Maokai {tag}", "--notes-file", str(args.notes), *uploads,
            )
        elif existing["isDraft"] and existing["targetCommitish"] == commit:
            run("gh", "release", "edit", tag, "-R", REPO, "--notes-file", str(args.notes))
            run("gh", "release", "upload", tag, "-R", REPO, "--clobber", *uploads)
        else:
            raise ValueError(f"{tag} 已存在且不是指向 {commit[:7]} 的草稿。")
    view = release_view(tag)
    check_assets(view, expected)
    print(f"草稿已就绪：{view['url']}")


def ci_state(commit):
    runs = gh_api(f"repos/{REPO}/commits/{commit}/check-runs?per_page=100")["check_runs"]
    if not runs:
        return "missing", []
    pending = [r["name"] for r in runs if r["status"] != "completed"]
    if pending:
        return "pending", pending
    failed = [r["name"] for r in runs if r["conclusion"] not in ("success", "skipped", "neutral")]
    return ("failed", failed) if failed else ("success", [])


def publish(args):
    tag = args.tag
    view = release_view(tag)
    if view is None or not view["isDraft"]:
        raise ValueError(f"{tag} 不是草稿 Release。")
    commit = view["targetCommitish"]
    if not COMMIT.match(commit):
        commit = commit_sha(commit)
    names = {name for names in ASSETS.values() for name in names} | {CHECKSUMS}
    assets = {asset["name"]: asset for asset in view["assets"]}
    missing = sorted(name for name in names if assets.get(name, {}).get("state") != "uploaded")
    if missing:
        raise ValueError(f"草稿缺少安装包：{', '.join(missing)}")
    deadline = time.monotonic() + args.wait * 60
    while True:
        state, jobs = ci_state(commit)
        if state == "success":
            break
        if state == "failed":
            raise ValueError(f"{commit[:7]} 的 CI 未通过：{', '.join(jobs)}")
        if time.monotonic() >= deadline:
            raise ValueError(f"{commit[:7]} 的 CI 尚未完成（{', '.join(jobs) or '未开始'}），可加 --wait 分钟数等待。")
        print(f"等待 CI：{', '.join(jobs) or '未开始'}", flush=True)
        time.sleep(30)
    run("gh", "release", "edit", tag, "-R", REPO, "--draft=false", "--latest")
    print(f"已发布 {view['url']}", flush=True)
    server_push(tag, allow_older=False)


# ---- maokai-server ----


def server_manifest(release):
    """The schema-2 manifest maokai-server serves, from a GitHub release object."""
    if release.get("draft") or release.get("prerelease"):
        raise ValueError("只能推送已发布的正式版。")
    tag = release["tag_name"]
    version = tag.removeprefix("v")
    version_parts(version)
    assets = []
    for asset in release["assets"]:
        digest = str(asset.get("digest") or "")
        if asset.get("state") != "uploaded" or not digest.startswith("sha256:") or not DIGEST.match(digest[7:]):
            continue
        assets.append({
            "name": asset["name"],
            "size": asset["size"],
            "sha256": digest[7:],
            "url": f"https://github.com/{REPO}/releases/download/{quote(tag, safe='')}/{quote(asset['name'], safe='')}",
        })
    if not assets:
        raise ValueError(f"{tag} 没有带 SHA-256 的安装包。")
    notes = (release.get("body") or "").strip()
    return {
        "schema": 2,
        "version": version,
        "tag": tag,
        "notes": notes.encode("utf-8")[: 12 * 1024].decode("utf-8", "ignore"),
        "publishedAt": release.get("published_at"),
        "assets": assets,
    }


def admin_token():
    token = os.environ.get("MAOKAI_ADMIN_TOKEN", "").strip()
    if not token and sys.platform == "darwin":
        try:
            token = run("security", "find-generic-password", "-s", KEYCHAIN_SERVICE, "-w")
        except subprocess.CalledProcessError:
            token = ""
    if not token:
        raise ValueError(f"缺少 maokai-server 管理口令：设置 MAOKAI_ADMIN_TOKEN，或存入钥匙串 {KEYCHAIN_SERVICE}。")
    return token


def server_latest():
    try:
        return json.loads(run("curl", "-fsS", "--max-time", "30", f"{SERVER}/v1/updates/latest.json"))
    except subprocess.CalledProcessError:
        return None


def server_push(tag, allow_older):
    release = gh_api(f"repos/{REPO}/releases/tags/{quote(tag, safe='')}")
    manifest = server_manifest(release)
    current = server_latest()
    if current and not allow_older and version_parts(manifest["version"]) < version_parts(current["version"]):
        raise ValueError(f"服务器上已是更新的 {current['version']}；回退时加 --allow-older。")
    with tempfile.TemporaryDirectory() as temporary:
        # Keep the token out of the process list.
        config = Path(temporary) / "curl.conf"
        config.touch(mode=0o600)
        config.write_text(f'header = "Authorization: Bearer {admin_token()}"\n', encoding="utf-8")
        body = Path(temporary) / "manifest.json"
        body.write_text(json.dumps(manifest, ensure_ascii=False), encoding="utf-8")
        response = Path(temporary) / "response"
        status = run(
            "curl", "-sS", "--max-time", "60", "-K", str(config), "-X", "PUT",
            "-H", "Content-Type: application/json", "--data-binary", f"@{body}",
            "-o", str(response), "-w", "%{http_code}", f"{SERVER}/v1/admin/release",
        )
        if status != "200":
            raise ValueError(f"maokai-server 拒绝了版本信息（HTTP {status}）：{response.read_text(encoding='utf-8', errors='replace')[:300]}")
    served = server_latest()
    if not served or served.get("version") != manifest["version"] or len(served.get("assets", [])) != len(manifest["assets"]):
        raise ValueError("maokai-server 的 latest.json 未更新。")
    print(f"maokai-server 已提供 {served['version']}（{len(served['assets'])} 个文件）：{SERVER}/v1/updates/latest.json")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(required=True)
    command = commands.add_parser("windows", help="在 GitHub Actions 上构建并核对 Windows 安装包")
    command.add_argument("--ref", required=True, help="发布提交（已推送）")
    command.add_argument("--output", type=Path, required=True, help="与 release.py build 相同的打包目录")
    command.set_defaults(action=windows)
    command = commands.add_parser("draft", help="把三端安装包上传到草稿 Release")
    command.add_argument("--packages", type=Path, required=True)
    command.add_argument("--notes", type=Path, required=True)
    command.set_defaults(action=draft)
    command = commands.add_parser("publish", help="CI 通过后发布草稿，并推送到 maokai-server")
    command.add_argument("tag")
    command.add_argument("--wait", type=int, default=0, metavar="MINUTES", help="等待 CI 完成的分钟数")
    command.set_defaults(action=publish)
    command = commands.add_parser("server-push", help="把已发布版本的信息推送到 maokai-server")
    command.add_argument("tag")
    command.add_argument("--allow-older", action="store_true", help="允许推送比服务器当前更旧的版本（回退）")
    command.set_defaults(action=lambda args: server_push(args.tag, args.allow_older))
    args = parser.parse_args()
    try:
        args.action(args)
    except subprocess.CalledProcessError as error:
        if error.stderr:
            print(error.stderr.strip(), file=sys.stderr)
        print(f"命令失败：{' '.join(map(str, error.cmd[:3]))}（退出码 {error.returncode}）", file=sys.stderr)
        return 1
    except (OSError, ValueError, KeyError) as error:
        print(f"发布失败：{error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
