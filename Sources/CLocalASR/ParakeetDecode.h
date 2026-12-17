#pragma once

#include "LocalASR.h"

/* Include the host's pinned parakeet.h first. Desktop resolves these symbols
 * from the bundled library; Android links the same API statically. */
typedef struct JSTIParakeetDecoder {
    struct parakeet_full_params (*defaults)(enum parakeet_sampling_strategy);
    int (*full)(struct parakeet_context *, struct parakeet_full_params, const float *, int);
    int (*segments)(struct parakeet_context *);
    const char *(*text)(struct parakeet_context *, int);
} JSTIParakeetDecoder;

static inline int jsti_parakeet_decode(
    const JSTIParakeetDecoder *decoder, struct parakeet_context *context,
    const float *samples, int count, int threads, ggml_abort_callback cancelled, void *job,
    void (*append)(void *, const char *), void *output) {
    struct parakeet_full_params params = decoder->defaults(PARAKEET_SAMPLING_GREEDY);
    params.n_threads = threads;
    params.no_context = true;
    params.abort_callback = cancelled;
    params.abort_callback_user_data = job;
    bool has_text = false;
    /* Mel normalisation needs two complete frames for the sample variance. */
    while (count >= 2 * PARAKEET_HOP_LENGTH) {
        if (cancelled(job)) return -1;
        const int length = jsti_asr_window(samples, count);
        const int status = decoder->full(context, params, samples, length);
        if (status != 0) return status;
        if (cancelled(job)) return -1;
        const int segments = decoder->segments(context);
        for (int i = 0; i < segments; ++i) {
            const char *text = decoder->text(context, i);
            if (!text || !text[0]) continue;
            if (has_text && i == 0) append(output, " ");
            append(output, text);
            has_text = true;
        }
        samples += length;
        count -= length;
    }
    return 0;
}
