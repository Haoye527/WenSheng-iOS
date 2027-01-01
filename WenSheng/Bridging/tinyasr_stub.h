/* tinyasr C API 声明，与上游 dkaraush/tinyasr 仓库 include/tinyasr.h 一致
 * （https://github.com/dkaraush/tinyasr ，Apache-2.0）。
 * 这里只保留闻声用到的函数；上游完整头文件在 CI 时也会拷进 Vendor/TinyASR/include。
 * 音频格式：16 kHz 单声道 float，范围 [-1, 1]。一次识别只能传一个语言代码，
 * 中文简体用 "zh-Hans"。tinyasr_file_next 返回的 JSON 字符串归对象所有，
 * 只在下一次调用前有效，用完立刻拷贝。 */
#ifndef TINYASR_H
#define TINYASR_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct tinyasr_models tinyasr_models;
typedef struct tinyasr_session tinyasr_session;
typedef struct tinyasr_file tinyasr_file;

uint32_t tinyasr_version(void);

/* 从磁盘路径加载模型：asr_path 为解压后的 .tzf，vad_path 为解压后的 silero_vad.onnx。
 * 失败返回 NULL，原因写进 err。 */
tinyasr_models *tinyasr_load_file(const char *asr_path, const char *vad_path, char *err, size_t err_len);

void tinyasr_free(tinyasr_models *m);

uint32_t tinyasr_lang_count(const tinyasr_models *m);
const char *tinyasr_lang(const tinyasr_models *m, uint32_t i);

void tinyasr_set_threads(tinyasr_models *m, uint32_t threads);

/* 文件转写：lang 恰好一个语言代码，beam 传 0 用默认（4）。
 * 失败返回 NULL，原因写进 err。 */
tinyasr_file *tinyasr_file_new(const tinyasr_models *m, const char *lang, uint32_t beam, char *err, size_t err_len);

void tinyasr_file_push(tinyasr_file *f, const float *pcm, size_t n);
void tinyasr_file_finish(tinyasr_file *f);
const char *tinyasr_file_lang(const tinyasr_file *f);

/* 返回一段 JSON 数组 [{"text","start","end"}, ...]（秒），或 NULL 表示需要更多音频/已读完。 */
const char *tinyasr_file_next(tinyasr_file *f);

float tinyasr_file_progress(const tinyasr_file *f);
float tinyasr_file_position(const tinyasr_file *f);
void tinyasr_file_free(tinyasr_file *f);

#ifdef __cplusplus
}
#endif

#endif /* TINYASR_H */
