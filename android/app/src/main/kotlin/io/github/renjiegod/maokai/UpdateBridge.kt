package io.github.renjiegod.maokai

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Process
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File

internal class UpdateFileProvider : FileProvider()

@Suppress("DEPRECATION")
internal class UpdateBridge(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(
        messenger, "maokai/update", StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue()
    )
    private val manager = activity.packageManager
    private val appId = activity.packageName
    private val apkStorage = UpdateApkStorage(activity)

    init {
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "build" -> {
                        val abis = if (Process.is64Bit()) Build.SUPPORTED_64_BIT_ABIS else Build.SUPPORTED_32_BIT_ABIS
                        val abi = abis.firstOrNull { it in setOf("arm64-v8a", "armeabi-v7a", "x86_64") }
                        val flavor = if (BuildConfig.IS_TV) "tv" else "mobile"
                        result.success(mapOf(
                            "version" to manager.getPackageInfo(appId, 0).versionName,
                            "asset" to abi?.let { "app-$it-$flavor-release.apk" }
                        ))
                    }
                    "prepare" -> if (manager.canRequestPackageInstalls()) {
                        result.success(true)
                    } else {
                        launch(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:$appId")), result, false)
                    }
                    "install" -> {
                        val apk = verifiedApk(call.argument<String>("path"), call.argument<String>("version"))
                        val uri = FileProvider.getUriForFile(activity, "$appId.updates", apk)
                        launch(Intent(Intent.ACTION_INSTALL_PACKAGE).setData(uri)
                            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION), result)
                    }
                    "saveApk" -> {
                        if (!BuildConfig.IS_TV) {
                            result.notImplemented()
                        } else {
                            val version = call.argument<String>("version")
                            require(version != null && EXPORT_VERSION.matches(version)) { "安装包版本无效。" }
                            val apk = verifiedApk(call.argument<String>("path"), version)
                            apkStorage.save(apk, "Maokai-TV-$version.apk", result)
                        }
                    }
                    else -> result.notImplemented()
                }
            } catch (error: IllegalArgumentException) {
                result.error("invalid_apk", error.message, null)
            } catch (_: Exception) {
                result.error("update_android", "Android 无法读取更新信息或安装包。", null)
            }
        }
    }

    private fun verifiedApk(path: String?, version: String?): File {
        val root = File(activity.cacheDir, "maokai-updates").canonicalFile
        val apk = path?.let { File(it).canonicalFile }
        require(apk != null && apk.isFile && apk.extension == "apk" &&
            apk.toPath().startsWith(root.toPath())) { "找不到有效的更新包。" }
        val flags = if (Build.VERSION.SDK_INT >= 28) PackageManager.GET_SIGNING_CERTIFICATES else PackageManager.GET_SIGNATURES
        val candidate = requireNotNull(manager.getPackageArchiveInfo(apk.path, flags)) { "无法读取 APK。" }
        val installed = manager.getPackageInfo(appId, flags)
        require(candidate.packageName == appId && candidate.versionName == version &&
            versionCode(candidate) > versionCode(installed)) { "安装包的应用标识或版本不匹配。" }
        val signers = signers(candidate)
        require(signers.isNotEmpty() && signers == signers(installed)) { "安装包与当前应用的签名不同。" }
        return apk
    }

    private fun versionCode(info: PackageInfo): Long =
        if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else info.versionCode.toLong()

    private fun signers(info: PackageInfo) =
        (if (Build.VERSION.SDK_INT >= 28) info.signingInfo?.apkContentsSigners else info.signatures)
            .orEmpty().toSet()

    private fun launch(intent: Intent, result: MethodChannel.Result, value: Any? = null) {
        activity.runOnUiThread {
            try {
                activity.startActivity(intent)
                result.success(value)
            } catch (_: Exception) {
                result.error("update_installer", "此设备无法打开安装程序或安装权限设置。", null)
            }
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) =
        apkStorage.onActivityResult(requestCode, resultCode, data)

    fun onRequestPermissionsResult(requestCode: Int, grantResults: IntArray) =
        apkStorage.onRequestPermissionsResult(requestCode, grantResults)

    fun dispose() {
        channel.setMethodCallHandler(null)
        apkStorage.dispose()
    }

    private companion object {
        val EXPORT_VERSION = Regex("[0-9]{1,9}[.][0-9]{1,9}[.][0-9]{1,9}")
    }
}
