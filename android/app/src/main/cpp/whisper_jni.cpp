// JNI bridge for Whisper, Parakeet and Cohere. A session owns one decoder context; Kotlin
// opens it, transcribes one recording, then frees it. nativeAbort may run on another thread while
// nativeTranscribe is running; nativeFree runs only after nativeTranscribe has returned.
#include <android/log.h>
#include <jni.h>

#include <atomic>
#include <memory>
#include <string>

#include "whisper.h"
#include "parakeet.h"
#include "ParakeetDecode.h"
#ifdef JSTI_COHERE
#include "Cohere/Cohere.h"
#endif

namespace {

constexpr const char *kTag = "JstiWhisper";
constexpr JSTIParakeetDecoder tdt = {
    parakeet_full_default_params, parakeet_full, parakeet_full_n_segments, parakeet_full_get_segment_text
};

struct Session {
    whisper_context *context = nullptr;
    parakeet_context *parakeet = nullptr;
#ifdef JSTI_COHERE
    void *cohere = nullptr;
#endif
    std::atomic<bool> abort{false};

    ~Session() {
        if (context) whisper_free(context);
        if (parakeet) parakeet_free(parakeet);
#ifdef JSTI_COHERE
        if (cohere) jsti_cohere_v1()->release(cohere);
#endif
    }
};

Session *fromHandle(jlong handle) { return reinterpret_cast<Session *>(handle); }

void logToAndroid(ggml_log_level level, const char *text, void *) {
    if (level == GGML_LOG_LEVEL_ERROR) {
        __android_log_write(ANDROID_LOG_ERROR, kTag, text);
    } else if (level == GGML_LOG_LEVEL_WARN) {
        __android_log_write(ANDROID_LOG_WARN, kTag, text);
    }
}

bool shouldAbort(void *userData) {
    return static_cast<Session *>(userData)->abort.load(std::memory_order_relaxed);
}

std::string utf8(JNIEnv *env, jstring value) {
    if (value == nullptr) return {};
    const char *chars = env->GetStringUTFChars(value, nullptr);
    if (chars == nullptr) return {};
    std::string result(chars);
    env->ReleaseStringUTFChars(value, chars);
    return result;
}

int decode(Session *session, const float *pcm, int count, const std::string &languageCode, int threads,
           std::string &text) {
    auto append = [](void *out, const char *segment) { static_cast<std::string *>(out)->append(segment); };
#ifdef JSTI_COHERE
    if (session->cohere) {
        const char *error = jsti_cohere_v1()->decode(session->cohere, pcm, count, languageCode.c_str(), threads,
                                                     shouldAbort, session, append, &text);
        if (error && !shouldAbort(session)) __android_log_write(ANDROID_LOG_ERROR, kTag, error);
        return error ? -1 : 0;
    }
#endif
    if (session->parakeet) {
        return jsti_parakeet_decode(
            &tdt, session->parakeet, pcm, count, threads, shouldAbort, session, append, &text);
    }

    whisper_full_params params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    params.n_threads = threads;
    params.translate = false;
    params.no_timestamps = true;
    params.print_progress = false;
    params.print_realtime = false;
    params.print_special = false;
    params.print_timestamps = false;
    // An unknown or missing code lets the model detect the language.
    params.language = (!languageCode.empty() && whisper_lang_id(languageCode.c_str()) >= 0)
                          ? languageCode.c_str()
                          : "auto";
    params.abort_callback = shouldAbort;
    params.abort_callback_user_data = session;

    const int status = whisper_full(session->context, params, pcm, count);
    if (status != 0 || shouldAbort(session)) return status;

    const int segments = whisper_full_n_segments(session->context);
    for (int index = 0; index < segments; ++index) {
        const char *segment = whisper_full_get_segment_text(session->context, index);
        if (segment != nullptr) text += segment;
    }
    return 0;
}

}  // namespace

extern "C" {

JNIEXPORT jlong JNICALL
Java_com_justspeaktoit_android_local_WhisperNative_nativeOpen(
    JNIEnv *env, jclass, jstring path, jint decoder) {
    const std::string modelPath = utf8(env, path);
    if (modelPath.empty()) return 0;
    auto session = std::make_unique<Session>();
    if (decoder == JSTI_ASR_PARAKEET) {
        parakeet_log_set(logToAndroid, nullptr);
        session->parakeet = parakeet_init_from_file_with_params(modelPath.c_str(), {false, 0});
        if (!session->parakeet) return 0;
    } else if (decoder == JSTI_ASR_WHISPER) {
        whisper_log_set(logToAndroid, nullptr);
        whisper_context_params params = whisper_context_default_params();
        params.use_gpu = false;
        session->context = whisper_init_from_file_with_params(modelPath.c_str(), params);
        if (!session->context) return 0;
#ifdef JSTI_COHERE
    } else if (decoder == JSTI_ASR_COHERE && jsti_cohere_supported(jsti_cohere_v1())) {
        const char *error = jsti_cohere_v1()->load(modelPath.c_str(), &session->cohere);
        if (error) {
            __android_log_write(ANDROID_LOG_ERROR, kTag, error);
            return 0;
        }
#endif
    } else {
        return 0;
    }
    return reinterpret_cast<jlong>(session.release());
}

// Returns the transcript as UTF-8 bytes (Kotlin decodes them): segments can end inside a multi-byte
// character, and NewStringUTF accepts only modified UTF-8. Null means failed or aborted.
JNIEXPORT jbyteArray JNICALL
Java_com_justspeaktoit_android_local_WhisperNative_nativeTranscribe(
    JNIEnv *env, jclass, jlong handle, jfloatArray samples, jstring language, jint threads) {
    Session *session = fromHandle(handle);
    if (session == nullptr || samples == nullptr) return nullptr;
    const std::string languageCode = utf8(env, language);
    const jsize count = env->GetArrayLength(samples);
    jfloat *pcm = env->GetFloatArrayElements(samples, nullptr);
    if (pcm == nullptr) return nullptr;
    std::string text;
    const int status = decode(session, pcm, count, languageCode, threads > 0 ? threads : 1, text);
    env->ReleaseFloatArrayElements(samples, pcm, JNI_ABORT);
    if (status != 0 || shouldAbort(session)) return nullptr;

    jbyteArray bytes = env->NewByteArray(static_cast<jsize>(text.size()));
    if (bytes == nullptr) return nullptr;
    env->SetByteArrayRegion(bytes, 0, static_cast<jsize>(text.size()),
                            reinterpret_cast<const jbyte *>(text.data()));
    return bytes;
}

JNIEXPORT void JNICALL
Java_com_justspeaktoit_android_local_WhisperNative_nativeAbort(JNIEnv *, jclass, jlong handle) {
    Session *session = fromHandle(handle);
    if (session != nullptr) session->abort.store(true);
}

JNIEXPORT void JNICALL
Java_com_justspeaktoit_android_local_WhisperNative_nativeFree(JNIEnv *, jclass, jlong handle) {
    delete fromHandle(handle);
}

}  // extern "C"
