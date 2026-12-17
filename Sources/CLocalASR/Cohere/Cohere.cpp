#include "Cohere.h"
#include "../LocalASR.h"
#include "transcribe.h"

#include <exception>
#include <memory>

namespace {

const char *load(const char *path, void **model) {
    *model = nullptr;
    try {
        transcribe_model_load_params params;
        transcribe_model_load_params_init(&params);
        params.backend = TRANSCRIBE_BACKEND_CPU;
#ifdef _WIN32
        // A cached mapping would prevent the installer from removing the file.
        params.no_mmap = true;
#endif
        transcribe_model *loaded = nullptr;
        const auto status = transcribe_model_load_file(path, &params, &loaded);
        if (status != TRANSCRIBE_OK) return transcribe_status_string(status);
        *model = loaded;
        return nullptr;
    } catch (const std::exception &) {
        return "Cohere Transcribe could not load the model into memory.";
    }
}

void release(void *model) {
    transcribe_model_free(static_cast<transcribe_model *>(model));
}

const char *decode(void *model, const float *pcm, int count, const char *language, int threads,
                   bool (*cancelled)(void *), void *job, void (*append)(void *, const char *), void *output) {
    if (!language || !*language) return "Cohere Transcribe needs a language.";
    if (cancelled(job)) return "Cancelled";
    try {
        transcribe_session_params params;
        transcribe_session_params_init(&params);
        params.n_threads = threads;
        transcribe_session *raw = nullptr;
        const auto opened = transcribe_session_init(static_cast<transcribe_model *>(model), &params, &raw);
        if (opened != TRANSCRIBE_OK) return transcribe_status_string(opened);
        std::unique_ptr<transcribe_session, decltype(&transcribe_session_free)> session(raw, transcribe_session_free);
        transcribe_set_abort_callback(raw, cancelled, job);
        transcribe_run_params run;
        transcribe_run_params_init(&run);
        run.language = language;
        bool hasText = false;
        while (count > 0) {
            if (cancelled(job)) return "Cancelled";
            const int length = jsti_asr_window(pcm, count);
            const auto status = transcribe_run(raw, pcm, length, &run);
            if (status != TRANSCRIBE_OK) return transcribe_status_string(status);
            if (cancelled(job)) return "Cancelled";
            const char *text = transcribe_full_text(raw);
            if (text && *text) {
                if (hasText) append(output, " ");
                append(output, text);
                hasText = true;
            }
            pcm += length;
            count -= length;
        }
        return nullptr;
    } catch (const std::exception &) {
        return "Cohere Transcribe could not process this recording.";
    }
}

}  // namespace

extern "C" const JSTICohereAPI *jsti_cohere_v1(void) {
    static const JSTICohereAPI api{
        transcribe_version(),
#include "Notices.inc"
        , load, release, decode
    };
    return &api;
}
