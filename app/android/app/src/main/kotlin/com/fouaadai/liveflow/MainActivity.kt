package com.fouaadai.liveflow

import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.BatteryManager
import android.os.Build
import android.os.Environment
import android.os.PowerManager
import android.os.StatFs
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    companion object {
        private const val DEVICE_CHANNEL = "com.fouaadai.liveflow/device"
        private const val AI_CHANNEL = "com.fouaadai.liveflow/ai"
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DEVICE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getDeviceSpecs" -> {
                        try {
                            result.success(readDeviceSpecs())
                        } catch (error: Exception) {
                            result.error("DEVICE_PROBE_FAILED", error.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        // Native AI runtime bridge. The JNI library (llama.cpp / whisper.cpp /
        // Piper) is not bundled yet; we answer honestly instead of pretending.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, AI_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "runtimeStatus" -> result.success(
                        mapOf(
                            "available" to false,
                            "reason" to "NATIVE_UNAVAILABLE",
                            "llama" to false,
                            "whisper" to false,
                            "piper" to false,
                        )
                    )
                    else -> result.error(
                        "NATIVE_UNAVAILABLE",
                        "Native AI runtime is not bundled in this build",
                        call.method,
                    )
                }
            }
    }

    private fun readDeviceSpecs(): Map<String, Any> {
        val activityManager = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val memoryInfo = ActivityManager.MemoryInfo()
        activityManager.getMemoryInfo(memoryInfo)

        val dataDir = Environment.getDataDirectory()
        val statFs = StatFs(dataDir.path)

        val batteryIntent: Intent? = registerReceiverCompat(
            IntentFilter(Intent.ACTION_BATTERY_CHANGED)
        )
        val level = batteryIntent?.getIntExtra(BatteryManager.EXTRA_LEVEL, -1) ?: -1
        val scale = batteryIntent?.getIntExtra(BatteryManager.EXTRA_SCALE, -1) ?: -1
        val batteryPercent = if (level >= 0 && scale > 0) level * 100.0 / scale else 100.0
        val status = batteryIntent?.getIntExtra(BatteryManager.EXTRA_STATUS, -1) ?: -1
        val isCharging = status == BatteryManager.BATTERY_STATUS_CHARGING ||
            status == BatteryManager.BATTERY_STATUS_FULL

        val powerManager = getSystemService(Context.POWER_SERVICE) as PowerManager
        val thermalStatus = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            powerManager.currentThermalStatus
        } else {
            0
        }

        return mapOf(
            "totalRamBytes" to memoryInfo.totalMem,
            "availableRamBytes" to memoryInfo.availMem,
            "freeStorageBytes" to statFs.availableBytes,
            "totalStorageBytes" to statFs.totalBytes,
            "batteryPercent" to batteryPercent,
            "isCharging" to isCharging,
            "thermalStatus" to thermalStatus,
            "isLowRamDevice" to activityManager.isLowRamDevice,
            "platform" to "android",
            "model" to "${Build.MANUFACTURER} ${Build.MODEL}".trim(),
            "osVersion" to "Android ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT})",
        )
    }

    @Suppress("UnspecifiedRegisterReceiverFlag")
    private fun registerReceiverCompat(filter: IntentFilter): Intent? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(null, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(null, filter)
        }
    }
}
