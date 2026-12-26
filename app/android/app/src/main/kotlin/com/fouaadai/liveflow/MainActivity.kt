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
        private const val AUDIO_CHANNEL = "com.fouaadai.liveflow/audio"
        private const val SECURE_STORAGE_CHANNEL = "com.fouaadai.liveflow/secure_storage"
        private const val BACKGROUND_DOWNLOAD_CHANNEL = "com.fouaadai.liveflow/background_download"
    }

    private var audioPlayer: AudioPlayerController? = null
    private var secureTokenStore: SecureTokenStore? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        MethodChannel(messenger, DEVICE_CHANNEL)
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

        configureAiChannel(MethodChannel(messenger, AI_CHANNEL))
        configureAudioChannel(MethodChannel(messenger, AUDIO_CHANNEL))
        configureSecureStorageChannel(MethodChannel(messenger, SECURE_STORAGE_CHANNEL))
        configureBackgroundDownloadChannel(MethodChannel(messenger, BACKGROUND_DOWNLOAD_CHANNEL))
    }

    private fun configureAiChannel(channel: MethodChannel) {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "runtimeStatus" -> {
                    val status = NativeAi.status()
                    result.success(
                        mapOf(
                            "available" to NativeAi.available,
                            "reason" to if (NativeAi.available) "" else "NATIVE_UNAVAILABLE",
                            "llama" to status.llama,
                            "whisper" to status.whisper,
                            // Piper has no Android native build; flutter_tts is the fallback.
                            "piper" to false,
                        ),
                    )
                }
                "loadLlm" -> {
                    val modelPath = call.argument<String>("modelPath")
                    val ctx = call.argument<Int>("ctx") ?: 2048
                    if (modelPath.isNullOrEmpty()) {
                        result.error("LLM_LOAD_FAILED", "modelPath is required", null)
                        return@setMethodCallHandler
                    }
                    val error = NativeAi.loadLlm(modelPath, ctx)
                    if (error == null) {
                        result.success(null)
                    } else {
                        val code = if (error == "NATIVE_UNAVAILABLE") error else "LLM_LOAD_FAILED"
                        result.error(code, error, null)
                    }
                }
                "chat" -> {
                    val prompt = call.argument<String>("prompt") ?: ""
                    try {
                        result.success(NativeAi.chat(prompt))
                    } catch (error: NativeAiException) {
                        result.error(error.code, error.message, null)
                    } catch (error: Throwable) {
                        result.error("LLM_FAILED", error.message, null)
                    }
                }
                "unloadLlm" -> {
                    NativeAi.unloadLlm()
                    result.success(null)
                }
                "loadStt" -> {
                    val modelPath = call.argument<String>("modelPath")
                    if (modelPath.isNullOrEmpty()) {
                        result.error("STT_LOAD_FAILED", "modelPath is required", null)
                        return@setMethodCallHandler
                    }
                    val error = NativeAi.loadStt(modelPath)
                    if (error == null) {
                        result.success(null)
                    } else {
                        val code = if (error == "NATIVE_UNAVAILABLE") error else "STT_LOAD_FAILED"
                        result.error(code, error, null)
                    }
                }
                "transcribe" -> {
                    val audioPath = call.argument<String>("audioPath") ?: ""
                    val language = call.argument<String>("language") ?: "auto"
                    try {
                        result.success(NativeAi.transcribe(audioPath, language))
                    } catch (error: NativeAiException) {
                        result.error(error.code, error.message, null)
                    } catch (error: Throwable) {
                        result.error("STT_FAILED", error.message, null)
                    }
                }
                "unloadStt" -> {
                    NativeAi.unloadStt()
                    result.success(null)
                }
                "loadTts", "synthesize", "unloadTts" -> result.error(
                    "NATIVE_UNAVAILABLE",
                    "Piper TTS runtime is not bundled in this build; flutter_tts is used as fallback",
                    call.method,
                )
                else -> result.notImplemented()
            }
        }
    }

    private fun configureAudioChannel(channel: MethodChannel) {
        val controller = AudioPlayerController(channel)
        audioPlayer = controller
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "play" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrEmpty()) {
                            result.error("AUDIO_PLAYBACK_FAILED", "path is required", null)
                        } else {
                            controller.play(path)
                            result.success(null)
                        }
                    }
                    "pause" -> {
                        controller.pause()
                        result.success(null)
                    }
                    "resume" -> {
                        controller.resume()
                        result.success(null)
                    }
                    "stop" -> {
                        controller.stop()
                        result.success(null)
                    }
                    "seek" -> {
                        controller.seek(call.argument<Int>("positionMs") ?: 0)
                        result.success(null)
                    }
                    "positionMs" -> result.success(controller.positionMs())
                    "durationMs" -> result.success(controller.durationMs())
                    else -> result.notImplemented()
                }
            } catch (error: Exception) {
                result.error("AUDIO_PLAYBACK_FAILED", error.message ?: "playback failed", null)
            }
        }
    }

    private fun configureSecureStorageChannel(channel: MethodChannel) {
        val store = SecureTokenStore(applicationContext)
        secureTokenStore = store
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "readToken" -> result.success(store.read())
                    "writeToken" -> {
                        val token = call.argument<String>("token") ?: ""
                        store.write(token)
                        result.success(null)
                    }
                    "clearToken" -> {
                        store.clear()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (error: Exception) {
                result.error("SECURE_STORAGE_FAILED", error.message ?: "secure storage failed", null)
            }
        }
    }

    private fun configureBackgroundDownloadChannel(channel: MethodChannel) {
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "start" -> {
                        val title = call.argument<String>("title") ?: "Downloading"
                        val text = call.argument<String>("text") ?: ""
                        DownloadForegroundService.start(applicationContext, title, text)
                        result.success(null)
                    }
                    "update" -> {
                        val text = call.argument<String>("text") ?: ""
                        val percent = call.argument<Int>("progressPercent")
                        DownloadForegroundService.update(applicationContext, text, percent)
                        result.success(null)
                    }
                    "stop" -> {
                        DownloadForegroundService.stop(applicationContext)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (error: Exception) {
                result.error("BACKGROUND_DOWNLOAD_FAILED", error.message ?: "background download failed", null)
            }
        }
    }

    override fun onDestroy() {
        audioPlayer?.release()
        audioPlayer = null
        super.onDestroy()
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
