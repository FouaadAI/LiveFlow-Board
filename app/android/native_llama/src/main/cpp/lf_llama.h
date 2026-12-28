#ifndef LIVEFLOW_LF_LLAMA_H
#define LIVEFLOW_LF_LLAMA_H

#ifdef __cplusplus
extern "C" {
#endif

// Returns 0 on success, negative on error (message in err).
int lf_llama_load(const char * model_path, int n_ctx, int n_threads, char * err, int err_len);

// Returns generated text length (>= 0) on success, negative on error.
int lf_llama_chat(const char * prompt, int max_tokens, float temperature, char * out, int out_len, char * err, int err_len);

// Called for every generated piece while a streaming chat runs. The piece
// is a NUL-terminated UTF-8 fragment; byte-level tokenizers may split a
// multi-byte character across two pieces, so consumers must accumulate
// the pieces and only decode complete UTF-8 prefixes.
typedef void (*lf_llama_piece_callback)(const char * piece, void * user_data);

// Like lf_llama_chat, but additionally reports every generated piece
// through callback (when non-null) as it is produced. The full text is
// still accumulated into out and its length returned.
int lf_llama_chat_stream(const char * prompt, int max_tokens, float temperature, lf_llama_piece_callback callback, void * user_data, char * out, int out_len, char * err, int err_len);

// Asks a running generation to stop at the next token boundary. The
// generation then returns the text produced so far. Lock-free and safe
// to call from any thread while a chat is running.
void lf_llama_request_stop(void);

void lf_llama_unload(void);

int lf_llama_loaded(void);

#ifdef __cplusplus
}
#endif

#endif
