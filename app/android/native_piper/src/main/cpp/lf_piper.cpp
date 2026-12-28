#include "lf_piper.h"

#include "piper.h"
#include "json.hpp"

#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <mutex>
#include <string>
#include <vector>

namespace {

std::mutex g_mutex;
piper_synthesizer * g_synth = nullptr;
std::string g_voice_path;

void set_err(char * err, int err_len, const char * msg) {
    if (err == nullptr || err_len <= 0) return;
    std::snprintf(err, static_cast<size_t>(err_len), "%s", msg ? msg : "unknown error");
}

bool file_exists(const std::string & path) {
    std::ifstream in(path, std::ios::binary);
    return in.good();
}

bool read_file(const std::string & path, std::string & out) {
    std::ifstream in(path, std::ios::binary);
    if (!in) return false;
    out.assign(std::istreambuf_iterator<char>(in), std::istreambuf_iterator<char>());
    return true;
}

void write_u16(std::FILE * f, uint16_t v) {
    const uint8_t b[2] = {static_cast<uint8_t>(v & 0xFF), static_cast<uint8_t>((v >> 8) & 0xFF)};
    std::fwrite(b, 1, 2, f);
}

void write_u32(std::FILE * f, uint32_t v) {
    const uint8_t b[4] = {static_cast<uint8_t>(v & 0xFF), static_cast<uint8_t>((v >> 8) & 0xFF),
                          static_cast<uint8_t>((v >> 16) & 0xFF), static_cast<uint8_t>((v >> 24) & 0xFF)};
    std::fwrite(b, 1, 4, f);
}

// Minimal RIFF/WAVE writer: 16-bit PCM, mono, little-endian.
bool write_wav(const char * path, const std::vector<float> & samples, int sample_rate) {
    std::FILE * f = std::fopen(path, "wb");
    if (f == nullptr) return false;
    const uint32_t data_bytes = static_cast<uint32_t>(samples.size()) * 2u;
    std::fwrite("RIFF", 1, 4, f);
    write_u32(f, 36u + data_bytes);
    std::fwrite("WAVE", 1, 4, f);
    std::fwrite("fmt ", 1, 4, f);
    write_u32(f, 16u);
    write_u16(f, 1u); // PCM
    write_u16(f, 1u); // mono
    write_u32(f, static_cast<uint32_t>(sample_rate));
    write_u32(f, static_cast<uint32_t>(sample_rate) * 2u); // byte rate
    write_u16(f, 2u); // block align
    write_u16(f, 16u); // bits per sample
    std::fwrite("data", 1, 4, f);
    write_u32(f, data_bytes);
    for (const float s : samples) {
        const float clamped = std::max(-1.0f, std::min(1.0f, s));
        const auto v = static_cast<int16_t>(std::lrint(clamped * 32767.0f));
        write_u16(f, static_cast<uint16_t>(v));
    }
    const bool ok = std::ferror(f) == 0;
    std::fclose(f);
    return ok;
}

} // namespace

int lf_piper_load(const char * voice_path, char * err, int err_len) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (voice_path == nullptr || voice_path[0] == '\0') {
        set_err(err, err_len, "VOICE_PATH_MISSING");
        return -1;
    }
    if (g_synth != nullptr && g_voice_path == voice_path) return 0;
    if (g_synth != nullptr) {
        piper_free(g_synth);
        g_synth = nullptr;
        g_voice_path.clear();
    }

    const std::string model_path(voice_path);
    const std::string config_path = model_path + ".json";
    std::string config_text;
    if (!read_file(config_path, config_text)) {
        set_err(err, err_len, "VOICE_CONFIG_MISSING");
        return -1;
    }
    // Phonemizer gate: only espeak voices can speak with the bundled data.
    // Pinyin voices need the g2pW dictionaries and japanese voices the
    // OpenJTalk dictionary; neither is bundled (upstream ships both as
    // on-demand downloads), so reject the voice here and let the caller
    // fall back to the device voice instead of producing wrong audio.
    try {
        const auto config = nlohmann::json::parse(config_text);
        const std::string phoneme_type = config.value("phoneme_type", std::string("espeak"));
        if (phoneme_type != "espeak") {
            set_err(err, err_len, "PHONEMIZER_UNSUPPORTED");
            return -1;
        }
    } catch (...) {
        set_err(err, err_len, "VOICE_CONFIG_INVALID");
        return -1;
    }

    const char * data_env = std::getenv("ESPEAK_DATA_PATH");
    if (data_env == nullptr || data_env[0] == '\0' ||
        !file_exists(std::string(data_env) + "/phontab")) {
        set_err(err, err_len, "ESPEAK_DATA_UNAVAILABLE");
        return -1;
    }

    g_synth = piper_create(model_path.c_str(), config_path.c_str(), data_env);
    if (g_synth == nullptr) {
        set_err(err, err_len, "VOICE_LOAD_FAILED");
        return -1;
    }
    g_voice_path = model_path;
    return 0;
}

int lf_piper_synthesize(const char * text, const char * output_path, float length_scale, char * err, int err_len) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (g_synth == nullptr) {
        set_err(err, err_len, "NOT_LOADED");
        return -1;
    }
    if (text == nullptr || text[0] == '\0') {
        set_err(err, err_len, "TEXT_EMPTY");
        return -1;
    }
    if (output_path == nullptr || output_path[0] == '\0') {
        set_err(err, err_len, "OUTPUT_PATH_MISSING");
        return -1;
    }

    piper_synthesize_options options = piper_default_synthesize_options(g_synth);
    // The Dart side clamps its rate factor to its documented band, which
    // maps to length_scale in [1.0, 2.0]; clamp defensively anyway so a
    // bad value can never produce absurd audio durations.
    options.length_scale = length_scale > 0.0f ? std::max(0.25f, std::min(4.0f, length_scale)) : 1.0f;

    if (piper_synthesize_start(g_synth, text, &options) != PIPER_OK) {
        set_err(err, err_len, "SYNTHESIZE_FAILED");
        return -1;
    }
    std::vector<float> samples;
    int sample_rate = 0;
    piper_audio_chunk chunk{};
    int status = PIPER_OK;
    while (status != PIPER_DONE) {
        status = piper_synthesize_next(g_synth, &chunk);
        if (status < 0) {
            set_err(err, err_len, "SYNTHESIZE_FAILED");
            return -1;
        }
        if (chunk.num_samples > 0 && chunk.samples != nullptr) {
            if (sample_rate == 0) sample_rate = chunk.sample_rate;
            samples.insert(samples.end(), chunk.samples, chunk.samples + chunk.num_samples);
        }
    }
    if (samples.empty() || sample_rate <= 0) {
        // Never report success for audio that does not exist: the caller
        // would stamp the utterance as Piper-spoken and play silence.
        set_err(err, err_len, "SYNTHESIS_EMPTY");
        return -1;
    }
    if (!write_wav(output_path, samples, sample_rate)) {
        set_err(err, err_len, "OUTPUT_OPEN_FAILED");
        return -1;
    }
    return 0;
}

void lf_piper_unload(void) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (g_synth != nullptr) {
        piper_free(g_synth);
        g_synth = nullptr;
    }
    g_voice_path.clear();
}

int lf_piper_loaded(void) {
    std::lock_guard<std::mutex> lock(g_mutex);
    return g_synth != nullptr ? 1 : 0;
}
