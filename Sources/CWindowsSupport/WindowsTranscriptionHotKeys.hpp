#pragma once

#include "include/CWindowsSupport.h"
#include "WindowsSupportInternal.hpp"
#include <vector>

namespace jsti::transcription {
struct Row {
    std::wstring title;
    UINT modifiers, key;
    bool enabled;
    // Stable even if an earlier row is removed while WM_HOTKEY is queued.
    int id() const { return static_cast<int>(0x100 + modifiers * 256 + key); }
};

struct Editor {
    uint64_t revision = 0;
    std::vector<Row> rows, keys;
    JSTITranscriptionEditCallback callback = nullptr;
    void *context = nullptr;
};
Editor snapshot();
void clear();
void show(HWND owner, Editor editor);
} // namespace jsti::transcription
