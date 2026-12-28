package com.fouaadai.liveflow

import org.json.JSONObject

/**
 * JNI facade for the native AI runtime.
 *
 * `libliveflow_ai.so` (this module) dlopens `libliveflow_llama.so`,
 * `libliveflow_whisper.so` and `libliveflow_piper.so` built by the
 * `:native_llama` and `:native_whisper` modules (a Piper engine module
 * follows the same pattern). While no Piper engine library is bundled,
 * the TTS entry points report an honest `NATIVE_UNAVAILABLE` error and
 * callers fall back to `flutter_tts`.
 */
object NativeAi {
    private val loaded: Boolean = try {
        System.loadLibrary("liveflow_ai")
        true
    } catch (_: UnsatisfiedLinkError) {
        false
    }

    val available: Boolean get() = loaded

    private external fun nativeRuntimeStatus(): String
    private external fun nativeLastError(): String
    private external fun nativeLoadLlm(modelPath: String, nCtx: Int, nThreads: Int): String?
    private external fun nativeChat(prompt: String, maxTokens: Int, temperature: Float): String?
    private external fun nativeChatStream(prompt: String, maxTokens: Int, temperature: Float, listener: ChatPieceListener): String?
    private external fun nativeRequestChatStop()
    private external fun nativeUnloadLlm()
    private external fun nativeLoadStt(modelPath: String): String?
    private external fun nativeTranscribe(audioPath: String, language: String): String?
    private external fun nativeUnloadStt()
    private external fun nativeLoadTts(voicePath: String): String?
    private external fun nativeSynthesize(text: String, outputPath: String, lengthScale: Float): String?
    private external fun nativeUnloadTts()

    data class Status(val llama: Boolean, val whisper: Boolean, val piper: Boolean)

    fun status(): Status {
        if (!loaded) return Status(false, false, false)
        return try {
            val json = JSONObject(nativeRuntimeStatus())
            Status(
                llama = json.optBoolean("llama", false),
                whisper = json.optBoolean("whisper", false),
                piper = json.optBoolean("piper", false),
            )
        } catch (_: Throwable) {
            Status(false, false, false)
        }
    }

    private fun defaultThreads(): Int =
        Runtime.getRuntime().availableProcessors().coerceIn(2, 4)

    /** Returns null on success, otherwise an error code/message. */
    fun loadLlm(modelPath: String, ctx: Int): String? {
        if (!loaded) return "NATIVE_UNAVAILABLE"
        return try {
            nativeLoadLlm(modelPath, ctx, defaultThreads())
        } catch (error: Throwable) {
            "LLM_LOAD_FAILED: ${error.message}"
        }
    }

    /** Returns the generated text or throws [NativeAiException]. */
    fun chat(prompt: String, maxTokens: Int = 256, temperature: Float = 0.3f): String {
        if (!loaded) throw NativeAiException("NATIVE_UNAVAILABLE", "Native AI runtime is not bundled in this build")
        val result = try {
            nativeChat(prompt, maxTokens, temperature)
        } catch (error: Throwable) {
            throw NativeAiException("LLM_FAILED", error.message ?: "chat failed")
        }
        return result ?: throw NativeAiException("LLM_FAILED", lastError())
    }

    /** Receives generated text pieces during [chatStream]. */
    fun interface ChatPieceListener {
        fun onPiece(text: String)
    }

    @Volatile
    private var stopRequested = false

    /** Whether [requestChatStop] was called during the current/last
     *  streaming generation. Reset at the start of every [chatStream]. */
    val chatWasStopped: Boolean get() = stopRequested

    /**
     * Streaming variant of [chat]: [onPiece] receives UTF-8-complete text
     * pieces as they are generated (on the calling thread — callers must
     * hop threads before touching UI), and the full text is returned at
     * the end. Must be called on a background thread.
     *
     * If the bundled llama build predates the streaming entry point, this
     * falls back to the blocking [chat] and delivers the whole answer as
     * a single piece — the answer is real, just not incremental.
     */
    fun chatStream(prompt: String, maxTokens: Int, temperature: Float, onPiece: (String) -> Unit): String {
        if (!loaded) throw NativeAiException("NATIVE_UNAVAILABLE", "Native AI runtime is not bundled in this build")
        stopRequested = false
        val listener = ChatPieceListener { text -> onPiece(text) }
        val result = try {
            nativeChatStream(prompt, maxTokens, temperature, listener)
        } catch (error: UnsatisfiedLinkError) {
            // The shim itself predates streaming: same fallback as below.
            val full = chat(prompt, maxTokens, temperature)
            if (full.isNotEmpty()) onPiece(full)
            return full
        } catch (error: Throwable) {
            throw NativeAiException("LLM_FAILED", error.message ?: "chat failed")
        }
        if (result != null) return result
        val error = lastError()
        if (error == "STREAM_UNAVAILABLE") {
            val full = chat(prompt, maxTokens, temperature)
            if (full.isNotEmpty()) onPiece(full)
            return full
        }
        throw NativeAiException("LLM_FAILED", error)
    }

    /** Asks a running streaming generation to stop at the next token. */
    fun requestChatStop() {
        stopRequested = true
        if (!loaded) return
        try {
            nativeRequestChatStop()
        } catch (_: Throwable) {
        }
    }

    fun unloadLlm() {
        if (!loaded) return
        try {
            nativeUnloadLlm()
        } catch (_: Throwable) {
        }
    }

    fun loadStt(modelPath: String): String? {
        if (!loaded) return "NATIVE_UNAVAILABLE"
        return try {
            nativeLoadStt(modelPath)
        } catch (error: Throwable) {
            "STT_LOAD_FAILED: ${error.message}"
        }
    }

    fun transcribe(audioPath: String, language: String): String {
        if (!loaded) throw NativeAiException("NATIVE_UNAVAILABLE", "Native AI runtime is not bundled in this build")
        val result = try {
            nativeTranscribe(audioPath, language)
        } catch (error: Throwable) {
            throw NativeAiException("STT_FAILED", error.message ?: "transcription failed")
        }
        return result ?: throw NativeAiException("STT_FAILED", lastError())
    }

    fun unloadStt() {
        if (!loaded) return
        try {
            nativeUnloadStt()
        } catch (_: Throwable) {
        }
    }

    /** Returns null on success, otherwise an error code/message. */
    fun loadTts(voicePath: String): String? {
        if (!loaded) return "NATIVE_UNAVAILABLE"
        return try {
            nativeLoadTts(voicePath)
        } catch (error: Throwable) {
            "TTS_LOAD_FAILED: ${error.message}"
        }
    }

    /**
     * Synthesizes [text] with the loaded Piper voice into a WAV file at
     * [outputPath] and returns the path. [lengthScale] is Piper's
     * duration scale (above 1 = slower). Must be called on a background
     * thread — synthesis is CPU-heavy.
     */
    fun synthesize(text: String, outputPath: String, lengthScale: Float): String {
        if (!loaded) throw NativeAiException("NATIVE_UNAVAILABLE", "Native AI runtime is not bundled in this build")
        val result = try {
            nativeSynthesize(text, outputPath, lengthScale)
        } catch (error: Throwable) {
            throw NativeAiException("TTS_FAILED", error.message ?: "synthesis failed")
        }
        return result ?: throw NativeAiException("TTS_FAILED", lastError())
    }

    fun unloadTts() {
        if (!loaded) return
        try {
            nativeUnloadTts()
        } catch (_: Throwable) {
        }
    }

    private fun lastError(): String = try {
        nativeLastError().ifEmpty { "UNKNOWN_NATIVE_ERROR" }
    } catch (_: Throwable) {
        "UNKNOWN_NATIVE_ERROR"
    }
}

class NativeAiException(val code: String, message: String) : Exception(message)
