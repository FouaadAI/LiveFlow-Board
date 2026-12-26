package com.fouaadai.liveflow

import org.json.JSONObject

/**
 * JNI facade for the native AI runtime.
 *
 * `libliveflow_ai.so` (this module) dlopens `libliveflow_llama.so` and
 * `libliveflow_whisper.so` built by the `:native_llama` and `:native_whisper`
 * modules. Piper TTS is not bundled; callers get an honest
 * `NATIVE_UNAVAILABLE` error and fall back to `flutter_tts`.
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
    private external fun nativeUnloadLlm()
    private external fun nativeLoadStt(modelPath: String): String?
    private external fun nativeTranscribe(audioPath: String, language: String): String?
    private external fun nativeUnloadStt()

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

    private fun lastError(): String = try {
        nativeLastError().ifEmpty { "UNKNOWN_NATIVE_ERROR" }
    } catch (_: Throwable) {
        "UNKNOWN_NATIVE_ERROR"
    }
}

class NativeAiException(val code: String, message: String) : Exception(message)
