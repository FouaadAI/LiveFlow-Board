package com.fouaadai.liveflow

import android.media.MediaPlayer
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodChannel

/**
 * MediaPlayer wrapper for local file playback, used by the Mushaf
 * audio player and by the TTS playback channel (one instance per
 * channel, so their completion events never mix). Local files only;
 * the Dart side resolves paths and verifies SHA-256 hashes before
 * calling [play] where the content requires it.
 */
class AudioPlayerController(private val channel: MethodChannel) {
    private var player: MediaPlayer? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    fun play(path: String) {
        release()
        val mp = MediaPlayer()
        try {
            mp.setDataSource(path)
            mp.setOnCompletionListener {
                mainHandler.post { channel.invokeMethod("completed", null) }
            }
            mp.setOnErrorListener { _, what, extra ->
                mainHandler.post {
                    channel.invokeMethod(
                        "error",
                        mapOf("message" to "MEDIA_ERROR($what,$extra)"),
                    )
                }
                release()
                true
            }
            mp.prepare()
            mp.start()
            player = mp
        } catch (error: Exception) {
            try {
                mp.release()
            } catch (_: Exception) {
            }
            throw error
        }
    }

    fun pause() {
        val mp = player ?: return
        if (mp.isPlaying) mp.pause()
    }

    fun resume() {
        val mp = player ?: return
        if (!mp.isPlaying) mp.start()
    }

    fun stop() {
        release()
    }

    fun seek(positionMs: Int) {
        val mp = player ?: return
        val clamped = positionMs.coerceAtLeast(0)
        mp.seekTo(clamped)
    }

    fun positionMs(): Int = try {
        player?.currentPosition ?: 0
    } catch (_: Exception) {
        0
    }

    fun durationMs(): Int = try {
        player?.duration?.takeIf { it > 0 } ?: 0
    } catch (_: Exception) {
        0
    }

    fun release() {
        val mp = player
        player = null
        if (mp != null) {
            try {
                mp.stop()
            } catch (_: Exception) {
            }
            try {
                mp.release()
            } catch (_: Exception) {
            }
        }
    }
}
