#pragma once

#include <stdbool.h>
#include <string.h>

/* Only this C ABI crosses the module boundary. transcribe.cpp's patched ggml
 * is private and must not resolve symbols against whisper.cpp or llama.cpp.
 * Load and decode return NULL on success, otherwise a static error string. */
typedef struct JSTICohereAPI {
    const char *version;
    const char *notices;
    const char *(*load)(const char *path, void **model);
    void (*release)(void *model);
    const char *(*decode)(void *model, const float *pcm, int count, const char *language, int threads,
                          bool (*cancelled)(void *), void *job, void (*append)(void *, const char *), void *output);
} JSTICohereAPI;

typedef const JSTICohereAPI *(*JSTICohereEntry)(void);

static inline bool jsti_cohere_supported(const JSTICohereAPI *api) {
    return api && api->version && strcmp(api->version, "0.6.0") == 0 && api->load && api->release && api->decode;
}

#ifdef __cplusplus
extern "C" {
#endif
#if defined(_WIN32) && defined(JSTI_COHERE_BUILD)
__declspec(dllexport)
#elif defined(__GNUC__)
__attribute__((visibility("default")))
#endif
const JSTICohereAPI *jsti_cohere_v1(void);
#ifdef __cplusplus
}
#endif
