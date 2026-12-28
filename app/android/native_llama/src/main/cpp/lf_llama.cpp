#include "lf_llama.h"

#include "llama.h"

#include <algorithm>
#include <atomic>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

namespace {

std::mutex g_mutex;
llama_model * g_model = nullptr;
llama_context * g_ctx = nullptr;
const llama_vocab * g_vocab = nullptr;
int g_n_ctx = 0;

// Stop flag for the running generation. Atomic (not guarded by g_mutex)
// so lf_llama_request_stop() can set it from another thread while a chat
// holds the mutex for the whole generation.
std::atomic<bool> g_stop_requested{false};

// Piece callback of the running streaming chat (see lf_llama_chat_stream).
// Generations are serialized by g_mutex, so plain globals are safe: they
// are set before the generation starts and cleared after it ends.
lf_llama_piece_callback g_piece_callback = nullptr;
void * g_piece_user_data = nullptr;

void set_err(char * err, int err_len, const char * msg) {
    if (err == nullptr || err_len <= 0) return;
    std::snprintf(err, static_cast<size_t>(err_len), "%s", msg ? msg : "unknown error");
}

void unload_locked() {
    if (g_ctx != nullptr) {
        llama_free(g_ctx);
        g_ctx = nullptr;
    }
    if (g_model != nullptr) {
        llama_model_free(g_model);
        g_model = nullptr;
    }
    g_vocab = nullptr;
    g_n_ctx = 0;
}

void batch_set_tokens(llama_batch_ext * batch, const llama_token * tokens, int32_t n_tokens, llama_pos pos_0) {
    llama_batch_ext_clear(batch);
    for (int32_t i = 0; i < n_tokens; i++) {
        const int32_t idx = llama_batch_ext_add_token(batch, 0, tokens[i]);
        if (idx < 0) continue;
        const llama_pos pos = pos_0 + i;
        llama_batch_ext_set_pos(batch, idx, &pos);
    }
    if (n_tokens > 0) {
        llama_batch_ext_set_output_logits(batch, n_tokens - 1, true);
    }
}

} // namespace

extern "C" {

int lf_llama_load(const char * model_path, int n_ctx, int n_threads, char * err, int err_len) {
    std::lock_guard<std::mutex> lock(g_mutex);
    unload_locked();
    if (model_path == nullptr || model_path[0] == '\0') {
        set_err(err, err_len, "MODEL_PATH_EMPTY");
        return -1;
    }
    if (n_ctx < 256) n_ctx = 256;
    if (n_threads < 1) n_threads = 2;

    llama_backend_init();

    llama_model_params model_params = llama_model_default_params();
    model_params.n_gpu_layers = 0;
    model_params.load_mode = LLAMA_LOAD_MODE_MMAP;
    g_model = llama_model_load_from_file(model_path, model_params);
    if (g_model == nullptr) {
        set_err(err, err_len, "MODEL_LOAD_FAILED");
        return -2;
    }

    llama_context_params ctx_params = llama_context_default_params();
    ctx_params.n_ctx = static_cast<uint32_t>(n_ctx);
    ctx_params.n_batch = static_cast<uint32_t>(std::min(n_ctx, 512));
    ctx_params.n_threads = n_threads;
    ctx_params.n_threads_batch = n_threads;
    ctx_params.no_perf = true;
    g_ctx = llama_init_from_model(g_model, ctx_params);
    if (g_ctx == nullptr) {
        unload_locked();
        set_err(err, err_len, "CONTEXT_INIT_FAILED");
        return -3;
    }
    g_vocab = llama_model_get_vocab(g_model);
    g_n_ctx = n_ctx;
    return 0;
}

int lf_llama_chat(const char * prompt, int max_tokens, float temperature, char * out, int out_len, char * err, int err_len) {
    std::lock_guard<std::mutex> lock(g_mutex);
    // A stop request only ever targets the generation that is running at
    // the time; never let a stale one shorten the next answer.
    g_stop_requested.store(false);
    if (g_ctx == nullptr || g_model == nullptr || g_vocab == nullptr) {
        set_err(err, err_len, "LLM_NOT_LOADED");
        return -1;
    }
    if (out == nullptr || out_len <= 0) {
        set_err(err, err_len, "OUTPUT_BUFFER_INVALID");
        return -2;
    }
    out[0] = '\0';
    if (max_tokens <= 0) max_tokens = 256;
    if (max_tokens > g_n_ctx / 2) max_tokens = g_n_ctx / 2;

    const char * user_prompt = prompt ? prompt : "";
    const char * system_prompt = "You are LiveFlow, a concise offline assistant. Answer in the user's language and keep answers short.";

    const char * tmpl = llama_model_chat_template(g_model, nullptr);
    if (tmpl == nullptr) tmpl = "chatml";

    llama_chat_message messages[2];
    messages[0].role = "system";
    messages[0].content = system_prompt;
    messages[1].role = "user";
    messages[1].content = user_prompt;

    std::string formatted;
    {
        int32_t needed = llama_chat_apply_template(tmpl, messages, 2, true, nullptr, 0);
        if (needed <= 0) {
            set_err(err, err_len, "CHAT_TEMPLATE_FAILED");
            return -3;
        }
        formatted.resize(static_cast<size_t>(needed) + 1);
        int32_t written = llama_chat_apply_template(tmpl, messages, 2, true, formatted.data(), static_cast<int32_t>(formatted.size()));
        if (written < 0) {
            set_err(err, err_len, "CHAT_TEMPLATE_FAILED");
            return -3;
        }
        formatted.resize(static_cast<size_t>(written));
    }

    int n_prompt = -llama_tokenize(g_vocab, formatted.c_str(), formatted.size(), nullptr, 0, true, true);
    if (n_prompt <= 0) {
        set_err(err, err_len, "TOKENIZE_FAILED");
        return -4;
    }
    std::vector<llama_token> tokens(static_cast<size_t>(n_prompt));
    if (llama_tokenize(g_vocab, formatted.c_str(), formatted.size(), tokens.data(), n_prompt, true, true) < 0) {
        set_err(err, err_len, "TOKENIZE_FAILED");
        return -4;
    }

    const int max_prompt_tokens = g_n_ctx - max_tokens - 1;
    if (max_prompt_tokens <= 0) {
        set_err(err, err_len, "CONTEXT_TOO_SMALL");
        return -5;
    }
    if (n_prompt > max_prompt_tokens) {
        const int drop = n_prompt - max_prompt_tokens;
        tokens.erase(tokens.begin(), tokens.begin() + drop);
        n_prompt = static_cast<int>(tokens.size());
    }

    llama_memory_clear(llama_get_memory(g_ctx), true);

    llama_sampler_chain_params sparams = llama_sampler_chain_default_params();
    sparams.no_perf = true;
    llama_sampler * smpl = llama_sampler_chain_init(sparams);
    if (temperature <= 0.01f) {
        llama_sampler_chain_add(smpl, llama_sampler_init_greedy());
    } else {
        llama_sampler_chain_add(smpl, llama_sampler_init_top_k(40));
        llama_sampler_chain_add(smpl, llama_sampler_init_top_p(0.95f, 1));
        llama_sampler_chain_add(smpl, llama_sampler_init_temp(temperature));
        llama_sampler_chain_add(smpl, llama_sampler_init_dist(LLAMA_DEFAULT_SEED));
    }

    llama_batch_ext * batch = llama_batch_ext_init(g_ctx);
    int n_tokens = n_prompt;
    batch_set_tokens(batch, tokens.data(), n_prompt, 0);

    if (llama_model_has_encoder(g_model)) {
        if (llama_process(g_ctx, LLAMA_PROCESS_TYPE_ENCODE, batch) != 0) {
            llama_batch_ext_free(batch);
            llama_sampler_free(smpl);
            set_err(err, err_len, "ENCODE_FAILED");
            return -6;
        }
        llama_token decoder_start = llama_model_decoder_start_token(g_model);
        if (decoder_start == LLAMA_TOKEN_NULL) decoder_start = llama_vocab_bos(g_vocab);
        batch_set_tokens(batch, &decoder_start, 1, 0);
        n_tokens = 1;
    }

    int n_pos = 0;
    int n_generated = 0;
    int out_used = 0;
    const int n_limit = std::min(max_tokens, g_n_ctx - 1);

    while (n_pos + n_tokens < g_n_ctx && n_generated < n_limit) {
        if (g_stop_requested.load()) {
            break;
        }
        if (llama_process(g_ctx, LLAMA_PROCESS_TYPE_DECODE, batch) != 0) {
            set_err(err, err_len, "DECODE_FAILED");
            break;
        }
        n_pos += n_tokens;

        const llama_token next = llama_sampler_sample(smpl, g_ctx, -1);
        if (llama_vocab_is_eog(g_vocab, next)) {
            break;
        }
        char piece[256];
        const int n_piece = llama_token_to_piece(g_vocab, next, piece, sizeof(piece), 0, true);
        if (n_piece > 0) {
            const int room = out_len - 1 - out_used;
            if (room <= 0) break;
            const int copy = std::min(n_piece, room);
            std::memcpy(out + out_used, piece, static_cast<size_t>(copy));
            out_used += copy;
            out[out_used] = '\0';
            if (g_piece_callback != nullptr) {
                const std::string fragment(out + (out_used - copy), static_cast<size_t>(copy));
                g_piece_callback(fragment.c_str(), g_piece_user_data);
            }
        }
        batch_set_tokens(batch, &next, 1, n_pos);
        n_tokens = 1;
        n_generated++;
    }

    llama_batch_ext_free(batch);
    llama_sampler_free(smpl);
    return out_used;
}

int lf_llama_chat_stream(const char * prompt, int max_tokens, float temperature, lf_llama_piece_callback callback, void * user_data, char * out, int out_len, char * err, int err_len) {
    g_piece_callback = callback;
    g_piece_user_data = user_data;
    const int rc = lf_llama_chat(prompt, max_tokens, temperature, out, out_len, err, err_len);
    g_piece_callback = nullptr;
    g_piece_user_data = nullptr;
    return rc;
}

void lf_llama_request_stop(void) {
    g_stop_requested.store(true);
}

void lf_llama_unload(void) {
    std::lock_guard<std::mutex> lock(g_mutex);
    unload_locked();
}

int lf_llama_loaded(void) {
    std::lock_guard<std::mutex> lock(g_mutex);
    return g_ctx != nullptr ? 1 : 0;
}

} // extern "C"
