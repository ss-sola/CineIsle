package org.cineisle.player

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.Executors

class AppManagement(private val activity: Activity, engine: FlutterEngine) {
    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "cineisle/app_management")
    private val executor = Executors.newSingleThreadExecutor()
    private val sdk = Build.VERSION.SDK_INT
    private val abi = Build.SUPPORTED_ABIS.firstOrNull { it == "arm64-v8a" || it == "x86_64" } ?: ""
    private val self = Uri.parse("package:${activity.packageName}")
    private var released = false

    init {
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "device" -> result.success(mapOf("sdk" to sdk, "abi" to abi))
                    "installedApk" -> {
                        val info = activity.applicationInfo
                        result.success(if (info.splitSourceDirs.isNullOrEmpty()) info.sourceDir else null)
                    }
                    "uninstall" -> {
                        activity.startActivity(Intent(Intent.ACTION_DELETE, self))
                        result.success(null)
                    }
                    "install" -> {
                        val file = File(requireNotNull(call.argument<String>("path")))
                        val version = requireNotNull(call.argument<String>("version"))
                        executor.execute {
                            val valid = runCatching { compatible(file, version) }.getOrDefault(false)
                            activity.runOnUiThread {
                                if (!released) {
                                    if (!valid) result.error("incompatible", null, null)
                                    else try { install(file, result) } catch (_: Exception) {
                                        result.error("installer", null, null)
                                    }
                                }
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            } catch (_: Exception) { result.error("unavailable", null, null) }
        }
    }

    @Suppress("DEPRECATION")
    private fun compatible(file: File, version: String): Boolean {
        val tier = if (sdk < 28) "7-8-" else ""
        if (abi.isEmpty() || !file.isFile || file.name != "CineIsle-Android-$tier$abi.apk" ||
            file.canonicalFile.parentFile?.parentFile != File(activity.cacheDir, "cineisle-updates").canonicalFile) return false
        val pm = activity.packageManager
        val flags = if (sdk >= 28) PackageManager.GET_SIGNING_CERTIFICATES else PackageManager.GET_SIGNATURES
        val next = pm.getPackageArchiveInfo(file.path, flags) ?: return false
        val old = pm.getPackageInfo(activity.packageName, flags)
        fun code(p: PackageInfo) = if (sdk >= 28) p.longVersionCode else p.versionCode.toLong()
        if (next.packageName != activity.packageName || next.versionName != version || code(next) <= code(old)) return false
        fun fingerprint(p: PackageInfo): String {
            val signers = if (sdk >= 28) p.signingInfo?.apkContentsSigners else p.signatures
            val cert = signers?.singleOrNull() ?: return ""
            return MessageDigest.getInstance("SHA-256").digest(cert.toByteArray()).joinToString("") { "%02x".format(it) }
        }
        // Same certificate pins as scripts/sign_android.py. Android verifies the rotation proof again.
        val current = "baca5ec942b15cf4cec30baa292ad75a7c7e4409af111bf5f752853b67ea0e38"
        val previous = "9a7400d571e56c706050f14ee22cbec91bbbcd13cc6f133606aa46154054424a"
        if (fingerprint(next) != current) return false
        return fingerprint(old) == current || (sdk >= 28 && fingerprint(old) == previous &&
            next.signingInfo?.signingCertificateHistory?.contains(old.signingInfo!!.apkContentsSigners.single()) == true)
    }

    private fun install(file: File, result: MethodChannel.Result) {
        if (sdk >= 26 && !activity.packageManager.canRequestPackageInstalls()) {
            activity.startActivity(Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, self))
            result.success("authorize")
            return
        }
        val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.updates", file)
        activity.startActivity(Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        })
        result.success("installer")
    }

    fun release() {
        released = true
        channel.setMethodCallHandler(null)
        executor.shutdownNow()
    }
}
