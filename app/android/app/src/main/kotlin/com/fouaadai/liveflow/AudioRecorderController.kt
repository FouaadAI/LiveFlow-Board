package com.fouaadai.liveflow

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Handler
import android.os.Looper
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import kotlin.math.abs

/**
 * Microphone recorder for the local Whisper STT path: writes a
 * 16 kHz mono PCM16 WAV (exactly what the whisper.cpp WAV reader
 * consumes) and completes the pending `record` channel call when
 * recording ends.
 *
 * Recording ends on [stop], on [cancel], after `silenceStopMs` of
 * quiet following speech, after `noSpeechTimeoutMs` without any
 * speech, or at `maxDurationMs` — whichever comes first.
 */
class AudioRecorderController(private val context: Context) {
    companion object {
        private const val SAMPLE_RATE = 16000

        /** Peak int16 amplitude that counts as speech (about −35 dBFS;
         * quiet takes are amplified later by the Dart-side AGC). */
        private const val SILENCE_THRESHOLD = 600
    }

    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    private var stopRequested = false

    @Volatile
    private var cancelRequested = false

    @Volatile
    var isRecording = false
        private set

    private var pendingResult: MethodChannel.Result? = null

    fun hasPermission(): Boolean =
        ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED

    fun record(
        result: MethodChannel.Result,
        path: String,
        maxDurationMs: Long,
        silenceStopMs: Long,
        noSpeechTimeoutMs: Long,
    ) {
        if (isRecording) {
            result.error("RECORD_FAILED", "A recording is already running", null)
            return
        }
        val minBuffer = AudioRecord.getMinBufferSize(
            SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
        )
        if (minBuffer <= 0) {
            result.error("RECORD_FAILED", "AudioRecord buffer unavailable", null)
            return
        }
        val bufferSize = maxOf(minBuffer * 2, SAMPLE_RATE)
        val recorder = try {
            createRecorder(MediaRecorder.AudioSource.VOICE_RECOGNITION, bufferSize)
                ?: createRecorder(MediaRecorder.AudioSource.MIC, bufferSize)
        } catch (error: SecurityException) {
            result.error("RECORD_PERMISSION", "Microphone permission missing", null)
            return
        } catch (error: Throwable) {
            result.error("RECORD_FAILED", error.message ?: "recorder init failed", null)
            return
        }
        if (recorder == null) {
            result.error("RECORD_FAILED", "AudioRecord init failed", null)
            return
        }
        val file = File(path)
        try {
            file.parentFile?.mkdirs()
        } catch (_: Throwable) {
            // The write below surfaces the real error.
        }
        stopRequested = false
        cancelRequested = false
        isRecording = true
        pendingResult = result
        Thread {
            runRecording(recorder, file, maxDurationMs, silenceStopMs, noSpeechTimeoutMs)
        }.start()
    }

    private fun createRecorder(source: Int, bufferSize: Int): AudioRecord? {
        val recorder = AudioRecord(
            source,
            SAMPLE_RATE,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
            bufferSize,
        )
        if (recorder.state != AudioRecord.STATE_INITIALIZED) {
            recorder.release()
            return null
        }
        return recorder
    }

    /** Ends the recording; the pending call completes with the path. */
    fun stop() {
        stopRequested = true
    }

    /** Ends the recording and discards it; the pending call completes
     * with null. */
    fun cancel() {
        cancelRequested = true
        stopRequested = true
    }

    private fun runRecording(
        recorder: AudioRecord,
        file: File,
        maxDurationMs: Long,
        silenceStopMs: Long,
        noSpeechTimeoutMs: Long,
    ) {
        var failure: String? = null
        var dataBytes = 0L
        try {
            FileOutputStream(file).use { out ->
                // Placeholder header; patched with the real sizes at the end.
                out.write(ByteArray(44))
                recorder.startRecording()
                val buffer = ShortArray(1024)
                val bytes = ByteArray(buffer.size * 2)
                val startNs = System.nanoTime()
                var lastLoudNs = startNs
                var heardSpeech = false
                while (!stopRequested) {
                    val read = recorder.read(buffer, 0, buffer.size)
                    if (read <= 0) break
                    var peak = 0
                    for (i in 0 until read) {
                        val value = buffer[i].toInt()
                        bytes[i * 2] = (value and 0xFF).toByte()
                        bytes[i * 2 + 1] = ((value shr 8) and 0xFF).toByte()
                        val magnitude = abs(value)
                        if (magnitude > peak) peak = magnitude
                    }
                    out.write(bytes, 0, read * 2)
                    dataBytes += read * 2L
                    val nowNs = System.nanoTime()
                    val elapsedMs = (nowNs - startNs) / 1_000_000
                    if (peak >= SILENCE_THRESHOLD) {
                        heardSpeech = true
                        lastLoudNs = nowNs
                    }
                    if (elapsedMs >= maxDurationMs) break
                    if (heardSpeech && (nowNs - lastLoudNs) / 1_000_000 >= silenceStopMs) break
                    if (!heardSpeech && elapsedMs >= noSpeechTimeoutMs) break
                }
            }
        } catch (error: Throwable) {
            failure = error.message ?: "recording failed"
        } finally {
            try {
                recorder.stop()
            } catch (_: Throwable) {
            }
            recorder.release()
        }
        if (failure == null && !cancelRequested) {
            try {
                writeWavHeader(file, dataBytes)
            } catch (error: Throwable) {
                failure = error.message ?: "wav header failed"
            }
        }
        val cancelled = cancelRequested
        if (cancelled) {
            try {
                file.delete()
            } catch (_: Throwable) {
            }
        }
        isRecording = false
        val result = pendingResult
        pendingResult = null
        mainHandler.post {
            if (result == null) return@post
            when {
                cancelled -> result.success(null)
                failure != null -> result.error("RECORD_FAILED", failure, null)
                else -> result.success(file.absolutePath)
            }
        }
    }

    /** Writes the canonical 44-byte PCM WAV header for [dataBytes] of
     * 16 kHz mono PCM16 audio. */
    private fun writeWavHeader(file: File, dataBytes: Long) {
        val header = ByteArray(44)
        fun putAscii(offset: Int, text: String) {
            for (i in text.indices) header[offset + i] = text[i].code.toByte()
        }
        fun putInt(offset: Int, value: Long) {
            for (i in 0 until 4) header[offset + i] = ((value shr (8 * i)) and 0xFF).toByte()
        }
        fun putShort(offset: Int, value: Int) {
            header[offset] = (value and 0xFF).toByte()
            header[offset + 1] = ((value shr 8) and 0xFF).toByte()
        }
        putAscii(0, "RIFF")
        putInt(4, 36 + dataBytes)
        putAscii(8, "WAVE")
        putAscii(12, "fmt ")
        putInt(16, 16)
        putShort(20, 1) // PCM
        putShort(22, 1) // mono
        putInt(24, SAMPLE_RATE.toLong())
        putInt(28, SAMPLE_RATE * 2L) // byte rate
        putShort(32, 2) // block align
        putShort(34, 16) // bits per sample
        putAscii(36, "data")
        putInt(40, dataBytes)
        RandomAccessFile(file, "rw").use { raf ->
            raf.seek(0)
            raf.write(header)
        }
    }
}
