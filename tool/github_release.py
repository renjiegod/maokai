#!/usr/bin/env python3
"""Publish Maokai packages as a GitHub Release and announce it on maokai-server.

After pushing the release commit to main:

  ship         build all packages, check macOS, upload, wait for CI and publish
  windows      fetch and verify the Windows packages from GitHub Actions
  draft        upload every package and SHA256SUMS to a draft release
  publish      once CI passed, make the draft the latest release, then server-push
  server-push  send a published release's version info to maokai-server

Needs an authenticated `gh` and, for server-push, the maokai-server admin token in
MAOKAI_ADMIN_TOKEN or the macOS keychain item "maokai-server-admin".
"""

import argparse
import base64
from concurrent.futures import ThreadPoolExecutor, as_completed
import json
import os
from pathlib import Path
import platform
import re
import shutil
import struct
import subprocess
import sys
import tempfile
import time
from urllib.parse import quote
from zipfile import BadZipFile, ZipFile

from build_transcoder import SOURCE_ASSET
from release import ASSETS, ROOT, VERSION, _publish_lock, file_hash, package_names, version_parts
import workspace

REPO = os.environ.get("MAOKAI_GITHUB_REPOSITORY", "renjiegod/maokai")
SERVER = os.environ.get("MAOKAI_SERVER_URL", "https://123.57.160.164/maokai").rstrip("/")
WINDOWS_WORKFLOW = "windows-package.yml"
WINDOWS_ARTIFACT = "maokai-windows-x64"
WINDOWS_FILES = ("Maokai-Windows-x64.zip", "Maokai-Windows-x64-Setup.exe")
BUILD_WORKFLOW = "build.yml"
POLL_SECONDS = 6
KEYCHAIN_SERVICE = "maokai-server-admin"
CHECKSUMS = "SHA256SUMS"
COMMIT = re.compile(r"^[0-9a-f]{40}$")
DIGEST = re.compile(r"^[0-9a-f]{64}$")


def run(*command, stdin=None, cwd=None, timeout=None):
    result = subprocess.run(
        command, check=True, text=True, capture_output=True, input=stdin, cwd=cwd, timeout=timeout,
    )
    return result.stdout.strip()


def gh_api(path):
    for attempt in range(3):
        try:
            return json.loads(run("gh", "api", path, timeout=30))
        except subprocess.TimeoutExpired:
            if attempt == 2:
                raise
        except subprocess.CalledProcessError as error:
            retryable = re.search(
                r"timeout|timed out|connection reset|unexpected EOF|HTTP (?:429|50[0234])",
                error.stderr or "", re.IGNORECASE,
            )
            if attempt == 2 or not retryable:
                raise
        time.sleep(2 ** attempt)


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


def main_ci_run(commit):
    runs = gh_api(
        f"repos/{REPO}/actions/workflows/{BUILD_WORKFLOW}/runs"
        f"?branch=main&event=push&head_sha={commit}&per_page=1"
    )["workflow_runs"]
    return runs[0] if runs else None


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


def run_artifact(run_id):
    artifacts = gh_api(f"repos/{REPO}/actions/runs/{run_id}/artifacts?name={WINDOWS_ARTIFACT}")["artifacts"]
    return next((artifact for artifact in artifacts if not artifact["expired"]), None)


def wait_for_windows(workflow, wait, *, standalone=False):
    run_id = workflow["id"]
    url = workflow["html_url"]
    deadline = time.monotonic() + wait * 60
    print(f"Windows 等待安装包：{url}", flush=True)
    while True:
        completed = workflow["status"] == "completed"
        if completed and workflow["conclusion"] != "success":
            raise ValueError(f"构建未通过（{workflow['conclusion']}）：{url}")
        if not standalone or completed:
            artifact = run_artifact(run_id)
            if artifact is not None or completed:
                return artifact
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise ValueError(f"Windows 安装包尚未就绪：{url}")
        time.sleep(min(POLL_SECONDS, remaining))
        workflow = gh_api(f"repos/{REPO}/actions/runs/{run_id}")


def windows_source(commit, wait):
    ci = main_ci_run(commit)
    if ci is not None:
        artifact = wait_for_windows(ci, wait)
        if artifact is not None:
            return ci["id"], artifact

    # Reuse an earlier dispatch for this exact source after an interrupted download.
    endpoint = f"repos/{REPO}/actions/workflows/{WINDOWS_WORKFLOW}"
    runs = gh_api(f"{endpoint}/runs?event=workflow_dispatch&branch=main&per_page=30")["workflow_runs"]
    previous = next((entry for entry in runs if entry["display_title"] == f"Windows packages {commit}"), None)
    if previous is not None:
        artifact = wait_for_windows(previous, wait, standalone=True)
        if artifact is not None:
            return previous["id"], artifact

    print("Windows 提交独立打包任务。", flush=True)
    dispatch = json.loads(run(
        "gh", "api", "--method", "POST", "-H", "X-GitHub-Api-Version: 2026-03-10",
        f"{endpoint}/dispatches", "--input", "-", timeout=30,
        stdin=json.dumps({"ref": "main", "inputs": {"ref": commit}, "return_run_details": True}),
    ))
    run_id = dispatch["workflow_run_id"]
    workflow = gh_api(f"repos/{REPO}/actions/runs/{run_id}")
    artifact = wait_for_windows(workflow, wait, standalone=True)
    if artifact is None:
        raise ValueError(f"Windows 构建缺少 {WINDOWS_ARTIFACT}：{workflow['html_url']}")
    return run_id, artifact


def download_windows_archive(artifact, archive):
    digest = str(artifact.get("digest") or "")
    size = artifact["size_in_bytes"]
    if not digest.startswith("sha256:") or not DIGEST.fullmatch(digest[7:]) or size <= 0:
        raise ValueError("Windows 构建产物缺少有效的大小或 SHA-256。")
    print(f"Windows 下载并校验 {size / (1024 ** 2):.1f} MiB。", flush=True)
    token = run("gh", "auth", "token", "--hostname", "github.com", timeout=15)
    url = f"https://api.github.com/repos/{REPO}/actions/artifacts/{artifact['id']}/zip"

    def download(path, length, *options):
        run(
            "curl", "-fLsS", "--proto", "=https", "--proto-redir", "=https",
            "--connect-timeout", "15", "--max-time", "120", "--speed-time", "20",
            "--speed-limit", "32768", "--retry", "2", "--retry-all-errors", "--retry-max-time", "180",
            "--max-filesize", str(length), "--config", "-", *options, "--output", str(path), url,
            stdin=f'header = "Authorization: Bearer {token}"\n',
        )
        if path.stat().st_size != length:
            raise ValueError("Windows 构建产物下载不完整。")

    chunk_size = 8 * 1024 ** 2
    if size <= chunk_size:
        download(archive, size)
    else:
        # Small range requests can retry independently on a slow artifact CDN connection.
        def download_chunk(start):
            end = min(start + chunk_size, size)
            path = archive.with_suffix(f".{start}.part")
            download(path, end - start, "--range", f"{start}-{end - 1}")
            return path

        try:
            with ThreadPoolExecutor(max_workers=6) as executor:
                with archive.open("wb") as result:
                    for chunk in executor.map(download_chunk, range(0, size, chunk_size)):
                        with chunk.open("rb") as received:
                            shutil.copyfileobj(received, result)
                        chunk.unlink()
        except subprocess.CalledProcessError as error:
            if error.returncode != 63:  # A CDN that ignores Range exceeds a chunk's size limit.
                raise
            download(archive, size, "--max-time", "600")
    if archive.stat().st_size != size or file_hash(archive) != digest[7:]:
        raise ValueError("Windows 构建产物与 GitHub 记录的大小或 SHA-256 不一致。")


def stage_windows(commit, version, build, output, wait):
    destination = output / "windows"
    if destination.exists():
        raise ValueError(f"打包目录已存在：{destination}")
    run_id, artifact = windows_source(commit, wait)
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".windows-", dir=output) as temporary:
        archive = Path(temporary) / "artifact.zip"
        download_windows_archive(artifact, archive)
        stage = Path(temporary) / "windows"
        stage.mkdir()
        with ZipFile(archive) as received:
            for name in WINDOWS_FILES:
                if received.namelist().count(name) != 1:
                    raise ValueError(f"Windows 构建产物缺少唯一的 {name}。")
                with received.open(name) as source, (stage / name).open("wb") as package:
                    shutil.copyfileobj(source, package)
        verify_windows(stage / WINDOWS_FILES[0], stage / WINDOWS_FILES[1], version, build)
        receipt = {"version": version, "build": build, "update_url": "", "commit": commit, "dirty": False,
                   "workflow_run": run_id}
        (stage / "build.json").write_text(json.dumps(receipt) + "\n", encoding="utf-8")
        stage.rename(destination)
    print(f"Windows 校验通过：{destination}", flush=True)


def windows(args):
    commit = commit_sha(args.ref)
    version, build = version_at(commit)
    stage_windows(commit, version, build, args.output.resolve(), args.wait)


# ---- draft and publish ----


def platform_receipt(packages, target):
    path = packages / target / "build.json"
    if not path.is_file():
        raise ValueError(f"缺少 {target} 安装包：{path.parent}")
    return json.loads(path.read_text(encoding="utf-8"))


def platform_files(packages, target, receipt):
    files = []
    names = package_names(target, receipt)
    if target == "macos" and receipt.get("transcoder_source") == SOURCE_ASSET:
        names += (SOURCE_ASSET,)
    for name in names:
        path = packages / target / name
        if not path.is_file() or path.stat().st_size == 0:
            raise ValueError(f"缺少安装包：{path}")
        files.append(path)
    return files


def collect(packages):
    """Checks the per-platform receipts and returns (version, build, commit, package files)."""
    receipts = {target: platform_receipt(packages, target) for target in ASSETS}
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
    files = [path for target, receipt in receipts.items() for path in platform_files(packages, target, receipt)]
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


def mismatched_assets(view, expected):
    assets = {asset["name"]: asset for asset in view["assets"]}
    mismatches = []
    for name, (size, digest) in expected.items():
        asset = assets.get(name, {})
        if (
            asset.get("state") != "uploaded"
            or asset.get("size") != size
            or asset.get("digest") != f"sha256:{digest}"
        ):
            mismatches.append(name)
    return mismatches


def require_main(commit):
    status = gh_api(f"repos/{REPO}/compare/{commit}...main")["status"]
    if status not in ("identical", "ahead"):
        raise ValueError(f"发布提交 {commit[:7]} 尚未合并到 main。")


def require_new_version(tag, *, already_published=False):
    latest = gh_api_or_none(f"repos/{REPO}/releases/latest")
    if latest and not (already_published and latest["tag_name"] == tag) and (
        version_parts(tag.removeprefix("v")) <= version_parts(latest["tag_name"].removeprefix("v"))
    ):
        raise ValueError(f"{tag} 不高于当前正式版 {latest['tag_name']}。")


def check_notes(notes):
    if not notes.read_text(encoding="utf-8").strip():
        raise ValueError("发布说明为空。")


def upload_draft(packages, notes):
    version, build, commit, files = collect(packages)
    tag = f"v{version}"
    if version_at(commit) != (version, build):
        raise ValueError(f"{commit[:7]} 的 pubspec.yaml 不是 {version}+{build}。")
    require_main(commit)
    require_new_version(tag)
    check_notes(notes)
    existing = release_view(tag)
    if existing is not None and (not existing["isDraft"] or existing["targetCommitish"] != commit):
        raise ValueError(f"{tag} 已存在且不是指向 {commit[:7]} 的草稿。")

    expected = {path.name: (path.stat().st_size, file_hash(path)) for path in files}
    with tempfile.TemporaryDirectory() as temporary:
        checksums = Path(temporary) / CHECKSUMS
        checksums.write_text("".join(f"{digest}  {name}\n" for name, (_, digest) in sorted(expected.items())), encoding="ascii")
        expected[CHECKSUMS] = (checksums.stat().st_size, file_hash(checksums))
        uploads = {path.name: str(path) for path in [*files, checksums]}
        if existing is None:
            print(f"草稿上传 {len(uploads)} 个文件。", flush=True)
            run(
                "gh", "release", "create", tag, "-R", REPO, "--draft", "--target", commit,
                "--title", f"Maokai {tag}", "--notes-file", str(notes), *uploads.values(), timeout=900,
            )
        else:
            pending = mismatched_assets(existing, expected)
            print(f"草稿复用 {len(uploads) - len(pending)} 个文件，上传 {len(pending)} 个。", flush=True)
            run("gh", "release", "edit", tag, "-R", REPO, "--notes-file", str(notes), timeout=30)
            if pending:
                run("gh", "release", "upload", tag, "-R", REPO, "--clobber",
                    *(uploads[name] for name in pending), timeout=900)
    view = release_view(tag)
    if view is None or not view["isDraft"] or view["targetCommitish"] != commit:
        raise ValueError(f"{tag} 的草稿状态已变化。")
    if invalid := mismatched_assets(view, expected):
        raise ValueError(f"GitHub 上的文件与本地大小或 SHA-256 不一致：{', '.join(invalid)}")
    print(f"草稿 SHA-256 校验通过：{view['url']}", flush=True)


def draft(args):
    upload_draft(args.packages.resolve(), args.notes.resolve())


def wait_for_ci(commit, wait):
    deadline = time.monotonic() + wait * 60
    last_status = None
    labels = {"queued": "排队中", "in_progress": "运行中", "missing": "尚未出现"}
    while True:
        ci = main_ci_run(commit)
        status = ci["status"] if ci else "missing"
        detail = f"{ci['html_url']}" if ci else commit[:7]
        if status == "completed":
            if ci["conclusion"] != "success":
                raise ValueError(f"main CI 未通过（{ci['conclusion']}）：{detail}")
            print(f"main CI 全部通过：{detail}", flush=True)
            return
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise ValueError(f"main CI 尚未通过，可加 --wait 分钟数等待：{detail}")
        if status != last_status:
            print(f"等待 main CI（{labels.get(status, status)}）：{detail}", flush=True)
            last_status = status
        time.sleep(min(POLL_SECONDS, remaining))


def publish_release(tag, wait):
    view = release_view(tag)
    if view is None or not view["isDraft"]:
        raise ValueError(f"{tag} 不是草稿 Release。")
    commit = view["targetCommitish"]
    if not COMMIT.fullmatch(commit):
        raise ValueError(f"{tag} 的草稿须指向完整的发布提交 SHA。")
    names = {name for names in ASSETS.values() for name in names} | {CHECKSUMS}
    assets = {asset["name"]: asset for asset in view["assets"]}
    missing = sorted(
        name for name in names
        if assets.get(name, {}).get("state") != "uploaded"
        or not re.fullmatch(r"sha256:[0-9a-f]{64}", str(assets[name].get("digest")))
    )
    if missing:
        raise ValueError(f"草稿缺少已上传并带 SHA-256 的文件：{', '.join(missing)}")
    require_main(commit)
    wait_for_ci(commit, wait)
    require_new_version(tag)
    tagged = gh_api_or_none(f"repos/{REPO}/git/ref/tags/{quote(tag, safe='')}")
    if tagged is not None and commit_sha(f"refs/tags/{tag}") != commit:
        raise ValueError(f"标签 {tag} 未指向已通过 CI 的 {commit[:7]}。")
    run("gh", "release", "edit", tag, "-R", REPO, "--draft=false", "--latest", timeout=45)
    print(f"已发布：https://github.com/{REPO}/releases/tag/{tag}", flush=True)
    print("同步 maokai-server。", flush=True)
    server_push(tag, allow_older=False)


def publish(args):
    publish_release(args.tag, args.wait)


# ---- Release from a pushed commit ----


def build_locally(target, commit, packages, log, build_workspace):
    started = time.monotonic()
    print(f"{target} 开始构建：{log}", flush=True)
    root, leases = build_workspace
    directory = Path(tempfile.mkdtemp(prefix="build-", suffix=".noindex", dir=root))
    try:
        workspace.create_checkout(directory, commit)
        with log.open("w", encoding="utf-8") as stream:
            result = subprocess.run(
                [sys.executable, "tool/release.py", "build", target, "--output", str(packages), "--update-url", ""],
                cwd=directory / "source", stdout=stream, stderr=subprocess.STDOUT, pass_fds=leases,
            )
        if result.returncode:
            raise ValueError(f"{target} 构建失败（退出码 {result.returncode}）：{log}")
    finally:
        (directory / workspace.FINISHED).touch()
        workspace.remove_checkout(directory)
    print(f"{target} 构建和校验完成（{time.monotonic() - started:.0f} 秒）。", flush=True)


def prepare_packages(work, commit, version, build, wait, build_workspace):
    packages = work / "packages"
    logs = work / "logs"
    logs.mkdir(exist_ok=True)
    pending = []
    for target in ASSETS:
        if not (packages / target).exists():
            pending.append(target)
            continue
        receipt = platform_receipt(packages, target)
        if (
            (receipt.get("version"), receipt.get("build"), receipt.get("commit")) != (version, build, commit)
            or receipt.get("dirty") is not False or receipt.get("update_url")
        ):
            raise ValueError(f"{packages / target} 的打包回执与本次发布不符，请使用新的 --work-dir。")
        platform_files(packages, target, receipt)
        print(f"{target} 复用已完成的安装包。", flush=True)

    errors = []
    with ThreadPoolExecutor(max_workers=3) as executor:
        futures = {}
        for target in pending:
            if target == "windows":
                future = executor.submit(stage_windows, commit, version, build, packages, wait)
            else:
                future = executor.submit(build_locally, target, commit, packages, logs / f"{target}.log", build_workspace)
            futures[future] = target
        for future in as_completed(futures):
            error = future.exception()
            if error is not None:
                errors.append(error)
                print(f"{futures[future]} 未完成。其余构建可继续完成并在重试时复用。", file=sys.stderr, flush=True)
    if errors:
        raise errors[0]
    return packages


def ship(args):
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        raise ValueError("ship 需要能构建 Android 和 macOS 的 Apple Silicon Mac。")
    started = time.monotonic()
    commit = commit_sha(args.ref)
    version, build = version_at(commit)
    tag = f"v{version}"
    require_main(commit)
    with workspace.active_workspace() as (root, lease):
        managed = args.work_dir is None
        work = workspace.release_workspace(root, tag, commit) if managed else args.work_dir.resolve()
        work.mkdir(parents=True, exist_ok=True)
        with _publish_lock(work) as release_lease:
            if managed:
                (work / workspace.LAST_USED).touch()
            try:
                ship_release(args, work, commit, version, build, tag, (root, (lease, release_lease)))
                if managed:
                    (work / workspace.PUBLISHED).touch()
            finally:
                if managed:
                    (work / workspace.LAST_USED).touch()
    print(f"Maokai {tag} 发布完成（{time.monotonic() - started:.0f} 秒）。", flush=True)


def ship_release(args, work, commit, version, build, tag, build_workspace):
    existing = release_view(tag)
    if existing is not None:
        if not existing["isDraft"]:
            if commit_sha(f"refs/tags/{tag}") != commit:
                raise ValueError(f"{tag} 已从其他提交发布。")
            require_new_version(tag, already_published=True)
            print(f"{tag} 已发布，继续同步 maokai-server。", flush=True)
            server_push(tag, allow_older=False)
            return
        if existing["targetCommitish"] != commit:
            raise ValueError(f"{tag} 已有指向其他提交的草稿。")
    require_new_version(tag)
    notes = args.notes.resolve()
    check_notes(notes)
    print(f"准备 Maokai {version}+{build} @ {commit[:7]}：{work}", flush=True)
    packages = prepare_packages(work, commit, version, build, args.wait, build_workspace)
    print("检查 macOS DMG 启动。", flush=True)
    print(run(
        sys.executable, ROOT / "tool/release.py", "check-macos",
        "--dmg", packages / "macos" / ASSETS["macos"][0], "--expect", f"{version}+{build}",
    ), flush=True)
    upload_draft(packages, notes)
    publish_release(tag, args.wait)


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
    command = commands.add_parser("ship", help="从 main 的发布提交构建、校验并发布三端安装包")
    command.add_argument("--ref", required=True, help="发布提交（已推送到 main）")
    command.add_argument("--work-dir", type=Path, help="自定义保留目录，默认使用自动清理的发布工作区")
    command.add_argument("--notes", type=Path, required=True, help="Markdown 发布说明")
    command.add_argument("--wait", type=int, default=40, metavar="MINUTES", help="等待 Windows 安装包或 main CI 的分钟数")
    command.set_defaults(action=ship)
    command = commands.add_parser("windows", help="从 GitHub Actions 下载并核对 Windows 安装包")
    command.add_argument("--ref", required=True, help="发布提交（已推送）")
    command.add_argument("--output", type=Path, required=True, help="与 release.py build 相同的打包目录")
    command.add_argument("--wait", type=int, default=40, metavar="MINUTES", help="等待 Windows 安装包的分钟数")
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
    if getattr(args, "wait", 0) < 0:
        parser.error("--wait 须为非负的分钟数。")
    try:
        args.action(args)
    except subprocess.CalledProcessError as error:
        if error.stderr:
            print(error.stderr.strip(), file=sys.stderr)
        print(f"命令失败：{' '.join(map(str, error.cmd[:3]))}（退出码 {error.returncode}）", file=sys.stderr)
        return 1
    except subprocess.TimeoutExpired as error:
        print(f"命令超时：{' '.join(map(str, error.cmd[:3]))}。可重试同一条发布命令。", file=sys.stderr)
        return 1
    except (OSError, ValueError, KeyError, BadZipFile, struct.error) as error:
        print(f"发布失败：{error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
