#ifndef TINYASR_STUB_H
#define TINYASR_STUB_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

// Matches TinyASR C-API surface when libtinyasr.a is linked via GitHub Actions
typedef struct TinyASRContext TinyASRContext;

TinyASRContext* tinyasr_init(const char* model_dir, const char* lang_code, int num_threads);
char* tinyasr_transcribe_pcm16(TinyASRContext* ctx, const float* samples, size_t sample_count);
void tinyasr_free_string(char* str);
void tinyasr_free(TinyASRContext* ctx);

#ifdef __cplusplus
}
#endif

#endif
