#pragma once
#include "WindowsSupportInternal.hpp"
#include <audioclient.h>
#include <mmdeviceapi.h>

namespace jsti_audio {
// WASAPI only advances a loopback stream while its render endpoint is active.
// A silent stream keeps the endpoint clock running across gaps in other apps'
// playback. The capture client then receives ordinary packets at the device rate.
class LoopbackSilence {
    jsti::Handle ready;
    jsti::COM<IAudioClient> client;
    jsti::COM<IAudioRenderClient> render;
    UINT32 capacity = 0;
    bool started = false;

public:
    ~LoopbackSilence() { if (started) client->Stop(); }

    HANDLE event() const { return ready.value; }

    HRESULT refill() {
        UINT32 used = 0;
        HRESULT hr = client->GetCurrentPadding(&used);
        if (FAILED(hr)) return hr;
        if (used > capacity) return E_UNEXPECTED;
        const UINT32 freeFrames = capacity - used;
        if (!freeFrames) return S_OK;
        BYTE *buffer = nullptr;
        hr = render->GetBuffer(freeFrames, &buffer);
        if (FAILED(hr)) return hr;
        return render->ReleaseBuffer(freeFrames, AUDCLNT_BUFFERFLAGS_SILENT);
    }

    HRESULT start(IMMDevice *output) {
        HRESULT hr = output->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr,
                                      reinterpret_cast<void **>(&client.value));
        if (FAILED(hr)) return hr;
        WAVEFORMATEX *mix = nullptr;
        hr = client->GetMixFormat(&mix);
        if (FAILED(hr)) return hr;
        hr = client->Initialize(AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_EVENTCALLBACK,
                                2000000, 0, mix, nullptr);
        CoTaskMemFree(mix);
        if (FAILED(hr)) return hr;
        ready.value = CreateEventW(nullptr, FALSE, FALSE, nullptr);
        if (!ready.value) return HRESULT_FROM_WIN32(GetLastError());
        hr = client->SetEventHandle(ready.value);
        if (FAILED(hr)) return hr;
        hr = client->GetBufferSize(&capacity);
        if (FAILED(hr)) return hr;
        hr = client->GetService(__uuidof(IAudioRenderClient), reinterpret_cast<void **>(&render.value));
        if (FAILED(hr)) return hr;
        hr = refill();
        if (FAILED(hr)) return hr;
        hr = client->Start();
        started = SUCCEEDED(hr);
        return hr;
    }
};
} // namespace jsti_audio
