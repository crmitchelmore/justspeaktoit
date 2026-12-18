#include "WindowsAudioCaptureInternal.hpp"
#include "WindowsLoopbackSilence.hpp"

namespace {
std::atomic<float> latestCaptureLevel{0.0f};
}

void jsti::publishCaptureLevel(const int16_t *samples, size_t count) noexcept {
    if (!samples || !count) return;
    double sum = 0;
    for (size_t index = 0; index < count; ++index) sum += static_cast<double>(samples[index]) * samples[index];
    const double rms = std::sqrt(sum / static_cast<double>(count)) / 32768.0;
    const double decibels = rms > 0 ? 20.0 * std::log10(rms) : -100.0;
    latestCaptureLevel.store(static_cast<float>(std::clamp((decibels + 50.0) / 50.0, 0.0, 1.0)),
                             std::memory_order_relaxed);
}

float jsti::captureLevel() noexcept { return latestCaptureLevel.load(std::memory_order_relaxed); }

const char *jsti_capture_input_id(const JSTICapture *capture) {
    return capture && !capture->observedInput.empty() ? capture->observedInput.c_str() : nullptr;
}

namespace jsti_audio {
thread_local const JSTICapture *activeCaptureCallback = nullptr;
} // namespace jsti_audio

using namespace jsti_audio;

namespace {
struct Apartment {
    HRESULT result = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    ~Apartment() { if (SUCCEEDED(result)) CoUninitialize(); }
};
struct Scheduling {
    DWORD index = 0;
    HANDLE handle = AvSetMmThreadCharacteristicsW(L"Audio", &index);
    ~Scheduling() { if (handle) AvRevertMmThreadCharacteristics(handle); }
};

} // namespace

void JSTICapture::run(std::promise<std::string> ready) {
    const bool loopback = deviceIdentifier == L"" JSTI_WINDOWS_SYSTEM_OUTPUT;
    const auto audioError = [loopback](const char *operation, HRESULT result) -> std::string {
        if (result == AUDCLNT_E_DEVICE_INVALIDATED || result == AUDCLNT_E_RESOURCES_INVALIDATED) {
            if (loopback) {
                return "The system output disconnected or its configuration changed. "
                       "Choose an available default output in Windows Sound settings and start recording again.";
            }
            return "The microphone disconnected or its configuration changed. "
                   "Recording stopped; choose an available microphone and try again.";
        }
        return jsti::systemError(operation, static_cast<DWORD>(result));
    };
    bool announced = false;
    auto report = [&](const std::string &message) {
        if (owned) {
            bool first = false;
            {
                std::lock_guard<std::mutex> lock(failureMutex);
                if (failure.empty()) { failure = message.substr(0, 1023); first = true; }
            }
            if (first && errorCallback) {
                CaptureCallbackScope scope(this);
                try { errorCallback(message.c_str(), context); } catch (...) { /* C callback boundary. */ }
            }
            if (!announced) { ready.set_value(message); announced = true; }
            return;
        }
        if (!announced) { ready.set_value(message); announced = true; }
        else {
            { std::lock_guard<std::mutex> lock(failureMutex); failure = message; }
            if (errorCallback) {
                CaptureCallbackScope scope(this);
                try { errorCallback(message.c_str(), context); } catch (...) { /* Never cross the C ABI. */ }
            }
        }
    };
    try {
        Apartment apartment;
        jsti::COM<IMMDeviceEnumerator> enumerator;
        jsti::COM<IMMDevice> device;
        jsti::COM<IMMEndpoint> endpoint;
        jsti::COM<IAudioClient> client;
        jsti::COM<IAudioCaptureClient> reader;
        jsti::Handle available;
        std::unique_ptr<BufferedAudioWriter> writer;
        bool clientStarted = false;
        auto finish = [&] {
            if (!owned) return;
            if (!announced || std::uncaught_exceptions()) {
                report("Owned audio capture initialization or capture failed.");
            }
            while (clientStarted) {
                const HRESULT stopped = client->Stop();
                if (SUCCEEDED(stopped)) { clientStarted = false; break; }
                report(audioError("Stopping owned audio capture", stopped));
                owned->failedUntilRetry("The owned audio stream has not stopped; ownership retained.");
            }
            if (writer) {
                owned->finishWriter(*writer);
                if (const char *error = writer->error()) report(error);
            }
            owned->park();
            owned->retireEvents(writer.get(), &available);
        };
        // Park BEFORE destruction of writer/COM/event resources on this same
        // producer thread. Even an early failed open retains its owner.
        ProducerScope<decltype(finish)> terminal{finish};
        if (FAILED(apartment.result)) { report(audioError("Initializing audio capture COM", apartment.result)); return; }
        HRESULT result = CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL,
            __uuidof(IMMDeviceEnumerator), reinterpret_cast<void **>(&enumerator.value));
        if (FAILED(result)) { report(audioError("Finding audio devices", result)); return; }
        result = (loopback || deviceIdentifier.empty())
            ? enumerator->GetDefaultAudioEndpoint(loopback ? eRender : eCapture, loopback ? eMultimedia : eCommunications, &device.value)
            : enumerator->GetDevice(deviceIdentifier.c_str(), &device.value);
        if (FAILED(result)) {
            report(loopback ? audioError("Opening the default system audio output", result) : deviceIdentifier.empty() ? audioError("Opening the default communications microphone", result)
                : "The selected microphone is no longer available. Choose an available microphone; no fallback was used.");
            return;
        }
        DWORD deviceState = 0;
        result = device->GetState(&deviceState);
        if (FAILED(result) || !(deviceState & DEVICE_STATE_ACTIVE)) {
            report(loopback ? "The default system audio output is disconnected or disabled." : "The selected microphone is disconnected or disabled. Choose an active microphone; no fallback was used.");
            return;
        }
        result = device->QueryInterface(__uuidof(IMMEndpoint), reinterpret_cast<void **>(&endpoint.value));
        EDataFlow flow = eAll;
        if (FAILED(result) || FAILED(endpoint->GetDataFlow(&flow)) || flow != (loopback ? eRender : eCapture)) {
            report(loopback ? "The selected system audio endpoint is not an output." : "The selected endpoint is not a microphone. Choose an input device; no fallback was used.");
            return;
        }
        // Published by the ready promise, immutable until the next start.
        observedInput.clear();
        LPWSTR identifier = nullptr;
        if (!loopback && SUCCEEDED(device->GetId(&identifier)) && identifier) {
            try { observedInput = jsti::utf8(identifier); } catch (...) { observedInput.clear(); }
        }
        CoTaskMemFree(identifier);
        result = device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, reinterpret_cast<void **>(&client.value));
        if (FAILED(result)) { report(audioError("Activating audio endpoint", result)); return; }
        WAVEFORMATEX format{};
        format.wFormatTag = WAVE_FORMAT_PCM;
        format.nChannels = 1;
        format.nSamplesPerSec = sampleRate;
        format.wBitsPerSample = 16;
        format.nBlockAlign = 2;
        format.nAvgBytesPerSec = sampleRate * format.nBlockAlign;
        // The Windows audio engine converts channels and sample rate straight
        // to the selected rate in one pass; no second 16-to-24 kHz pass, Swift
        // allocation or hand-written low-quality resampler here.
        result = client->Initialize(AUDCLNT_SHAREMODE_SHARED,
            (loopback ? AUDCLNT_STREAMFLAGS_LOOPBACK : 0) | AUDCLNT_STREAMFLAGS_EVENTCALLBACK | AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM |
                AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY,
            2000000, 0, &format, nullptr);
        if (FAILED(result)) {
            const std::string operation = "Configuring " + std::to_string(sampleRate) + " Hz PCM audio capture";
            report(audioError(operation.c_str(), result));
            return;
        }
        available.value = CreateEventW(nullptr, FALSE, FALSE, nullptr);
        if (!available.value) { report(jsti::systemError("Creating capture event")); return; }
        result = client->SetEventHandle(available.value);
        if (FAILED(result)) { report(audioError("Registering capture event", result)); return; }
        UINT32 capacity = 0;
        result = client->GetBufferSize(&capacity);
        // An unexpected driver allocation must never cause unbounded growth.
        // The bound is ten seconds at the selected rate: 160000 or 240000 samples.
        const UINT32 maximumCapacity = sampleRate * 10;
        if (FAILED(result) || capacity == 0 || capacity > maximumCapacity) {
            report("The audio driver returned an invalid or excessive capture buffer."); return;
        }
        std::vector<int16_t> packet(capacity);
        writer = std::make_unique<BufferedAudioWriter>(callback, context, this, sampleRate, frameMilliseconds);
        auto enqueue = [](const int16_t *samples, size_t count, void *value) {
            static_cast<BufferedAudioWriter *>(value)->append(samples, count);
        };
        Frames frames(sampleRate, enqueue, writer.get(), frameMilliseconds);
        result = client->GetService(__uuidof(IAudioCaptureClient), reinterpret_cast<void **>(&reader.value));
        if (FAILED(result)) { report(audioError("Opening audio capture stream", result)); return; }
        Scheduling scheduling;
        // MMCSS is an optimisation. Capture still works at normal priority
        // when the scheduler service is unavailable or disabled by policy.
        LoopbackSilence loopbackSilence;
        if (loopback) {
            result = loopbackSilence.start(device.value);
            if (FAILED(result)) { report(audioError("Starting system audio clock", result)); return; }
        }
        result = client->Start();
        if (FAILED(result)) { report(audioError("Starting audio capture", result)); return; }
        clientStarted = true;
        ready.set_value({});
        announced = true;
        bool firstPacket = true;
        std::string streamFailure;
        auto drain = [&]() -> bool {
            UINT32 next = 0;
            while (true) {
                HRESULT hr = reader->GetNextPacketSize(&next);
                if (FAILED(hr)) { streamFailure = audioError("Reading capture packet size", hr); return false; }
                if (!next) return true;
                BYTE *data = nullptr;
                UINT32 count = 0;
                DWORD flags = 0;
                hr = reader->GetBuffer(&data, &count, &flags, nullptr, nullptr);
                if (FAILED(hr)) { streamFailure = audioError("Reading capture packet", hr); return false; }
                if (!count) return true;
                if (count > capacity) {
                    reader->ReleaseBuffer(count);
                    streamFailure = "The capture packet exceeded its negotiated buffer capacity.";
                    return false;
                }
                const bool silence = (flags & AUDCLNT_BUFFERFLAGS_SILENT) != 0;
                if (!silence && !data) {
                    reader->ReleaseBuffer(count);
                    streamFailure = "The audio endpoint returned an empty audio packet.";
                    return false;
                }
                if (!silence) std::memcpy(packet.data(), data, count * sizeof(int16_t));
                hr = reader->ReleaseBuffer(count);
                if (FAILED(hr)) { streamFailure = audioError("Releasing capture packet", hr); return false; }
                // Loopback drivers can flag the first packet after playback resumes.
                if (!loopback && !firstPacket && (flags & AUDCLNT_BUFFERFLAGS_DATA_DISCONTINUITY)) {
                    streamFailure = "The microphone lost audio frames. Recording stopped to avoid an incomplete transcript.";
                    return false;
                }
                firstPacket = false;
                // Publish after releasing the driver buffer; Swift runs only on the writer thread.
                frames.append(silence ? nullptr : packet.data(), count);
                if (const char *error = writer->error()) { streamFailure = error; return false; }
            }
        };
        HANDLE events[] = {stop.value, available.value, loopbackSilence.event()};
        while (true) {
            const DWORD wait = WaitForMultipleObjects(loopback ? 3 : 2, events, FALSE, 5000);
            if (wait == WAIT_OBJECT_0) break;
            if (wait != WAIT_OBJECT_0 + 1 && !(loopback && wait == WAIT_OBJECT_0 + 2)) {
                streamFailure = wait == WAIT_TIMEOUT ? "The audio endpoint stopped producing events for five seconds."
                                                     : jsti::systemError("Waiting for capture audio");
                break;
            }
            // Service both clients on either event so neither can starve.
            if (loopback) {
                result = loopbackSilence.refill();
                if (FAILED(result)) { streamFailure = audioError("Maintaining system audio clock", result); break; }
            }
            if (!drain()) break;
        }
        result = client->Stop();
        if (SUCCEEDED(result)) clientStarted = false;
        if (FAILED(result) && streamFailure.empty()) streamFailure = audioError("Stopping audio capture", result);
        if (streamFailure.empty()) drain();
        frames.flush();
        // The producer is finished. Drain all accepted frames, including the
        // final partial frame, before allowing stop/destroy to return.
        if (owned) owned->finishWriter(*writer);
        else writer->finish();
        if (const char *error = writer->error(); error && streamFailure.empty()) streamFailure = error;
        SecureZeroMemory(packet.data(), packet.size() * sizeof(int16_t));
        if (!streamFailure.empty()) report(streamFailure);
    } catch (const std::exception &) {
        report("Audio capture failed while allocating or managing native resources.");
    }
}

namespace jsti_audio {
// Shared constructor: validates the callback, rate and identifier without
// touching any device. Hardware is only activated by jsti_capture_start.
JSTICapture *createCapture(const char *deviceID, uint32_t sampleRate, uint32_t frameMilliseconds,
                           JSTIAudioCallback callback,
                           JSTIAudioErrorCallback errorCallback, void *context, char *error, size_t errorCapacity) {
    try {
        if (!callback) { jsti::fail("No audio callback supplied.", error, errorCapacity); return nullptr; }
        if (!supportedSampleRate(sampleRate)) {
            // The numeric rate is caller configuration, never a secret.
            jsti::fail("Unsupported capture sample rate " + std::to_string(sampleRate) +
                       " Hz. Only 16000 Hz and 24000 Hz PCM16 mono capture are supported.", error, errorCapacity);
            return nullptr;
        }
        if (!supportedFrameMilliseconds(frameMilliseconds)) {
            jsti::fail("Unsupported capture frame duration " + std::to_string(frameMilliseconds) +
                       " ms. Only 20 ms and 100 ms capture frames are supported.", error, errorCapacity);
            return nullptr;
        }
        std::wstring identifier;
        if (!jsti::wide(deviceID ? deviceID : "", identifier) || identifier.size() > 32767) {
            jsti::fail("The audio device identifier is not valid UTF-8 or is too long.", error, errorCapacity);
            return nullptr;
        }
        auto capture = new (std::nothrow) JSTICapture(
            callback, errorCallback, context, std::move(identifier), sampleRate, frameMilliseconds);
        if (!capture) { jsti::fail("Could not allocate audio capture.", error, errorCapacity); return nullptr; }
        // Success never leaves a stale message from an earlier failure behind.
        if (error && errorCapacity) error[0] = 0;
        return capture;
    } catch (const std::exception &) {
        jsti::fail("Could not retain the selected audio device identifier.", error, errorCapacity);
        return nullptr;
    }
}
} // namespace jsti_audio

JSTICapture *jsti_capture_create(JSTIAudioCallback callback, JSTIAudioErrorCallback errorCallback, void *context) {
    return createCapture(nullptr, defaultSampleRate, defaultFrameMilliseconds, callback, errorCallback, context, nullptr, 0);
}

JSTICapture *jsti_capture_create_with_device(const char *deviceID, JSTIAudioCallback callback,
                                             JSTIAudioErrorCallback errorCallback, void *context,
                                             char *error, size_t errorCapacity) {
    return createCapture(deviceID, defaultSampleRate, defaultFrameMilliseconds, callback, errorCallback, context, error, errorCapacity);
}

JSTICapture *jsti_capture_create_with_format(const char *deviceID, uint32_t sampleRate, JSTIAudioCallback callback,
                                             JSTIAudioErrorCallback errorCallback, void *context,
                                             char *error, size_t errorCapacity) {
    return createCapture(deviceID, sampleRate, defaultFrameMilliseconds, callback, errorCallback, context, error, errorCapacity);
}

JSTICapture *jsti_capture_create_with_options(const char *deviceID, uint32_t sampleRate, uint32_t frameMilliseconds,
                                              JSTIAudioCallback callback, JSTIAudioErrorCallback errorCallback,
                                              void *context, char *error, size_t errorCapacity) {
    return createCapture(deviceID, sampleRate, frameMilliseconds, callback, errorCallback, context, error, errorCapacity);
}

int jsti_capture_start(JSTICapture *capture, char *error, size_t capacity) {
    if (!capture) return jsti::fail("No audio capture instance.", error, capacity);
    if (capture->owned) return jsti::fail("Owned capture requires its owned control API.", error, capacity);
    if (capture->worker.joinable()) return jsti::fail("Audio capture is already started. Stop it before restarting.", error, capacity);
    if (!capture->stop.value) capture->stop.value = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (!capture->stop.value) return jsti::fail(jsti::systemError("Creating capture stop event"), error, capacity);
    ResetEvent(capture->stop.value);
    { std::lock_guard<std::mutex> lock(capture->failureMutex); capture->failure.clear(); }
    try {
        std::promise<std::string> ready;
        auto initialized = ready.get_future();
        capture->worker = std::thread(&JSTICapture::run, capture, std::move(ready));
        const std::string failure = initialized.get();
        if (!failure.empty()) { capture->worker.join(); return jsti::fail(failure, error, capacity); }
        return 0;
    } catch (const std::exception &) {
        if (capture->worker.joinable()) { SetEvent(capture->stop.value); capture->worker.join(); }
        return jsti::fail("Could not create the audio capture thread.", error, capacity);
    }
}

int jsti_capture_stop(JSTICapture *capture, char *error, size_t capacity) {
    if (!capture) return jsti::fail("No audio capture instance.", error, capacity);
    if (capture->owned) return jsti::fail("Owned capture requires its owned control API.", error, capacity);
    if (activeCaptureCallback == capture) {
        return jsti::fail("Audio capture stop must run outside its capture and writer callbacks.", error, capacity);
    }
    if (capture->worker.joinable()) {
        if (capture->worker.get_id() == std::this_thread::get_id()) {
            return jsti::fail("Audio capture stop must run outside its audio callback.", error, capacity);
        }
        if (!SetEvent(capture->stop.value)) return jsti::fail(jsti::systemError("Signalling capture stop"), error, capacity);
        capture->worker.join();
    }
    std::lock_guard<std::mutex> lock(capture->failureMutex);
    return capture->failure.empty() ? 0 : jsti::fail(capture->failure, error, capacity);
}

void jsti_capture_destroy(JSTICapture *capture) {
    if (!capture) return;
    if (capture->owned) return;
    // Refuse a self-join/use-after-free; the caller must destroy on its owner queue.
    if (activeCaptureCallback == capture ||
        (capture->worker.joinable() && capture->worker.get_id() == std::this_thread::get_id())) return;
    jsti_capture_stop(capture, nullptr, 0);
    delete capture;
}
