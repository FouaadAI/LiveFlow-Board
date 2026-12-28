#include <dlfcn.h>
#include <jni.h>

#include <cstdio>
#include <cstring>
#include <mutex>
#include <string>

namespace {

using load_fn = int (*)(const char *, int, int, char *, int);
using chat_fn = int (*)(const char *, int, float, char *, int, char *, int);
using piece_callback_fn = void (*)(const char *, void *);
using chat_stream_fn = int (*)(const char *, int, float, piece_callback_fn, void *, char *, int, char *, int);
using request_stop_fn = void (*)(void);
using unload_fn = void (*)(void);
using loaded_fn = int (*)(void);

using stt_load_fn = int (*)(const char *, char *, int);
using stt_transcribe_fn = int (*)(const char *, const char *, char *, int, char *, int);

using tts_load_fn = int (*)(const char *, char *, int);
using tts_synthesize_fn = int (*)(const char *, const char *, float, char *, int);

std::mutex g_mutex;
void * g_llama_handle = nullptr;
void * g_whisper_handle = nullptr;
void * g_piper_handle = nullptr;
load_fn g_llama_load = nullptr;
chat_fn g_llama_chat = nullptr;
chat_stream_fn g_llama_chat_stream = nullptr;
request_stop_fn g_llama_request_stop = nullptr;
unload_fn g_llama_unload = nullptr;
loaded_fn g_llama_loaded = nullptr;
stt_load_fn g_whisper_load = nullptr;
stt_transcribe_fn g_whisper_transcribe = nullptr;
unload_fn g_whisper_unload = nullptr;
loaded_fn g_whisper_loaded = nullptr;
tts_load_fn g_piper_load = nullptr;
tts_synthesize_fn g_piper_synthesize = nullptr;
unload_fn g_piper_unload = nullptr;
loaded_fn g_piper_loaded = nullptr;
std::string g_last_error;

void ensure_loaded() {
    if (g_llama_handle == nullptr) {
        g_llama_handle = dlopen("libliveflow_llama.so", RTLD_NOW | RTLD_LOCAL);
        if (g_llama_handle != nullptr) {
            g_llama_load = reinterpret_cast<load_fn>(dlsym(g_llama_handle, "lf_llama_load"));
            g_llama_chat = reinterpret_cast<chat_fn>(dlsym(g_llama_handle, "lf_llama_chat"));
            // Streaming + stop are optional symbols: an older llama build
            // without them still serves the blocking chat, and the Kotlin
            // side falls back to it when streaming is unavailable.
            g_llama_chat_stream = reinterpret_cast<chat_stream_fn>(dlsym(g_llama_handle, "lf_llama_chat_stream"));
            g_llama_request_stop = reinterpret_cast<request_stop_fn>(dlsym(g_llama_handle, "lf_llama_request_stop"));
            g_llama_unload = reinterpret_cast<unload_fn>(dlsym(g_llama_handle, "lf_llama_unload"));
            g_llama_loaded = reinterpret_cast<loaded_fn>(dlsym(g_llama_handle, "lf_llama_loaded"));
            if (g_llama_load == nullptr || g_llama_chat == nullptr || g_llama_unload == nullptr || g_llama_loaded == nullptr) {
                dlclose(g_llama_handle);
                g_llama_handle = nullptr;
            }
        }
    }
    if (g_whisper_handle == nullptr) {
        g_whisper_handle = dlopen("libliveflow_whisper.so", RTLD_NOW | RTLD_LOCAL);
        if (g_whisper_handle != nullptr) {
            g_whisper_load = reinterpret_cast<stt_load_fn>(dlsym(g_whisper_handle, "lf_whisper_load"));
            g_whisper_transcribe = reinterpret_cast<stt_transcribe_fn>(dlsym(g_whisper_handle, "lf_whisper_transcribe"));
            g_whisper_unload = reinterpret_cast<unload_fn>(dlsym(g_whisper_handle, "lf_whisper_unload"));
            g_whisper_loaded = reinterpret_cast<loaded_fn>(dlsym(g_whisper_handle, "lf_whisper_loaded"));
            if (g_whisper_load == nullptr || g_whisper_transcribe == nullptr || g_whisper_unload == nullptr || g_whisper_loaded == nullptr) {
                dlclose(g_whisper_handle);
                g_whisper_handle = nullptr;
            }
        }
    }
    if (g_piper_handle == nullptr) {
        g_piper_handle = dlopen("libliveflow_piper.so", RTLD_NOW | RTLD_LOCAL);
        if (g_piper_handle != nullptr) {
            g_piper_load = reinterpret_cast<tts_load_fn>(dlsym(g_piper_handle, "lf_piper_load"));
            g_piper_synthesize = reinterpret_cast<tts_synthesize_fn>(dlsym(g_piper_handle, "lf_piper_synthesize"));
            g_piper_unload = reinterpret_cast<unload_fn>(dlsym(g_piper_handle, "lf_piper_unload"));
            g_piper_loaded = reinterpret_cast<loaded_fn>(dlsym(g_piper_handle, "lf_piper_loaded"));
            if (g_piper_load == nullptr || g_piper_synthesize == nullptr || g_piper_unload == nullptr || g_piper_loaded == nullptr) {
                dlclose(g_piper_handle);
                g_piper_handle = nullptr;
            }
        }
    }
}

std::string jstring_to_string(JNIEnv * env, jstring value) {
    if (value == nullptr) return std::string();
    const char * chars = env->GetStringUTFChars(value, nullptr);
    if (chars == nullptr) return std::string();
    std::string result(chars);
    env->ReleaseStringUTFChars(value, chars);
    return result;
}

jstring string_to_jstring(JNIEnv * env, const std::string & value) {
    return env->NewStringUTF(value.c_str());
}

// Largest prefix end (>= from, <= text.size()) that does not cut a UTF-8
// sequence in half. Token pieces may split multi-byte characters, so the
// streaming bridge forwards only complete prefixes to Java and holds the
// incomplete tail back for the next piece.
size_t utf8_complete_prefix(const std::string & text, size_t from) {
    const size_t n = text.size();
    if (n <= from) return n;
    size_t i = n;
    int cont = 0;
    while (i > from && cont < 4) {
        const unsigned char c = static_cast<unsigned char>(text[i - 1]);
        if (c >= 0x80 && c < 0xC0) {
            cont++;
            i--;
        } else {
            break;
        }
    }
    if (cont == 0) {
        const unsigned char last = static_cast<unsigned char>(text[n - 1]);
        return last >= 0xC0 ? n - 1 : n;
    }
    if (i == from) return n;
    const unsigned char lead = static_cast<unsigned char>(text[i - 1]);
    int expected = 0;
    if (lead >= 0xC0 && lead < 0xE0) {
        expected = 1;
    } else if (lead >= 0xE0 && lead < 0xF0) {
        expected = 2;
    } else if (lead >= 0xF0) {
        expected = 3;
    }
    if (expected > cont) return i - 1;
    return n;
}

struct StreamBridge {
    JavaVM * vm = nullptr;
    jobject listener = nullptr;
    jmethodID on_piece = nullptr;
    std::string accumulated;
    size_t sent = 0;
};

void stream_piece_trampoline(const char * piece, void * user_data) {
    auto * bridge = static_cast<StreamBridge *>(user_data);
    if (bridge == nullptr || piece == nullptr || bridge->listener == nullptr) return;
    bridge->accumulated += piece;
    const size_t ready = utf8_complete_prefix(bridge->accumulated, bridge->sent);
    if (ready <= bridge->sent) return;
    const std::string chunk = bridge->accumulated.substr(bridge->sent, ready - bridge->sent);
    bridge->sent = ready;
    JNIEnv * env = nullptr;
    bool attached = false;
    if (bridge->vm->GetEnv(reinterpret_cast<void **>(&env), JNI_VERSION_1_6) != JNI_OK || env == nullptr) {
        if (bridge->vm->AttachCurrentThread(&env, nullptr) != JNI_OK) return;
        attached = true;
    }
    jstring text = env->NewStringUTF(chunk.c_str());
    if (text != nullptr) {
        env->CallVoidMethod(bridge->listener, bridge->on_piece, text);
        env->DeleteLocalRef(text);
    }
    if (env->ExceptionCheck()) env->ExceptionClear();
    if (attached) bridge->vm->DetachCurrentThread();
}

} // namespace

extern "C" {

JNIEXPORT jstring JNICALL Java_com_fouaadai_liveflow_NativeAi_nativeRuntimeStatus(JNIEnv * env, jobject) {
    std::lock_guard<std::mutex> lock(g_mutex);
    ensure_loaded();
    const bool llama = g_llama_handle != nullptr;
    const bool whisper = g_whisper_handle != nullptr;
    const bool piper = g_piper_handle != nullptr;
    char buffer[160];
    std::snprintf(buffer, sizeof(buffer), "{\"llama\":%s,\"whisper\":%s,\"piper\":%s}",
                  llama ? "true" : "false", whisper ? "true" : "false",
                  piper ? "true" : "false");
    return string_to_jstring(env, buffer);
}

JNIEXPORT jstring JNICALL Java_com_fouaadai_liveflow_NativeAi_nativeLastError(JNIEnv * env, jobject) {
    std::lock_guard<std::mutex> lock(g_mutex);
    return string_to_jstring(env, g_last_error);
}

JNIEXPORT jstring JNICALL Java_com_fouaadai_liveflow_NativeAi_nativeLoadLlm(JNIEnv * env, jobject, jstring model_path, jint n_ctx, jint n_threads) {
    std::lock_guard<std::mutex> lock(g_mutex);
    ensure_loaded();
    if (g_llama_load == nullptr) {
        g_last_error = "LLAMA_LIBRARY_UNAVAILABLE";
        return string_to_jstring(env, g_last_error);
    }
    const std::string path = jstring_to_string(env, model_path);
    char err[256];
    err[0] = '\0';
    const int rc = g_llama_load(path.c_str(), static_cast<int>(n_ctx), static_cast<int>(n_threads), err, sizeof(err));
    if (rc != 0) {
        g_last_error = err[0] != '\0' ? err : "MODEL_LOAD_FAILED";
        return string_to_jstring(env, g_last_error);
    }
    g_last_error.clear();
    return nullptr;
}

JNIEXPORT jstring JNICALL Java_com_fouaadai_liveflow_NativeAi_nativeChat(JNIEnv * env, jobject, jstring prompt, jint max_tokens, jfloat temperature) {
    std::lock_guard<std::mutex> lock(g_mutex);
    ensure_loaded();
    if (g_llama_chat == nullptr) {
        g_last_error = "LLAMA_LIBRARY_UNAVAILABLE";
        return nullptr;
    }
    const std::string text = jstring_to_string(env, prompt);
    const int out_capacity = 16 * 1024;
    std::string out(static_cast<size_t>(out_capacity), '\0');
    char err[256];
    err[0] = '\0';
    const int rc = g_llama_chat(text.c_str(), static_cast<int>(max_tokens), static_cast<float>(temperature), out.data(), out_capacity, err, sizeof(err));
    if (rc < 0) {
        g_last_error = err[0] != '\0' ? err : "GENERATION_FAILED";
        return nullptr;
    }
    out.resize(static_cast<size_t>(rc));
    g_last_error.clear();
    return string_to_jstring(env, out);
}

JNIEXPORT jstring JNICALL Java_com_fouaadai_liveflow_NativeAi_nativeChatStream(JNIEnv * env, jobject, jstring prompt, jint max_tokens, jfloat temperature, jobject listener) {
    {
        std::lock_guard<std::mutex> lock(g_mutex);
        ensure_loaded();
    }
    if (g_llama_chat_stream == nullptr) {
        g_last_error = "STREAM_UNAVAILABLE";
        return nullptr;
    }
    const std::string text = jstring_to_string(env, prompt);
    JavaVM * vm = nullptr;
    env->GetJavaVM(&vm);
    StreamBridge bridge;
    bridge.vm = vm;
    bridge.listener = env->NewGlobalRef(listener);
    if (bridge.listener != nullptr) {
        jclass listener_class = env->GetObjectClass(listener);
        bridge.on_piece = env->GetMethodID(listener_class, "onPiece", "(Ljava/lang/String;)V");
        env->DeleteLocalRef(listener_class);
        if (bridge.on_piece == nullptr) {
            env->ExceptionClear();
            env->DeleteGlobalRef(bridge.listener);
            bridge.listener = nullptr;
        }
    }
    const int out_capacity = 16 * 1024;
    std::string out(static_cast<size_t>(out_capacity), '\0');
    char err[256];
    err[0] = '\0';
    piece_callback_fn callback = bridge.listener != nullptr ? &stream_piece_trampoline : nullptr;
    const int rc = g_llama_chat_stream(text.c_str(), static_cast<int>(max_tokens), static_cast<float>(temperature), callback, &bridge, out.data(), out_capacity, err, sizeof(err));
    // Flush the tail the UTF-8 guard held back (the answer's last bytes).
    if (bridge.listener != nullptr && bridge.sent < bridge.accumulated.size()) {
        const std::string tail = bridge.accumulated.substr(bridge.sent);
        jstring tail_text = env->NewStringUTF(tail.c_str());
        if (tail_text != nullptr) {
            env->CallVoidMethod(bridge.listener, bridge.on_piece, tail_text);
            env->DeleteLocalRef(tail_text);
        }
        if (env->ExceptionCheck()) env->ExceptionClear();
    }
    if (bridge.listener != nullptr) env->DeleteGlobalRef(bridge.listener);
    if (rc < 0) {
        g_last_error = err[0] != '\0' ? err : "GENERATION_FAILED";
        return nullptr;
    }
    out.resize(static_cast<size_t>(rc));
    g_last_error.clear();
    return string_to_jstring(env, out);
}

JNIEXPORT void JNICALL Java_com_fouaadai_liveflow_NativeAi_nativeRequestChatStop(JNIEnv * env, jobject) {
    {
        std::lock_guard<std::mutex> lock(g_mutex);
        ensure_loaded();
    }
    if (g_llama_request_stop != nullptr) g_llama_request_stop();
}

JNIEXPORT void JNICALL Java_com_fouaadai_liveflow_NativeAi_nativeUnloadLlm(JNIEnv *, jobject) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (g_llama_unload != nullptr) g_llama_unload();
}

JNIEXPORT jstring JNICALL Java_com_fouaadai_liveflow_NativeAi_nativeLoadStt(JNIEnv * env, jobject, jstring model_path) {
    std::lock_guard<std::mutex> lock(g_mutex);
    ensure_loaded();
    if (g_whisper_load == nullptr) {
        g_last_error = "WHISPER_LIBRARY_UNAVAILABLE";
        return string_to_jstring(env, g_last_error);
    }
    const std::string path = jstring_to_string(env, model_path);
    char err[256];
    err[0] = '\0';
    const int rc = g_whisper_load(path.c_str(), err, sizeof(err));
    if (rc != 0) {
        g_last_error = err[0] != '\0' ? err : "MODEL_LOAD_FAILED";
        return string_to_jstring(env, g_last_error);
    }
    g_last_error.clear();
    return nullptr;
}

JNIEXPORT jstring JNICALL Java_com_fouaadai_liveflow_NativeAi_nativeTranscribe(JNIEnv * env, jobject, jstring audio_path, jstring language) {
    std::lock_guard<std::mutex> lock(g_mutex);
    ensure_loaded();
    if (g_whisper_transcribe == nullptr) {
        g_last_error = "WHISPER_LIBRARY_UNAVAILABLE";
        return nullptr;
    }
    const std::string path = jstring_to_string(env, audio_path);
    const std::string lang = jstring_to_string(env, language);
    const int out_capacity = 16 * 1024;
    std::string out(static_cast<size_t>(out_capacity), '\0');
    char err[256];
    err[0] = '\0';
    const int rc = g_whisper_transcribe(path.c_str(), lang.c_str(), out.data(), out_capacity, err, sizeof(err));
    if (rc < 0) {
        g_last_error = err[0] != '\0' ? err : "TRANSCRIBE_FAILED";
        return nullptr;
    }
    out.resize(static_cast<size_t>(rc));
    g_last_error.clear();
    return string_to_jstring(env, out);
}

JNIEXPORT void JNICALL Java_com_fouaadai_liveflow_NativeAi_nativeUnloadStt(JNIEnv *, jobject) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (g_whisper_unload != nullptr) g_whisper_unload();
}

JNIEXPORT jstring JNICALL Java_com_fouaadai_liveflow_NativeAi_nativeLoadTts(JNIEnv * env, jobject, jstring voice_path) {
    std::lock_guard<std::mutex> lock(g_mutex);
    ensure_loaded();
    if (g_piper_load == nullptr) {
        g_last_error = "PIPER_LIBRARY_UNAVAILABLE";
        return string_to_jstring(env, g_last_error);
    }
    const std::string path = jstring_to_string(env, voice_path);
    char err[256];
    err[0] = '\0';
    const int rc = g_piper_load(path.c_str(), err, sizeof(err));
    if (rc != 0) {
        g_last_error = err[0] != '\0' ? err : "VOICE_LOAD_FAILED";
        return string_to_jstring(env, g_last_error);
    }
    g_last_error.clear();
    return nullptr;
}

JNIEXPORT jstring JNICALL Java_com_fouaadai_liveflow_NativeAi_nativeSynthesize(JNIEnv * env, jobject, jstring text, jstring output_path, jfloat length_scale) {
    std::lock_guard<std::mutex> lock(g_mutex);
    ensure_loaded();
    if (g_piper_synthesize == nullptr) {
        g_last_error = "PIPER_LIBRARY_UNAVAILABLE";
        return nullptr;
    }
    const std::string input = jstring_to_string(env, text);
    const std::string out_path = jstring_to_string(env, output_path);
    char err[256];
    err[0] = '\0';
    const int rc = g_piper_synthesize(input.c_str(), out_path.c_str(), static_cast<float>(length_scale), err, sizeof(err));
    if (rc != 0) {
        g_last_error = err[0] != '\0' ? err : "SYNTHESIZE_FAILED";
        return nullptr;
    }
    g_last_error.clear();
    return string_to_jstring(env, out_path);
}

JNIEXPORT void JNICALL Java_com_fouaadai_liveflow_NativeAi_nativeUnloadTts(JNIEnv *, jobject) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (g_piper_unload != nullptr) g_piper_unload();
}

} // extern "C"
