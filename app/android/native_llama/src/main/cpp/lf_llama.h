#ifndef LIVEFLOW_LF_LLAMA_H
#define LIVEFLOW_LF_LLAMA_H

#ifdef __cplusplus
extern "C" {
#endif

// Returns 0 on success, negative on error (message in err).
int lf_llama_load(const char * model_path, int n_ctx, int n_threads, char * err, int err_len);

// Returns generated text length (>= 0) on success, negative on error.
int lf_llama_chat(const char * prompt, int max_tokens, float temperature, char * out, int out_len, char * err, int err_len);

void lf_llama_unload(void);

int lf_llama_loaded(void);

#ifdef __cplusplus
}
#endif

#endif
