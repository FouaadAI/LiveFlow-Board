#include "lf_whisper.h"

#include "whisper.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

namespace {

std::mutex g_mutex;
whisper_context * g_ctx = nullptr;

void set_err(char * err, int err_len, const char * msg) {
    if (err == nullptr || err_len <= 0) return;
    std::snprintf(err, static_cast<size_t>(err_len), "%s", msg ? msg : "unknown error");
}

uint16_t read_u16(const uint8_t * p) {
    return static_cast<uint16_t>(p[0] | (p[1] << 8));
}

uint32_t read_u32(const uint8_t * p) {
    return static_cast<uint32_t>(p[0] | (p[1] << 8) | (p[2] << 16) | (p[3] << 24));
}

// Minimal RIFF/WAVE reader: 8/16/24/32-bit PCM or 32-bit float, any channel
// count, any sample rate (linear resample to 16 kHz mono).
bool read_wav(const char * path, std::vector<float> & pcm, std::string & error) {
    std::ifstream in(path, std::ios::binary);
    if (!in) {
        error = "AUDIO_OPEN_FAILED";
        return false;
    }
    std::vector<uint8_t> data((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
    if (data.size() < 44 || std::memcmp(data.data(), "RIFF", 4) != 0 || std::memcmp(data.data() + 8, "WAVE", 4) != 0) {
        error = "AUDIO_NOT_WAV";
        return false;
    }
    uint16_t format = 0;
    uint16_t channels = 0;
    uint32_t sample_rate = 0;
    uint16_t bits = 0;
    const uint8_t * pcm_data = nullptr;
    size_t pcm_size = 0;

    size_t offset = 12;
    while (offset + 8 <= data.size()) {
        const uint8_t * chunk = data.data() + offset;
        const uint32_t chunk_size = read_u32(chunk + 4);
        const size_t body = offset + 8;
        if (std::memcmp(chunk, "fmt ", 4) == 0 && body + 16 <= data.size()) {
            format = read_u16(data.data() + body);
            channels = read_u16(data.data() + body + 2);
            sample_rate = read_u32(data.data() + body + 4);
            bits = read_u16(data.data() + body + 14);
        } else if (std::memcmp(chunk, "data", 4) == 0) {
            pcm_data = data.data() + body;
            pcm_size = std::min(static_cast<size_t>(chunk_size), data.size() - body);
            break;
        }
        offset = body + chunk_size + (chunk_size & 1u);
    }
    if (pcm_data == nullptr || channels == 0 || sample_rate == 0 || bits == 0) {
        error = "AUDIO_WAV_INVALID";
        return false;
    }
    const bool is_float = format == 3;
    const size_t bytes_per_sample = bits / 8;
    if (bytes_per_sample == 0) {
        error = "AUDIO_WAV_INVALID";
        return false;
    }
    const size_t frame_size = bytes_per_sample * channels;
    const size_t frames = pcm_size / frame_size;
    if (frames == 0) {
        error = "AUDIO_EMPTY";
        return false;
    }
    std::vector<float> mono(frames, 0.0f);
    for (size_t f = 0; f < frames; f++) {
        double sum = 0.0;
        for (uint16_t c = 0; c < channels; c++) {
            const uint8_t * s = pcm_data + f * frame_size + c * bytes_per_sample;
            double v = 0.0;
            if (is_float && bits == 32) {
                float fv;
                std::memcpy(&fv, s, 4);
                v = fv;
            } else if (bits == 8) {
                v = (static_cast<int>(s[0]) - 128) / 128.0;
            } else if (bits == 16) {
                int16_t sv;
                std::memcpy(&sv, s, 2);
                v = sv / 32768.0;
            } else if (bits == 24) {
                int32_t sv = static_cast<int32_t>(s[0]) | (static_cast<int32_t>(s[1]) << 8) | (static_cast<int32_t>(static_cast<int8_t>(s[2])) << 16);
                v = sv / 8388608.0;
            } else if (bits == 32) {
                int32_t sv;
                std::memcpy(&sv, s, 4);
                v = sv / 2147483648.0;
            }
            sum += v;
        }
        mono[f] = static_cast<float>(sum / channels);
    }
    const double target_rate = 16000.0;
    if (static_cast<double>(sample_rate) == target_rate) {
        pcm = std::move(mono);
        return true;
    }
    const size_t out_frames = static_cast<size_t>(std::llround(frames * target_rate / sample_rate));
    pcm.resize(out_frames);
    for (size_t i = 0; i < out_frames; i++) {
        const double src = i * static_cast<double>(sample_rate) / target_rate;
        const size_t i0 = std::min(static_cast<size_t>(src), frames - 1);
        const size_t i1 = std::min(i0 + 1, frames - 1);
        const double frac = src - static_cast<double>(i0);
        pcm[i] = static_cast<float>(mono[i0] * (1.0 - frac) + mono[i1] * frac);
    }
    return true;
}

} // namespace

extern "C" {

int lf_whisper_load(const char * model_path, char * err, int err_len) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (g_ctx != nullptr) {
        whisper_free(g_ctx);
        g_ctx = nullptr;
    }
    if (model_path == nullptr || model_path[0] == '\0') {
        set_err(err, err_len, "MODEL_PATH_EMPTY");
        return -1;
    }
    whisper_context_params cparams = whisper_context_default_params();
    cparams.use_gpu = false;
    g_ctx = whisper_init_from_file_with_params(model_path, cparams);
    if (g_ctx == nullptr) {
        set_err(err, err_len, "MODEL_LOAD_FAILED");
        return -2;
    }
    return 0;
}

int lf_whisper_transcribe(const char * wav_path, const char * language, char * out, int out_len, char * err, int err_len) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (g_ctx == nullptr) {
        set_err(err, err_len, "STT_NOT_LOADED");
        return -1;
    }
    if (out == nullptr || out_len <= 0) {
        set_err(err, err_len, "OUTPUT_BUFFER_INVALID");
        return -2;
    }
    out[0] = '\0';
    if (wav_path == nullptr || wav_path[0] == '\0') {
        set_err(err, err_len, "AUDIO_PATH_EMPTY");
        return -3;
    }
    std::vector<float> pcm;
    std::string wav_error;
    if (!read_wav(wav_path, pcm, wav_error)) {
        set_err(err, err_len, wav_error.c_str());
        return -4;
    }

    whisper_full_params params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    const unsigned hw = std::thread::hardware_concurrency();
    params.n_threads = static_cast<int>(hw == 0 ? 2 : std::min(hw, 4u));
    params.translate = false;
    params.no_context = true;
    params.single_segment = false;
    params.print_special = false;
    params.print_progress = false;
    params.print_realtime = false;
    params.print_timestamps = false;
    params.suppress_blank = true;
    params.suppress_nst = true;
    const bool auto_language = (language == nullptr || language[0] == '\0' || std::strcmp(language, "auto") == 0);
    params.language = auto_language ? nullptr : language;
    params.detect_language = auto_language;

    if (whisper_full(g_ctx, params, pcm.data(), static_cast<int>(pcm.size())) != 0) {
        set_err(err, err_len, "TRANSCRIBE_FAILED");
        return -5;
    }

    std::string text;
    const int n_segments = whisper_full_n_segments(g_ctx);
    for (int i = 0; i < n_segments; i++) {
        const char * segment = whisper_full_get_segment_text(g_ctx, i);
        if (segment == nullptr) continue;
        if (!text.empty()) text += " ";
        text += segment;
    }
    while (!text.empty() && (text.front() == ' ' || text.front() == '\n')) text.erase(text.begin());
    while (!text.empty() && (text.back() == ' ' || text.back() == '\n')) text.pop_back();
    const int copy = std::min(static_cast<int>(text.size()), out_len - 1);
    std::memcpy(out, text.data(), static_cast<size_t>(copy));
    out[copy] = '\0';
    return copy;
}

void lf_whisper_unload(void) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (g_ctx != nullptr) {
        whisper_free(g_ctx);
        g_ctx = nullptr;
    }
}

int lf_whisper_loaded(void) {
    std::lock_guard<std::mutex> lock(g_mutex);
    return g_ctx != nullptr ? 1 : 0;
}

} // extern "C"
