package com.albukhari.hadith

import android.app.ActivityManager
import android.content.Context
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import androidx.activity.enableEdgeToEdge
import io.flutter.FlutterInjector
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.util.concurrent.Executors

class MainActivity : FlutterFragmentActivity() {

    // One background thread for file work, so the main thread is never blocked.
    private val ioExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getDeviceProfile" -> {
                        try {
                            val am = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
                            val info = ActivityManager.MemoryInfo()
                            am.getMemoryInfo(info)
                            result.success(
                                mapOf(
                                    "isLowRamDevice" to am.isLowRamDevice,
                                    "totalMemMb" to (info.totalMem / (1024L * 1024L)).toInt(),
                                    "is64Bit" to Build.SUPPORTED_64_BIT_ABIS.isNotEmpty(),
                                )
                            )
                        } catch (e: Throwable) {
                            result.error("PROFILE", e.message, null)
                        }
                    }

                    "copyAsset" -> {
                        val assetKey = call.argument<String>("assetKey")
                        val targetPath = call.argument<String>("targetPath")
                        if (assetKey == null || targetPath == null) {
                            result.error("ARGS", "assetKey and targetPath are required", null)
                            return@setMethodCallHandler
                        }
                        ioExecutor.execute {
                            try {
                                copyAssetStreaming(assetKey, targetPath)
                                mainHandler.post {
                                    try { result.success(true) } catch (_: Throwable) {}
                                }
                            } catch (e: Throwable) {
                                mainHandler.post {
                                    try { result.error("COPY", e.message, null) } catch (_: Throwable) {}
                                }
                            }
                        }
                    }

                    else -> result.notImplemented()
                }
            }
    }

    /**
     * Copies a Flutter asset to [targetPath] in 64 KB chunks.
     * Peak memory stays ~64 KB, no matter how big the asset is (the old
     * rootBundle.load() path held the whole 27 MB database in RAM twice).
     */
    private fun copyAssetStreaming(assetKey: String, targetPath: String) {
        val lookupKey = FlutterInjector.instance().flutterLoader().getLookupKeyForAsset(assetKey)
        val outFile = File(targetPath)
        outFile.parentFile?.mkdirs()
        if (outFile.exists()) outFile.delete()

        assets.open(lookupKey).use { input ->
            FileOutputStream(outFile).use { output ->
                val buffer = ByteArray(64 * 1024)
                while (true) {
                    val read = input.read(buffer)
                    if (read < 0) break
                    output.write(buffer, 0, read)
                }
                output.flush()
                output.fd.sync()
            }
        }
        if (outFile.length() <= 0L) {
            outFile.delete()
            throw IllegalStateException("Copied asset is empty: $assetKey")
        }
    }

    override fun onDestroy() {
        // Lets a running copy finish, accepts no new work.
        ioExecutor.shutdown()
        super.onDestroy()
    }

    companion object {
        private const val CHANNEL = "com.albukhari.hadith/native"
    }
}
