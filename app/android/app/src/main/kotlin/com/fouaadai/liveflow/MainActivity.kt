package com.fouaadai.liveflow

import android.Manifest
import android.app.ActivityManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.hardware.GeomagneticField
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.location.LocationManager
import android.net.Uri
import android.os.BatteryManager
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.StatFs
import androidx.core.app.ActivityCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : FlutterActivity() {
    companion object {
        private const val DEVICE_CHANNEL = "com.fouaadai.liveflow/device"
        private const val AI_CHANNEL = "com.fouaadai.liveflow/ai"
        private const val AI_CHAT_EVENTS_CHANNEL = "com.fouaadai.liveflow/ai_chat_events"
        private const val AUDIO_CHANNEL = "com.fouaadai.liveflow/audio"
        private const val TTS_AUDIO_CHANNEL = "com.fouaadai.liveflow/tts_audio"
        private const val RECORDER_CHANNEL = "com.fouaadai.liveflow/recorder"
        private const val SECURE_STORAGE_CHANNEL = "com.fouaadai.liveflow/secure_storage"
        private const val BACKGROUND_DOWNLOAD_CHANNEL = "com.fouaadai.liveflow/background_download"
        private const val COMPASS_CHANNEL = "com.fouaadai.liveflow/compass"
        private const val REQUEST_RECORD_AUDIO = 4711
        private const val REQUEST_LOCATION = 4712
    }

    private var audioPlayer: AudioPlayerController? = null
    private var ttsAudioPlayer: AudioPlayerController? = null
    private var audioRecorder: AudioRecorderController? = null
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var pendingLocationPermissionResult: MethodChannel.Result? = null
    private var secureTokenStore: SecureTokenStore? = null

    // Qibla compass: the rotation-vector listener lives only while the
    // Dart side listens on the compass EventChannel.
    private var compassListener: SensorEventListener? = null
    private var compassAccuracy: Int = SensorManager.SENSOR_STATUS_UNRELIABLE

    // Streaming chat: generation runs on this single background thread so
    // the UI thread stays free and the user can cancel; events are posted
    // back to the main thread before they reach the EventChannel sink.
    private val chatExecutor = Executors.newSingleThreadExecutor()
    private val chatRunning = AtomicBoolean(false)

    // Piper synthesis runs on its own background thread so the UI thread
    // stays free; results are posted back to the main thread.
    private val ttsExecutor = Executors.newSingleThreadExecutor()
    private var chatEventSink: EventChannel.EventSink? = null
    private val mainHandler = Handler(Looper.getMainLooper())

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
                    // Qibla compass support (Phase 4): sensor presence,
                    // location permission and the freshest last-known
                    // fix. Everything degrades as DATA (false / null) —
                    // the Dart side owns the honest state model and
                    // never gets a fabricated position.
                    "compassAvailable" -> {
                        val sensorManager =
                            getSystemService(Context.SENSOR_SERVICE) as SensorManager
                        result.success(
                            sensorManager.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR) != null,
                        )
                    }
                    "hasLocationPermission" -> {
                        result.success(hasLocationPermission())
                    }
                    "requestLocationPermission" -> {
                        when {
                            hasLocationPermission() -> result.success(true)
                            pendingLocationPermissionResult != null ->
                                result.success(false)
                            else -> {
                                pendingLocationPermissionResult = result
                                ActivityCompat.requestPermissions(
                                    this,
                                    arrayOf(
                                        Manifest.permission.ACCESS_FINE_LOCATION,
                                        Manifest.permission.ACCESS_COARSE_LOCATION,
                                    ),
                                    REQUEST_LOCATION,
                                )
                            }
                        }
                    }
                    "getLocationFix" -> {
                        try {
                            result.success(readLastKnownFix())
                        } catch (error: Exception) {
                            result.error("LOCATION_FAILED", error.message, null)
                        }
                    }
                    // Opens the SYSTEM dialer with the number prefilled
                    // (ACTION_DIAL): the user still presses call there —
                    // no CALL_PHONE permission, no in-app dialer.
                    "dial" -> {
                        val number = call.argument<String>("number")?.trim().orEmpty()
                        if (number.isEmpty()) {
                            result.error("INVALID_ARGUMENT", "number is empty", null)
                        } else {
                            try {
                                val intent = Intent(Intent.ACTION_DIAL, Uri.parse("tel:$number"))
                                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                                startActivity(intent)
                                result.success(true)
                            } catch (error: Exception) {
                                result.error("DIAL_FAILED", error.message, null)
                            }
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        configureAiChannel(MethodChannel(messenger, AI_CHANNEL))
        configureAiChatEvents(EventChannel(messenger, AI_CHAT_EVENTS_CHANNEL))
        configureAudioChannel(MethodChannel(messenger, AUDIO_CHANNEL))
        configureTtsAudioChannel(MethodChannel(messenger, TTS_AUDIO_CHANNEL))
        configureRecorderChannel(MethodChannel(messenger, RECORDER_CHANNEL))
        configureSecureStorageChannel(MethodChannel(messenger, SECURE_STORAGE_CHANNEL))
        configureBackgroundDownloadChannel(MethodChannel(messenger, BACKGROUND_DOWNLOAD_CHANNEL))
        configureCompassChannel(EventChannel(messenger, COMPASS_CHANNEL))
    }

    private fun hasLocationPermission(): Boolean {
        return ActivityCompat.checkSelfPermission(
            this,
            Manifest.permission.ACCESS_FINE_LOCATION,
        ) == PackageManager.PERMISSION_GRANTED ||
            ActivityCompat.checkSelfPermission(
                this,
                Manifest.permission.ACCESS_COARSE_LOCATION,
            ) == PackageManager.PERMISSION_GRANTED
    }

    /// The freshest last-known fix across providers, or null when there
    /// is no permission or no fix was ever recorded. One-shot read —
    /// no listener is registered, so nothing here can block or drain;
    /// the fix's timestamp travels with it and the UI shows its age.
    private fun readLastKnownFix(): Map<String, Any?>? {
        if (!hasLocationPermission()) return null
        val locationManager =
            getSystemService(Context.LOCATION_SERVICE) as LocationManager
        var best: android.location.Location? = null
        for (provider in listOf(LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER)) {
            try {
                val candidate = locationManager.getLastKnownLocation(provider)
                if (candidate != null && (best == null || candidate.time > best.time)) {
                    best = candidate
                }
            } catch (error: Exception) {
                // Provider disabled/unavailable: the other one may work.
            }
        }
        val fix = best ?: return null
        return mapOf<String, Any?>(
            "latitude" to fix.latitude,
            "longitude" to fix.longitude,
            "accuracyMeters" to if (fix.hasAccuracy()) fix.accuracy.toDouble() else null,
            "timeMs" to fix.time,
        )
    }

    /// Live compass headings from TYPE_ROTATION_VECTOR. Emits the
    /// heading relative to TRUE north when the listen arguments carry
    /// the coordinates (declination via GeomagneticField), otherwise
    /// the magnetic heading with `trueNorth=false` — the Dart side
    /// labels it honestly either way. Accuracy events are forwarded
    /// verbatim (mapped to words) so magnetic disturbance is visible.
    private fun configureCompassChannel(channel: EventChannel) {
        channel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                val sensorManager =
                    getSystemService(Context.SENSOR_SERVICE) as SensorManager
                val sensor = sensorManager.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
                if (sensor == null || events == null) {
                    events?.error("COMPASS_UNAVAILABLE", "no rotation vector sensor", null)
                    return
                }
                val args = arguments as? Map<*, *>
                val lat = (args?.get("latitude") as? Number)?.toDouble()
                val lon = (args?.get("longitude") as? Number)?.toDouble()
                val listener = object : SensorEventListener {
                    override fun onSensorChanged(event: SensorEvent) {
                        compassAccuracy = event.accuracy
                        val rotationMatrix = FloatArray(9)
                        SensorManager.getRotationMatrixFromVector(rotationMatrix, event.values)
                        val orientation = FloatArray(3)
                        SensorManager.getOrientation(rotationMatrix, orientation)
                        var heading = Math.toDegrees(orientation[0].toDouble())
                        var trueNorth = false
                        if (lat != null && lon != null) {
                            val declination = GeomagneticField(
                                lat.toFloat(),
                                lon.toFloat(),
                                0f,
                                System.currentTimeMillis(),
                            ).declination.toDouble()
                            heading += declination
                            trueNorth = true
                        }
                        heading = (heading + 360.0) % 360.0
                        val payload = mapOf(
                            "headingDeg" to heading,
                            "trueNorth" to trueNorth,
                            "accuracy" to accuracyName(compassAccuracy),
                        )
                        mainHandler.post {
                            try {
                                events.success(payload)
                            } catch (_: Throwable) {
                                // Listener went away mid-event.
                            }
                        }
                    }

                    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {
                        compassAccuracy = accuracy
                    }
                }
                compassListener = listener
                sensorManager.registerListener(listener, sensor, SensorManager.SENSOR_DELAY_UI)
            }

            override fun onCancel(arguments: Any?) {
                val sensorManager =
                    getSystemService(Context.SENSOR_SERVICE) as SensorManager
                compassListener?.let { sensorManager.unregisterListener(it) }
                compassListener = null
            }
        })
    }

    private fun accuracyName(accuracy: Int): String {
        return when (accuracy) {
            SensorManager.SENSOR_STATUS_UNRELIABLE -> "unreliable"
            SensorManager.SENSOR_STATUS_ACCURACY_LOW -> "low"
            SensorManager.SENSOR_STATUS_ACCURACY_MEDIUM -> "medium"
            SensorManager.SENSOR_STATUS_ACCURACY_HIGH -> "high"
            else -> "unknown"
        }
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
                            // True only when the facade actually loaded
                            // a Piper engine library; while none is
                            // bundled the Dart side falls back to
                            // flutter_tts and never claims Piper.
                            "piper" to status.piper,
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
                    // Callers that pass explicit generation parameters
                    // (the chat screen) get them honored; callers that
                    // pass none (the voice sheet's one-shot answers) keep
                    // the short-answer default of the native facade.
                    val maxTokens = call.argument<Int>("maxTokens") ?: 256
                    val temperature = call.argument<Double>("temperature")?.toFloat() ?: 0.3f
                    try {
                        result.success(NativeAi.chat(prompt, maxTokens, temperature))
                    } catch (error: NativeAiException) {
                        result.error(error.code, error.message, null)
                    } catch (error: Throwable) {
                        result.error("LLM_FAILED", error.message, null)
                    }
                }
                "chatStreamStart" -> {
                    val prompt = call.argument<String>("prompt") ?: ""
                    val maxTokens = call.argument<Int>("maxTokens") ?: 256
                    val temperature = call.argument<Double>("temperature")?.toFloat() ?: 0.3f
                    if (!chatRunning.compareAndSet(false, true)) {
                        result.error("CHAT_BUSY", "A chat generation is already running", null)
                    } else {
                        chatExecutor.execute {
                            try {
                                val full = NativeAi.chatStream(prompt, maxTokens, temperature) { piece ->
                                    emitChatEvent(mapOf("type" to "token", "text" to piece))
                                }
                                emitChatEvent(
                                    mapOf(
                                        "type" to "done",
                                        "text" to full,
                                        "stopped" to NativeAi.chatWasStopped,
                                    ),
                                )
                            } catch (error: NativeAiException) {
                                emitChatEvent(
                                    mapOf(
                                        "type" to "error",
                                        "code" to error.code,
                                        "message" to (error.message ?: "chat failed"),
                                    ),
                                )
                            } catch (error: Throwable) {
                                emitChatEvent(
                                    mapOf(
                                        "type" to "error",
                                        "code" to "LLM_FAILED",
                                        "message" to (error.message ?: "chat failed"),
                                    ),
                                )
                            } finally {
                                chatRunning.set(false)
                            }
                        }
                        result.success(true)
                    }
                }
                "chatStop" -> {
                    NativeAi.requestChatStop()
                    result.success(null)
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
                "loadTts" -> {
                    val voicePath = call.argument<String>("voicePath")
                    if (voicePath.isNullOrEmpty()) {
                        result.error("TTS_LOAD_FAILED", "voicePath is required", null)
                        return@setMethodCallHandler
                    }
                    // The Piper engine needs its espeak-ng data as real
                    // files; extract the bundled assets once and publish
                    // the path via ESPEAK_DATA_PATH before loading.
                    PiperData.ensureReady(applicationContext)
                    val error = NativeAi.loadTts(voicePath)
                    if (error == null) {
                        result.success(null)
                    } else {
                        val code = if (error == "NATIVE_UNAVAILABLE") error else "TTS_LOAD_FAILED"
                        result.error(code, error, null)
                    }
                }
                "synthesize" -> {
                    val text = call.argument<String>("text") ?: ""
                    val outputPath = call.argument<String>("outputPath") ?: ""
                    val lengthScale = call.argument<Double>("lengthScale")?.toFloat() ?: 1.0f
                    if (outputPath.isEmpty()) {
                        result.error("TTS_FAILED", "outputPath is required", null)
                        return@setMethodCallHandler
                    }
                    // Synthesis is CPU-heavy: run it on the TTS executor
                    // and post the result back to the main thread.
                    ttsExecutor.execute {
                        try {
                            val path = NativeAi.synthesize(text, outputPath, lengthScale)
                            mainHandler.post { result.success(path) }
                        } catch (error: NativeAiException) {
                            mainHandler.post { result.error(error.code, error.message, null) }
                        } catch (error: Throwable) {
                            mainHandler.post { result.error("TTS_FAILED", error.message, null) }
                        }
                    }
                }
                "unloadTts" -> {
                    NativeAi.unloadTts()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun configureAiChatEvents(channel: EventChannel) {
        channel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                chatEventSink = events
            }

            override fun onCancel(arguments: Any?) {
                chatEventSink = null
                // Nobody is listening anymore: do not keep generating.
                NativeAi.requestChatStop()
            }
        })
    }

    private fun emitChatEvent(event: Map<String, Any>) {
        mainHandler.post {
            try {
                chatEventSink?.success(event)
            } catch (_: Throwable) {
                // The Dart side went away mid-generation; the generation
                // itself is unaffected and finishes (or is stopped) via
                // the normal paths.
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

    /**
     * Playback channel for synthesized Piper speech. It gets its own
     * [AudioPlayerController] (own MediaPlayer) so TTS playback and the
     * Mushaf player never steal each other's completion events; the
     * method surface mirrors the Mushaf audio channel exactly because
     * the Dart side drives both through the same playback backend.
     */
    private fun configureTtsAudioChannel(channel: MethodChannel) {
        val controller = AudioPlayerController(channel)
        ttsAudioPlayer = controller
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

    private fun configureRecorderChannel(channel: MethodChannel) {
        val controller = AudioRecorderController(this)
        audioRecorder = controller
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "hasPermission" -> result.success(controller.hasPermission())
                "requestPermission" -> {
                    when {
                        controller.hasPermission() -> result.success(true)
                        pendingPermissionResult != null -> result.success(false)
                        else -> {
                            pendingPermissionResult = result
                            ActivityCompat.requestPermissions(
                                this,
                                arrayOf(Manifest.permission.RECORD_AUDIO),
                                REQUEST_RECORD_AUDIO,
                            )
                        }
                    }
                }
                "record" -> {
                    val path = call.argument<String>("path")
                    if (path.isNullOrEmpty()) {
                        result.error("RECORD_FAILED", "path is required", null)
                    } else {
                        controller.record(
                            result,
                            path,
                            maxDurationMs = call.argument<Number>("maxDurationMs")?.toLong() ?: 30_000L,
                            silenceStopMs = call.argument<Number>("silenceStopMs")?.toLong() ?: 2_500L,
                            noSpeechTimeoutMs = call.argument<Number>("noSpeechTimeoutMs")?.toLong() ?: 8_000L,
                        )
                    }
                }
                "stopRecording" -> {
                    controller.stop()
                    result.success(null)
                }
                "cancelRecording" -> {
                    controller.cancel()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQUEST_RECORD_AUDIO) {
            val granted = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            pendingPermissionResult?.success(granted)
            pendingPermissionResult = null
        }
        if (requestCode == REQUEST_LOCATION) {
            val granted = grantResults.any {
                it == PackageManager.PERMISSION_GRANTED
            }
            pendingLocationPermissionResult?.success(granted)
            pendingLocationPermissionResult = null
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
        compassListener?.let {
            val sensorManager =
                getSystemService(Context.SENSOR_SERVICE) as SensorManager
            sensorManager.unregisterListener(it)
        }
        compassListener = null
        audioRecorder?.cancel()
        audioRecorder = null
        audioPlayer?.release()
        audioPlayer = null
        ttsAudioPlayer?.release()
        ttsAudioPlayer = null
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
