#pragma once

#ifndef _WIN32
#error CWindowsSupport must only be included in Windows builds.
#endif

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#ifndef NOMINMAX
#define NOMINMAX
#endif
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif
#include <windows.h>
#include <algorithm>
#include <cstdint>
#include <cstring>
#include <memory>
#include <string>
#include <limits>

namespace jsti {
namespace accessibility {
// UI thread: speaks `text` through UI Automation notifications (Narrator, NVDA, JAWS),
// raised from the provider `attach` gives the element's top-level window.
void announce(HWND element, const std::wstring &text, bool important);
// Window's own thread: makes top-level `window` serve the provider announcements
// are raised from. Call at creation so clients see it before the first announcement.
void attach(HWND window);
bool attached(HWND window);
// Gives `control` an accessible name of its own (an MSAA/UIA annotation) when
// no static label can precede it; the audit accepts it as labelled.
bool name(HWND control, const wchar_t *text);
// UI thread: checks that every shown, focusable child of `root` has a unique
// AutomationId and an accessible name. Returns the number checked, or -1 with `failure`.
int audit(HWND root, std::string &failure);
} // namespace accessibility

// The latest microphone frame's loudness for the recording HUD's meter: 0 at
// or below -50 dBFS, 1 at full scale. The capture thread publishes it with one
// relaxed atomic store per frame; the UI thread reads it while drawing.
void publishCaptureLevel(const int16_t *samples, size_t count) noexcept;
float captureLevel() noexcept;

// Exclusive private staging file, opened read/write with DELETE access so a
// failed producer can remove its own file by handle rather than following a
// mutable pathname. The caller owns the handle; INVALID_HANDLE_VALUE fails.
HANDLE createPrivateFileHandle(const char *path, std::string &error);

inline int fail(const std::string &message, char *error, size_t capacity) {
    if (error && capacity) {
        const size_t count = std::min(message.size(), capacity - 1);
        std::memcpy(error, message.data(), count);
        error[count] = 0;
    }
    return -1;
}

inline std::string systemError(const char *operation, DWORD code = GetLastError()) {
    // Numeric native codes are stable and never contain user data or credentials.
    return std::string(operation) + " failed (Windows error " + std::to_string(code) + ").";
}

inline bool wide(const char *text, std::wstring &result) {
    if (!text) return false;
    const size_t length = std::strlen(text);
    if (length > static_cast<size_t>((std::numeric_limits<int>::max)())) return false;
    if (!length) { result.clear(); return true; }
    const int size = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text, static_cast<int>(length), nullptr, 0);
    if (!size) return false;
    result.resize(size);
    return MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text, static_cast<int>(length), &result[0], size) != 0;
}

// The multiline EDIT control needs CRLF; the host speaks LF.
inline std::wstring editLines(const std::wstring &text) {
    std::wstring result;
    result.reserve(text.size() + text.size() / 16);
    for (wchar_t character : text) {
        if (character == L'\r') continue;
        if (character == L'\n') result += L'\r';
        result += character;
    }
    return result;
}

inline std::string utf8(const std::wstring &text) {
    if (text.empty()) return {};
    if (text.size() > static_cast<size_t>((std::numeric_limits<int>::max)())) return {};
    const int size = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text.data(),
                                       static_cast<int>(text.size()), nullptr, 0, nullptr, nullptr);
    if (!size) return {};
    std::string result(size, 0);
    WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text.data(), static_cast<int>(text.size()),
                        &result[0], size, nullptr, nullptr);
    return result;
}

struct Handle {
    HANDLE value = nullptr;
    ~Handle() { if (value && value != INVALID_HANDLE_VALUE) CloseHandle(value); }
    Handle() = default;
    Handle(const Handle &) = delete;
    Handle &operator=(const Handle &) = delete;
};

template<class T> struct COM {
    T *value = nullptr;
    ~COM() { if (value) value->Release(); }
    T *operator->() const { return value; }
    COM() = default;
    COM(const COM &) = delete;
    COM &operator=(const COM &) = delete;
};

// A model file read on a thread of its own (WindowsModelStream.cpp). A read
// from a network share or a pipe can stall indefinitely, so the speech
// runtime, which holds its lock while whisper.cpp loads, never reads the file:
// it waits only on the stream's buffers, and `cancelled(data)` ends every wait.
enum class ModelStreamFailure { none, unopened, notAFile, readError, cannotPin };
constexpr size_t modelStreamChunk = static_cast<size_t>(1) << 20;
constexpr size_t modelStreamPrefix = static_cast<size_t>(2) << 20;
struct ModelStreamState;
class ModelStream {
public:
    using Cancelled = bool (*)(void *data);
    ModelStream() = default;
    ModelStream(const ModelStream &) = delete;
    ModelStream &operator=(const ModelStream &) = delete;
    // Stops the reader at its next step; a reader blocked in a read frees the
    // stream once that read returns.
    ~ModelStream();
    // Starts reading `path`; false, with `error`, when no reader could start.
    bool open(const std::wstring &path, std::string &error, bool pinForReopen = false);
    // After a successful read, the resolved local file stays read-only and
    // non-replaceable until the stream is released. For path-only decoders.
    std::string pinnedPath() const;
    // Waits until `bytes` are buffered or the file ended or failed; false
    // when cancelled first.
    bool wait(size_t bytes, Cancelled cancelled, void *data);
    // Copies up to `size` bytes in order, waiting for the reader. Stops short
    // at the end of the file, on a read error, or, setting `wasCancelled`,
    // when it would wait after cancellation.
    size_t take(void *output, size_t size, Cancelled cancelled, void *data, bool &wasCancelled);
    ModelStreamFailure failure() const;

private:
    std::shared_ptr<ModelStreamState> state;
};
} // namespace jsti
