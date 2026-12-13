# SMBJ (network storage over SMB). Its event bus finds handler methods by
# reflection, so keep SMBJ and mbassador as they are.
-keep class com.hierynomus.** { *; }
-keep class net.engio.mbassy.** { *; }
# Optional parts these libraries reference but Android does not ship:
# Kerberos/GSS (only used off Android), EL expressions and SLF4J bindings.
-dontwarn org.ietf.jgss.**
-dontwarn javax.security.auth.kerberos.**
-dontwarn javax.el.**
-dontwarn org.slf4j.**
-dontwarn org.bouncycastle.**

# Media3 discovers the audio renderer by name. JNI_OnLoad registers the
# decoder methods (including growOutputBuffer) with exact descriptors.
-keep class androidx.media3.decoder.ffmpeg.** { *; }
-keepnames class androidx.media3.decoder.SimpleDecoderOutputBuffer
