#ifndef LIVEFLOW_LF_PIPER_H
#define LIVEFLOW_LF_PIPER_H

#ifdef __cplusplus
extern "C" {
#endif

// Loads a Piper voice model (the .onnx file of one pack voice; the sibling
// <model>.onnx.json config is read from the same directory). The espeak-ng
// data directory is taken from the ESPEAK_DATA_PATH environment variable
// (set by the app layer, which extracts the bundled espeak-ng-data assets
// before the first load). Only voices whose config declares
// phoneme_type "espeak" (or none, which defaults to espeak) are accepted;
// pinyin and japanese voices need phonemizer data that is not bundled and
// fail honestly here so the caller can fall back to the device voice.
// Returns 0 on success, negative on error (message in err).
int lf_piper_load(const char * voice_path, char * err, int err_len);

// Synthesizes text with the loaded voice and writes a 16-bit PCM mono WAV
// file to output_path. length_scale follows the Piper convention
// (1.0 = voice default, > 1 = slower, < 1 = faster).
// Returns 0 on success, negative on error (message in err).
int lf_piper_synthesize(const char * text, const char * output_path, float length_scale, char * err, int err_len);

void lf_piper_unload(void);

int lf_piper_loaded(void);

#ifdef __cplusplus
}
#endif

#endif
