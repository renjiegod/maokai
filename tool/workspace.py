#!/usr/bin/env python3
"""Run disposable Maokai QA checkouts and reclaim local release storage."""

import argparse
from contextlib import contextmanager
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time

from release import ROOT, VERSION


RELEASE_DIRECTORY = re.compile(rf"v{VERSION}-[0-9a-f]{{40}}")
CHECKOUT_DIRECTORY = re.compile(r"(?:build|qa)-[0-9a-z_]+\.noindex")
LAST_USED = ".last-used"
PUBLISHED = ".published"
FINISHED = ".finished"
DAY = 24 * 60 * 60
RETRY_DAYS = 7
KEEP_RELEASES = 2


def workspace_root():
    temporary = Path("/private/tmp") if sys.platform == "darwin" else Path(tempfile.gettempdir()).resolve()
    return temporary / f"maokai-workspaces-{os.getuid()}.noindex"


@contextmanager
def workspace_lock(*, cleaning=False):
    if os.name != "posix":
        raise ValueError("临时工作区管理需要 macOS 或 Linux。")
    import fcntl

    root = workspace_root()
    root.mkdir(mode=0o700, exist_ok=True)
    info = root.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid() or info.st_mode & 0o077:
        raise ValueError(f"临时工作区须为当前用户的私有目录：{root}")
    # Keep this lock outside anything cleanup can remove. A child may retain the descriptor.
    with (root / ".lock").open("a+b") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB if cleaning else fcntl.LOCK_SH)
        except BlockingIOError:
            yield None
            return
        yield root, lock.fileno()


def reclaim():
    try:
        clean(apply=True, quiet=True)
    except (OSError, ValueError) as error:
        print(f"临时工作区清理失败：{error}", file=sys.stderr)


@contextmanager
def active_workspace():
    reclaim()
    try:
        with workspace_lock() as workspace:
            yield workspace
    finally:
        reclaim()


def release_workspace(root, tag, commit):
    work = root / f"{tag}-{commit}"
    if not RELEASE_DIRECTORY.fullmatch(work.name):
        raise ValueError(f"无效的发布版本或提交：{tag} {commit}")
    work.mkdir(exist_ok=True)
    if work.is_symlink():
        raise ValueError(f"发布工作目录不能是符号链接：{work}")
    return work


def create_checkout(directory, ref):
    subprocess.run(["git", "worktree", "add", "-q", "--detach", "--", str(directory / "source"), ref], cwd=ROOT, check=True)


def remove_checkout(directory):
    source = directory / "source"
    if not source.is_symlink() and (source / ".git").is_file():
        subprocess.run(["git", "worktree", "remove", "--force", str(source)], cwd=source, check=True)
    shutil.rmtree(directory)


def cleanup_paths(root):
    now = time.time()
    checkouts, packages, published = [], [], []
    for directory in sorted(root.iterdir()):
        if directory.is_symlink() or not directory.is_dir():
            continue
        if CHECKOUT_DIRECTORY.fullmatch(directory.name):
            if (directory / FINISHED).is_file() or directory.stat().st_mtime <= now - DAY:
                checkouts.append(directory)
        elif RELEASE_DIRECTORY.fullmatch(directory.name):
            last_used, finished = directory / LAST_USED, directory / PUBLISHED
            bundle = directory / "packages"
            if not last_used.is_file() or bundle.is_symlink() or not bundle.is_dir():
                continue
            if finished.is_file():
                published.append((finished.stat().st_mtime, bundle))
            elif last_used.stat().st_mtime <= now - RETRY_DAYS * DAY:
                packages.append(bundle)
    packages.extend(bundle for _, bundle in sorted(published, reverse=True)[KEEP_RELEASES:])
    return checkouts, packages


def open_paths(root):
    """Find processes still using a checkout, including an emulator started in the background."""
    result = subprocess.run(
        ["lsof", "-nP", "-a", "-u", str(os.getuid()), "-Fn"],
        check=True, capture_output=True, text=True, errors="replace", timeout=10,
    )
    paths = set()
    for line in result.stdout.splitlines():
        if line.startswith("n/") and root.name in line:
            path = Path(line[1:].removeprefix("/System/Volumes/Data")).resolve()
            if path.is_relative_to(root):
                paths.add(path)
    return paths


def clean(*, apply=False, quiet=False):
    with workspace_lock(cleaning=True) as workspace:
        if workspace is None:
            if not quiet:
                print("有发布或验收正在使用临时工作区，稍后再清理。")
            return 0
        root, _ = workspace
        checkouts, packages = cleanup_paths(root)
        failed = False
        if not checkouts and not packages and not quiet:
            print(f"没有待清理的临时文件：{root}")
        if checkouts:
            try:
                opened = open_paths(root)
                busy = [path for path in checkouts if any(p.is_relative_to(path) for p in opened)]
                checkouts = [path for path in checkouts if path not in busy]
                if not quiet:
                    for path in busy:
                        print(f"仍在使用 {path}")
            except (OSError, subprocess.SubprocessError) as error:
                print(f"无法检查临时 worktree 和模拟器的使用状态：{error}", file=sys.stderr)
                checkouts = []
                failed = True
        for path in [*checkouts, *packages]:
            try:
                if apply:
                    if path in checkouts:
                        remove_checkout(path)
                    else:
                        shutil.rmtree(path)
                print(f"{'已清理' if apply else '可清理'} {path}", flush=True)
            except (OSError, subprocess.SubprocessError) as error:
                print(f"清理失败 {path}：{error}", file=sys.stderr)
                failed = True
        return int(failed)


def qa(args):
    command = args.command
    if command[:1] == ["--"]:
        command = command[1:]
    if not command:
        raise ValueError("请在 -- 后指定要运行的验收命令。")
    with active_workspace() as (root, lease):
        directory = Path(tempfile.mkdtemp(prefix="qa-", suffix=".noindex", dir=root))
        try:
            create_checkout(directory, args.ref)
            avd = directory / "avd"
            avd.mkdir()
            env = {**os.environ, "MAOKAI_QA_DIR": str(directory), "ANDROID_AVD_HOME": str(avd)}
            result = subprocess.run(command, cwd=directory / "source", env=env, pass_fds=(lease,))
        finally:
            (directory / FINISHED).touch()
    if directory.exists():
        # Give emulator helpers time to close their files after the command exits.
        time.sleep(1)
        reclaim()
        if directory.exists():
            print(f"待空闲后清理 {directory}", file=sys.stderr)
    return result.returncode if result.returncode >= 0 else 128 - result.returncode


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(required=True)
    command = commands.add_parser("qa", help="在临时 Git worktree 和 AVD 目录中运行一次验收")
    command.add_argument("--ref", default="HEAD", help="验收的 Git 提交，默认 HEAD")
    command.add_argument("command", nargs=argparse.REMAINDER)
    command.set_defaults(action=qa)
    command = commands.add_parser("clean", help="列出可回收的临时文件")
    command.add_argument("--apply", action="store_true", help="执行清理")
    command.set_defaults(action=lambda args: clean(apply=args.apply))
    args = parser.parse_args()
    try:
        return args.action(args)
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        print(error, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
