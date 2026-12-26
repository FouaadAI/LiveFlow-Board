#include <dlfcn.h>
#include <jni.h>

#include <cstdio>
#include <cstring>
#include <mutex>
#include <string>

namespace {

using load_fn = int (*)(const char *, int, int, char *, int);
using chat_fn = int (*)(const char *, int, float, char *, int, char *, int);
using unload_fn = void (*)(void);
using loaded_fn = int (*)(void);

using stt_load_fn = int (*)(const char *, char *, int);
using stt_transcribe_fn = int (*)(const char *, const char *, char *, int, char *, int);

std::mutex g_mutex;
void * g_llama_handle = nullptr;
void * g_whisper_handle = nullptr;
load_fn g_llama_load = nullptr;
chat_fn g_llama_chat = nullptr;
unload_fn g_llama_unload = nullptr;
loaded_fn g_llama_loaded = nullptr;
stt_load_fn g_whisper_load = nullptr;
stt_transcribe_fn g_whisper_transcribe = nullptr;
unload_fn g_whisper_unload = nullptr;
loaded_fn g_whisper_loaded = nullptr;
std::string g_last_error;

void ensure_loaded() {
    if (g_llama_handle == nullptr) {
        g_llama_handle = dlopen("libliveflow_llama.so", RTLD_NOW | RTLD_LOCAL);
        if (g_llama_handle != nullptr) {
            g_llama_load = reinterpret_cast<load_fn>(dlsym(g_llama_handle, "lf_llama_load"));
            g_llama_chat = reinterpret_cast<chat_fn>(dlsym(g_llama_handle, "lf_llama_chat"));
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

} // namespace

extern "C" {

JNIEXPORT jstring JNICALL Java_com_fouaadai_liveflow_NativeAi_nativeRuntimeStatus(JNIEnv * env, jobject) {
    std::lock_guard<std::mutex> lock(g_mutex);
    ensure_loaded();
    const bool llama = g_llama_handle != nullptr;
    const bool whisper = g_whisper_handle != nullptr;
    char buffer[160];
    std::snprintf(buffer, sizeof(buffer), "{\"llama\":%s,\"whisper\":%s,\"piper\":false}",
                  llama ? "true" : "false", whisper ? "true" : "false");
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

} // extern "C"
