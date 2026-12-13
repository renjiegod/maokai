#!/usr/bin/env python3
"""Build LGPL FFmpeg for DLNA encoding and Android Media3 audio playback."""

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import os
from pathlib import Path
import platform
import shutil
import subprocess
import tempfile
from zipfile import ZipFile


HERE = Path(__file__).resolve().parent
ROOT = HERE.parent if HERE.name == "tool" else HERE
BRIDGE = ROOT / "android/third_party/media3_ffmpeg"
NDK = "28.2.13676358"
SOURCE_ASSET = "Maokai-transcoder-source.zip"
SOURCES = {
    "ffmpeg-8.1.4.tar.xz": (
        "https://ffmpeg.org/releases/ffmpeg-8.1.4.tar.xz",
        "8155bdaf6640bfcec206d543a152832d1737a225eb64edf7d9e4f912f0f04bac",
    ),
    "openh264-2.6.0.tar.gz": (
        "https://codeload.github.com/cisco/openh264/tar.gz/refs/tags/v2.6.0",
        "558544ad358283a7ab2930d69a9ceddf913f4a51ee9bf1bfb9e377322af81a69",
    ),
}
ANDROID = {
    "arm64-v8a": ("arm64", "aarch64", "aarch64-linux-android"),
    "armeabi-v7a": ("arm", "arm", "armv7a-linux-androideabi"),
    "x86_64": ("x86_64", "x86_64", "x86_64-linux-android"),
}


def run(*args, cwd=None, env=None):
    subprocess.run(args, cwd=cwd, env=env, check=True)


def digest(path):
    hasher = hashlib.sha256()
    with path.open("rb") as file:
        for block in iter(lambda: file.read(1024 * 1024), b""):
            hasher.update(block)
    return hasher.hexdigest()


def cache_dir():
    temporary = Path("/private/tmp" if platform.system() == "Darwin" else tempfile.gettempdir())
    return Path(os.environ.get(
        "MAOKAI_TRANSCODER_CACHE", temporary / f"maokai-transcoder-{os.getuid()}.noindex",
    )).resolve()


def sources(cache):
    import fcntl

    directory = cache / "sources"
    directory.mkdir(parents=True, exist_ok=True)
    with (directory / ".lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        for name, (url, expected) in SOURCES.items():
            path = directory / name
            if path.is_file() and digest(path) == expected:
                continue
            bundled = HERE / name
            if bundled.is_file() and digest(bundled) == expected:
                shutil.copyfile(bundled, path)
                continue
            partial = directory / f".{name}.partial"
            run("curl", "-fL", "--retry", "2", "--connect-timeout", "20", "-o", partial, url)
            if digest(partial) != expected:
                raise ValueError(f"源码 SHA-256 不符：{name}")
            partial.replace(path)
    return [directory / name for name in SOURCES]


def source_bundle(output):
    output.mkdir(parents=True, exist_ok=True)
    destination = output / SOURCE_ASSET
    temporary = destination.with_suffix(".tmp")
    with ZipFile(temporary, "w") as archive:
        for path in sources(cache_dir()):
            archive.write(path, path.name)
        archive.write(__file__, "build_transcoder.py")
        for path in sorted(BRIDGE.rglob("*")):
            if path.is_file():
                archive.write(path, path.relative_to(ROOT))
    temporary.replace(destination)
    return destination


def toolchain(target, abi):
    if target == "macos":
        return (
            ["OS=darwin", "ARCH=arm64", "STATIC_LDFLAGS=-lc++"],
            ["--arch=aarch64", "--cc=clang"],
            "ffmpeg",
        )
    if target == "windows":
        prefix = "x86_64-w64-mingw32-"
        return (
            ["OS=mingw_nt", "ARCH=x86_64", f"CC={prefix}gcc", f"CXX={prefix}g++", f"AR={prefix}ar"],
            ["--arch=x86_64", "--target-os=mingw32", "--enable-cross-compile",
             f"--cross-prefix={prefix}", "--extra-ldflags=-static"],
            "ffmpeg.exe",
        )
    sdk = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT")
    if not sdk:
        raise ValueError("请设置 ANDROID_HOME，并安装 Android NDK。")
    ndk = Path(sdk) / "ndk" / NDK
    host = "darwin-x86_64" if platform.system() == "Darwin" else "linux-x86_64"
    tools = ndk / "toolchains" / "llvm" / "prebuilt" / host / "bin"
    arch, codec_arch, triple = ANDROID[abi]
    cc = tools / f"{triple}26-clang"
    if not cc.exists():
        raise ValueError(f"请安装 Android NDK {NDK}：{ndk}")
    return (
        ["OS=android", f"ARCH={arch}", f"NDKROOT={ndk}", "TARGET=android-26",
         "STATIC_LDFLAGS=-lc++_static -lc++abi -llog -lm"],
        [f"--arch={codec_arch}", "--target-os=android", "--enable-cross-compile",
         f"--cc={cc}", f"--ar={tools / 'llvm-ar'}", f"--nm={tools / 'llvm-nm'}",
         f"--ranlib={tools / 'llvm-ranlib'}", f"--strip={tools / 'llvm-strip'}",
         "--extra-cflags=-fPIE", "--extra-ldflags=-pie"],
        "ffmpeg",
    )


def build_one(target, abi, cache, archives, jobs):
    import fcntl

    openh264_flags, ffmpeg_flags, binary_name = toolchain(target, abi)
    recipe = digest(Path(__file__))[:16]
    output_name = "libmaokai_transcoder.so" if target == "android" else binary_name
    destination = ROOT / "build" / "transcoder" / target / abi / output_name
    cached = cache / "binaries" / f"{recipe}-{platform.system()}-{target}-{abi}"
    cached.parent.mkdir(parents=True, exist_ok=True)
    with cached.with_suffix(".lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if not cached.exists():
            with tempfile.TemporaryDirectory(prefix=f"{target}-{abi}-", dir=cache) as temp:
                build = Path(temp)
                ffmpeg, openh264 = archives
                run("tar", "-xf", ffmpeg, "-C", build)
                run("tar", "-xf", openh264, "-C", build)
                prefix = build / "prefix"
                env = os.environ.copy()
                if target == "macos":
                    env["MACOSX_DEPLOYMENT_TARGET"] = "13.0"
                # The optional x86 assembly requires NASM. ARM builds keep their assembly.
                if shutil.which("nasm") is None:
                    ffmpeg_flags.append("--disable-x86asm")
                    if target == "windows" or abi == "x86_64":
                        openh264_flags.append("USE_ASM=No")
                run("make", f"-j{jobs}", *openh264_flags, f"PREFIX={prefix}", "install-static",
                    cwd=build / openh264.name.removesuffix(".tar.gz"), env=env)
                env["PKG_CONFIG_LIBDIR"] = str(prefix / "lib" / "pkgconfig")
                env.pop("PKG_CONFIG_PATH", None)
                ffmpeg_dir = build / ffmpeg.name.removesuffix(".tar.xz")
                try:
                    run(
                        "./configure", *ffmpeg_flags,
                        "--disable-autodetect", "--disable-doc", "--disable-debug",
                        "--disable-avdevice", "--disable-ffplay", "--disable-ffprobe",
                        "--pkg-config=pkg-config", "--pkg-config-flags=--static", "--enable-libopenh264",
                        "--disable-encoders", "--enable-encoder=libopenh264,aac",
                        "--disable-muxers", "--enable-muxer=mpegts",
                        "--disable-protocols", "--enable-protocol=http,tcp,file,pipe",
                        "--disable-demuxer=concat,dash,hls,image2,image2pipe",
                        "--disable-filters",
                        "--enable-filter=aformat,anull,aresample,atrim,format,fps,hflip,null,rotate,scale,transpose,trim,vflip",
                        cwd=ffmpeg_dir, env=env,
                    )
                except subprocess.CalledProcessError:
                    log = ffmpeg_dir / "ffbuild" / "config.log"
                    if log.is_file():
                        saved_log = cached.with_suffix(".config.log")
                        shutil.copyfile(log, saved_log)
                        print(f"FFmpeg 配置日志：{saved_log}", flush=True)
                    raise
                run("make", f"-j{jobs}", binary_name, cwd=ffmpeg_dir, env=env)
                shutil.copy2(ffmpeg_dir / binary_name, cached)
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(cached, destination)
    print(destination, flush=True)


def build_audio(abi, cache, archive, jobs):
    """Build the audio-only JNI extension separately from the PIE encoder."""
    import fcntl

    _, flags, _ = toolchain("android", abi)
    flags = [flag for flag in flags if not flag.startswith(("--extra-cflags=", "--extra-ldflags="))]
    compiler = next(flag[5:] for flag in flags if flag.startswith("--cc="))
    bridge = BRIDGE / "ffmpeg_jni.cc"
    recipe = digest(Path(__file__))[:16] + digest(bridge)[:16]
    cached = cache / "binaries" / f"{recipe}-{platform.system()}-audio-{abi}"
    cached.parent.mkdir(parents=True, exist_ok=True)
    destination = ROOT / "build/transcoder/android" / abi / "libffmpegJNI.so"
    with cached.with_suffix(".lock").open("w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if not cached.exists():
            with tempfile.TemporaryDirectory(prefix=f"audio-{abi}-", dir=cache) as temp:
                run("tar", "-xf", archive, "-C", temp)
                source = Path(temp) / archive.name.removesuffix(".tar.xz")
                run(
                    "./configure", *flags, "--enable-pic", "--disable-autodetect",
                    "--disable-doc", "--disable-debug", "--disable-programs", "--disable-everything",
                    "--disable-avdevice", "--disable-avfilter", "--disable-avformat",
                    "--disable-swscale", "--disable-x86asm", "--disable-network",
                    "--enable-decoder=ac3,eac3,dca,truehd,aac,mp3,flac,alac,vorbis,opus",
                    cwd=source,
                )
                run("make", f"-j{jobs}", cwd=source)
                run(
                    compiler + "++", "-std=c++17", "-fPIC", "-fvisibility=hidden", "-shared",
                    "-static-libstdc++", "-idirafter", ".", bridge, "libavcodec/libavcodec.a",
                    "libswresample/libswresample.a", "libavutil/libavutil.a", "-llog", "-lm",
                    "-Wl,-Bsymbolic,--exclude-libs,ALL,-z,defs,-z,max-page-size=16384",
                    "-Wl,-soname,libffmpegJNI.so", "-s", "-o", "libffmpegJNI.so", cwd=source,
                )
                (source / "libffmpegJNI.so").replace(cached)
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(cached, destination)
    print(destination, flush=True)


def build(target, *, android_x64=False):
    cache = cache_dir()
    archives = sources(cache)
    if target == "android":
        abis = [abi for abi in ANDROID if abi != "x86_64" or android_x64]
    else:
        abis = [""]
    jobs = max(2, min(10, (os.cpu_count() or 4) // len(abis)))
    with ThreadPoolExecutor(max_workers=len(abis)) as pool:
        builds = [pool.submit(build_one, target, abi, cache, archives, jobs) for abi in abis]
        for result in builds:
            result.result()
        if target == "android":
            builds = [pool.submit(build_audio, abi, cache, archives[0], jobs) for abi in abis]
            for result in builds:
                result.result()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=("android", "macos", "windows", "source"))
    parser.add_argument("--android-x64", action="store_true")
    parser.add_argument("--output", type=Path)
    args = parser.parse_args()
    if args.target == "source":
        if args.output is None:
            parser.error("source requires --output")
        print(source_bundle(args.output.resolve()))
    else:
        build(args.target, android_x64=args.android_x64)


if __name__ == "__main__":
    main()
