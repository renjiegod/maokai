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
