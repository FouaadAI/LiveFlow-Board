#ifndef LIVEFLOW_LF_WHISPER_H
#define LIVEFLOW_LF_WHISPER_H

#ifdef __cplusplus
extern "C" {
#endif

// Returns 0 on success, negative on error (message in err).
int lf_whisper_load(const char * model_path, char * err, int err_len);

// Transcribes a 16-bit PCM WAV file. Returns text length (>= 0) on success,
// negative on error. Pass language == NULL or "" for auto-detection.
int lf_whisper_transcribe(const char * wav_path, const char * language, char * out, int out_len, char * err, int err_len);

void lf_whisper_unload(void);

int lf_whisper_loaded(void);

#ifdef __cplusplus
}
#endif

#endif
