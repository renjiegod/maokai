Audio-only subset of [AndroidX Media 1.11.1](https://github.com/androidx/media/tree/8c6678b657ede1e7883fc164ef73ed483c7796c3/libraries/decoder_ffmpeg/src/main)
(Apache License 2.0). The Java and JNI sources are unmodified. Update them
together with the Media3 dependency. The experimental video renderer is omitted.

Maokai uses FFmpeg under the GNU LGPL v2.1 or later. The release asset
Maokai-transcoder-source.zip contains the FFmpeg source (including COPYING.LGPLv2.1),
this bridge and the build script. To rebuild or relink libffmpegJNI.so, extract
the archive, set ANDROID_HOME (NDK 28.2.13676358), and run
`python3 build_transcoder.py android --android-x64` from the extracted directory.
For a modified FFmpeg archive, update its hash in the script and use a fresh
MAOKAI_TRANSCODER_CACHE. Replace lib/<abi>/libffmpegJNI.so in the APK with the
rebuilt library and re-sign with your own key before installing.
