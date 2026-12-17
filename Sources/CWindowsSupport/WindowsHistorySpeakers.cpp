#include "include/CWindowsSupport.h"
#include "WindowsSupportInternal.hpp"
#include "WindowsWindowChrome.hpp"
#include "WindowsWindowInternal.hpp"
#include <algorithm>
#include <mutex>
#include <vector>

// Name speakers (F56): the speaker labels the host listed for a History record
// and the dialog that names one of them. The host replaces the label in the
// record's transcripts, so the name syncs with the text.

namespace {
enum Control { introID = 1000, speakerLabelID, speakerID, nameLabelID, nameID, problemID, youID };
constexpr DWORD windowStyle = WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_THICKFRAME;
constexpr DWORD windowExStyle = WS_EX_DLGMODALFRAME | WS_EX_CONTROLPARENT;
constexpr int minimumClientWidth = 460, minimumClientHeight = 270;
constexpr int maximumNameLength = 40;

struct Speakers {
    std::string record;
    std::vector<std::wstring> labels;
    std::vector<std::wstring> recentNames;
};
std::mutex speakersMutex;
Speakers speakers;

std::vector<std::wstring> lines(const std::wstring &all) {
    std::vector<std::wstring> result;
    size_t start = 0;
    while (start <= all.size() && !all.empty()) {
        const size_t end = all.find(L'\n', start);
        const std::wstring line = all.substr(start, end == std::wstring::npos ? std::wstring::npos : end - start);
        if (!line.empty()) result.push_back(line);
        if (end == std::wstring::npos) break;
        start = end + 1;
    }
    return result;
}

struct Dialog {
    Speakers config;
    HWND owner = nullptr;
    HFONT font = nullptr;
    HWND focus = nullptr;
    std::vector<HWND> controls;
};

using jsti::chrome::scale;

void speakersLayout(HWND window) {
    RECT bounds{};
    GetClientRect(window, &bounds);
    auto at = [&](int value) { return scale(window, value); };
    const int margin = at(20), button = at(32), gap = at(10), buttonWidth = at(110);
    const int width = static_cast<int>(bounds.right) - 2 * margin;
    auto move = [&](int id, int x, int y, int w, int h) { MoveWindow(GetDlgItem(window, id), x, y, w, h, TRUE); };
    move(introID, margin, at(16), width, at(40));
    move(speakerLabelID, margin, at(62), width, at(22));
    move(speakerID, margin, at(86), width, at(200));
    move(nameLabelID, margin, at(122), width, at(22));
    move(nameID, margin, at(146), width, at(160));
    move(problemID, margin, at(178), width, at(22));
    const int top = static_cast<int>(bounds.bottom) - margin - button;
    const int right = static_cast<int>(bounds.right) - margin;
    move(youID, margin, top, buttonWidth, button);
    move(IDOK, right - 2 * buttonWidth - gap, top, buttonWidth, button);
    move(IDCANCEL, right - buttonWidth, top, buttonWidth, button);
}

void speakersRefreshFont(HWND window, Dialog &dialog) { jsti::chrome::refreshDialogFont(window, dialog.controls, dialog.font); }

bool speakersCreateControls(HWND window, Dialog &dialog) {
    auto add = [&](const wchar_t *kind, const wchar_t *text, DWORD style, int id) {
        HWND control = CreateWindowExW(wcscmp(kind, L"EDIT") == 0 ? WS_EX_CLIENTEDGE : 0, kind, text,
            WS_CHILD | WS_VISIBLE | style, 0, 0, 10, 10, window, reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)),
            GetModuleHandleW(nullptr), nullptr);
        if (control) dialog.controls.push_back(control);
        return control != nullptr;
    };
    const bool okay =
        add(L"STATIC", L"Choose a speaker and type their name. The name replaces the label in this transcript "
            L"and syncs with it.", SS_LEFT, introID) &&
        add(L"STATIC", L"&Speaker", 0, speakerLabelID) &&
        add(L"COMBOBOX", L"", CBS_DROPDOWNLIST | WS_VSCROLL | WS_TABSTOP, speakerID) &&
        add(L"STATIC", L"&Name", 0, nameLabelID) &&
        add(L"COMBOBOX", L"", CBS_DROPDOWN | CBS_AUTOHSCROLL | WS_VSCROLL | WS_TABSTOP, nameID) &&
        add(L"STATIC", L"", SS_LEFT, problemID) &&
        add(L"BUTTON", L"This is &me", BS_PUSHBUTTON | WS_TABSTOP, youID) &&
        add(L"BUTTON", L"Sa&ve", BS_DEFPUSHBUTTON | WS_GROUP | WS_TABSTOP, IDOK) &&
        add(L"BUTTON", L"Cancel", BS_PUSHBUTTON | WS_TABSTOP, IDCANCEL);
    if (!okay) return false;
    for (const auto &label : dialog.config.labels) {
        SendDlgItemMessageW(window, speakerID, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(label.c_str()));
    }
    SendDlgItemMessageW(window, speakerID, CB_SETCURSEL, 0, 0);
    SendDlgItemMessageW(window, nameID, CB_LIMITTEXT, 4 * maximumNameLength, 0);
    // Names from recent History: pick one or type a new name.
    for (const auto &name : dialog.config.recentNames) {
        const auto &labels = dialog.config.labels;
        if (std::find(labels.begin(), labels.end(), name) != labels.end()) continue;
        SendDlgItemMessageW(window, nameID, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(name.c_str()));
    }
    speakersRefreshFont(window, dialog);
    speakersLayout(window);
    return true;
}

std::wstring speakersControlText(HWND window, int id) {
    const HWND control = GetDlgItem(window, id);
    const int length = GetWindowTextLengthW(control);
    std::wstring text(static_cast<size_t>(length) + 1, 0);
    const int copied = GetWindowTextW(control, &text[0], length + 1);
    text.resize(static_cast<size_t>(std::max(copied, 0)));
    return text;
}

void close(HWND window) {
    const HWND owner = GetWindow(window, GW_OWNER);
    if (owner) EnableWindow(owner, TRUE);
    DestroyWindow(window);
}

// SpeakerTranscript.validName: trimmed, 1 to 40 characters, no colon or line break.
std::wstring validName(const std::wstring &name) {
    const size_t first = name.find_first_not_of(L" \t");
    if (first == std::wstring::npos) return L"";
    const std::wstring trimmed = name.substr(first, name.find_last_not_of(L" \t") - first + 1);
    // Characters as Swift counts them, roughly: no low surrogates or combining marks.
    size_t characters = 0;
    for (wchar_t unit : trimmed) {
        if ((unit >= 0xDC00 && unit <= 0xDFFF) || (unit >= 0x0300 && unit <= 0x036F)) continue;
        ++characters;
    }
    if (characters > static_cast<size_t>(maximumNameLength) || trimmed.find_first_of(L":\r\n\u000B\u000C\u0085\u2028\u2029") !=
        std::wstring::npos) return L"";
    return trimmed;
}

void submit(HWND window, Dialog &dialog, const std::wstring &entered) {
    const std::wstring name = validName(entered);
    if (name.empty()) {
        SetDlgItemTextW(window, problemID, L"Use a name of up to 40 characters without a colon.");
        SetFocus(GetDlgItem(window, nameID));
        return;
    }
    const LRESULT index = SendDlgItemMessageW(window, speakerID, CB_GETCURSEL, 0, 0);
    const auto &labels = dialog.config.labels;
    if (index < 0 || static_cast<size_t>(index) >= labels.size()) return;
    const auto &selected = labels[static_cast<size_t>(index)];
    if (selected != name && std::find(labels.begin(), labels.end(), name) != labels.end()) {
        const std::wstring warning = L"Both speakers will be called \u201c" + name +
            L"\u201d. If only one speaker remains, you can no longer rename them.\n\nMerge these speakers?";
        if (MessageBoxW(window, warning.c_str(), L"Merge speakers?", MB_YESNO | MB_ICONWARNING | MB_DEFBUTTON2)
            != IDYES) return;
    }
    const std::string label = jsti::utf8(selected);
    const std::string utf8Name = jsti::utf8(name);
    if (label.empty() || utf8Name.empty()) return;
    const std::string text = dialog.config.record + "\n" + label + "\n" + utf8Name;
    close(window);
    if (dialog.owner) emit(dialog.owner, JSTI_EVENT_HISTORY_RENAME_SPEAKER, text.c_str());
}

void apply(HWND window, Dialog &dialog) { submit(window, dialog, speakersControlText(window, nameID)); }

constexpr jsti::chrome::DialogFrame dialogFrame{
    minimumClientWidth, minimumClientHeight, windowStyle, windowExStyle, nameID, IDOK};

bool handle(HWND window, Dialog &dialog, UINT message, WPARAM wparam, LPARAM, LRESULT &) {
    if (message != WM_COMMAND) return false;
    if (LOWORD(wparam) == youID && HIWORD(wparam) == BN_CLICKED) {
        submit(window, dialog, L"You");
        return true;
    }
    return jsti::chrome::dialogCommand(window, dialog, wparam, apply, close);
}

const jsti::chrome::DialogProcedure<Dialog> dialogParts{
    dialogFrame, speakersLayout, speakersRefreshFont, speakersCreateControls, close, handle};

LRESULT CALLBACK speakersProcedure(HWND window, UINT message, WPARAM wparam, LPARAM lparam) {
    return jsti::chrome::dialogProcedure(dialogParts, window, message, wparam, lparam);
}
} // namespace

bool jsti_history_speakers_available(const std::string &record) {
    std::lock_guard<std::mutex> lock(speakersMutex);
    return !record.empty() && speakers.record == record && !speakers.labels.empty();
}

void jsti_show_history_speakers(HWND owner, const std::string &record) {
    Dialog dialog;
    {
        std::lock_guard<std::mutex> lock(speakersMutex);
        if (record.empty() || speakers.record != record || speakers.labels.empty()) return;
        dialog.config = speakers;
    }
    dialog.owner = owner;
    HWND window = jsti::chrome::createOwnedDialog(owner, L"JustSpeakToItHistorySpeakers", speakersProcedure,
        L"Name speakers — Just Speak to It", 500, 310, windowStyle, windowExStyle, &dialog);
    if (!window) {
        jsti_window_update(jsti::systemError("Opening Name speakers").c_str(), nullptr, -1);
        return;
    }
    jsti::chrome::runModalDialog(owner, window, nameID, close, "Name speakers");
}

int jsti_window_set_history_speakers(const char *recordID, const char *labels) {
    if (!recordID || !labels) return -1;
    try {
        std::wstring all;
        if (!jsti::wide(labels, all)) return -1;
        std::lock_guard<std::mutex> lock(speakersMutex);
        speakers.record = recordID;
        speakers.labels = lines(all);
    } catch (const std::exception &) { return -1; }
    jsti_window_update(nullptr, nullptr, -1);
    return 0;
}

int jsti_window_set_history_speaker_names(const char *names) {
    if (!names) return -1;
    try {
        std::wstring all;
        if (!jsti::wide(names, all)) return -1;
        std::lock_guard<std::mutex> lock(speakersMutex);
        speakers.recentNames = lines(all);
    } catch (const std::exception &) { return -1; }
    return 0;
}
