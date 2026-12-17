#pragma once

/* Stable IDs from WhisperCppModel.Decoder.nativeID, not model file extensions. */
enum JSTIASRDecoder { JSTI_ASR_WHISPER = 0, JSTI_ASR_PARAKEET = 1, JSTI_ASR_COHERE = 2 };

/* Bound the encoder graph and cancellation latency on long recordings. Cut
 * in the quietest 40 ms near each boundary, leaving at least a second for
 * the tail. Both batch decoders take 16 kHz mono PCM. */
static inline int jsti_asr_window(const float *samples, int count) {
    const int rate = 16000;
    if (count <= 30 * rate) return count;
    const int frame = rate / 25;
    const int limit = count < 31 * rate ? count - rate : 30 * rate;
    int end = limit;
    float best = -1.0f;
    for (int start = 26 * rate; start + frame <= limit; start += frame) {
        float energy = 0.0f;
        for (int i = start; i < start + frame; ++i) energy += samples[i] * samples[i];
        if (best < 0.0f || energy <= best) {
            best = energy;
            end = start + frame / 2;
        }
    }
    return end;
}
