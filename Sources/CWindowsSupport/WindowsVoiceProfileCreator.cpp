#include "WindowsVoiceSourcesInternal.hpp"
#include "WindowsWindowChrome.hpp"
#include <commdlg.h>
#include <objbase.h>
#include <deque>
#include <optional>

namespace {
using jsti::chrome::scale;
enum { nameLabel = 2600, nameID, languageLabel, languageID, referenceID, chooseID,
       transcriptLabel, transcriptID, consentID, saveID, recordID, previewID, transcribeID, addID, statusID, profilesLabel, profilesID, removeID };
struct Form {
    jsti::voiceSources::Dialog &source;
    std::string reference;
    std::string session;
    HFONT font = nullptr;
    bool ready = false, pending = false, recording = false;
    int added = 0;
    std::vector<std::string> profileIDs;
};

constexpr UINT profileMessage = WM_APP + 66;
struct Result { int phase; std::wstring status; std::optional<std::wstring> transcript; };
std::mutex profileMutex;
HWND active = nullptr;
std::string activeSession;
std::deque<Result> results;

std::string field(HWND window, int id) {
    HWND child = GetDlgItem(window, id);
    std::wstring value(GetWindowTextLengthW(child) + 1, L'\0');
    value.resize(GetWindowTextW(child, value.data(), static_cast<int>(value.size())));
    return jsti::utf8(value);
}

void refresh(HWND window, const Form &form) {
    bool consent = IsDlgButtonChecked(window, consentID) == BST_CHECKED;
    bool idle = !form.pending && !form.recording;
    bool words = GetWindowTextLengthW(GetDlgItem(window, transcriptID)) > 0;
    EnableWindow(GetDlgItem(window, removeID), idle && !form.profileIDs.empty());
    EnableWindow(GetDlgItem(window, chooseID), idle);
    EnableWindow(GetDlgItem(window, recordID), !form.pending);
    SetDlgItemTextW(window, recordID, form.recording ? L"Stop recording" : L"Record guided script");
    EnableWindow(GetDlgItem(window, previewID), idle && form.ready);
    EnableWindow(GetDlgItem(window, transcribeID), idle && form.ready);
    EnableWindow(GetDlgItem(window, addID), idle && form.ready && words && form.added < 2);
    SendDlgItemMessageW(window, transcriptID, EM_SETREADONLY, !idle || !form.ready, 0);
    EnableWindow(GetDlgItem(window, saveID), idle && consent && (form.ready ? words : form.added > 0) &&
        !field(window, nameID).empty() && !field(window, languageID).empty());
}

void request(HWND window, Form &form, int op) {
    const auto text = field(window, transcriptID);
    std::string metadata = form.session;
    if (op == JSTI_PROFILE_SAVE) metadata += "\nconsent-v1\n" + field(window, nameID) + "\n" + field(window, languageID);
    form.pending = true;
    refresh(window, form);
    form.source.config.callback(120, op, text.c_str(), metadata.c_str(), form.reference.c_str(), form.source.config.context);
}

void applyResult(HWND window, Form &form) {
    Result result;
    {
        std::lock_guard<std::mutex> lock(profileMutex);
        if (active != window || results.empty()) return;
        result = std::move(results.front());
        results.pop_front();
    }
    if (result.phase == JSTI_PROFILE_CLEAR_PROFILES) {
        form.profileIDs.clear();
        SendDlgItemMessageW(window, profilesID, CB_RESETCONTENT, 0, 0);
        return;
    }
    if (result.phase == JSTI_PROFILE_PROFILE && result.transcript) {
        form.profileIDs.push_back(jsti::utf8(result.status));
        SendDlgItemMessageW(window, profilesID, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(result.transcript->c_str()));
        if (form.profileIDs.size() == 1) SendDlgItemMessageW(window, profilesID, CB_SETCURSEL, 0, 0);
        return;
    }
    if (result.phase == JSTI_PROFILE_CONFIRM_DELETE && result.transcript) {
        const bool offersRemote = result.status.find(L"\nAlso delete remote clones?") != std::wstring::npos;
        const UINT buttons = offersRemote ? MB_YESNOCANCEL : MB_YESNO;
        std::wstring prompt = result.status;
        if (offersRemote) {
            prompt += L"\n\nYes remembers a request to delete the remote clones."
                L"\nNo deletes only the copy on this device.\nCancel keeps the profile.";
        }
        // Yes/No/Cancel: button 3 is Cancel. Yes/No: button 2 is No, which keeps the profile.
        const UINT defaultButton = offersRemote ? MB_DEFBUTTON3 : MB_DEFBUTTON2;
        const int choice = MessageBoxW(window, prompt.c_str(), L"Delete voice profile?",
            buttons | defaultButton | MB_ICONWARNING);
        const bool confirmed = offersRemote ? choice == IDYES || choice == IDNO : choice == IDYES;
        form.pending = confirmed;
        refresh(window, form);
        if (confirmed) {
            const char *request = offersRemote && choice == IDYES ? "remote" : "";
            form.source.config.callback(120, JSTI_PROFILE_DELETE, request, form.session.c_str(),
                jsti::utf8(*result.transcript).c_str(), form.source.config.context);
        }
        return;
    }
    if (result.phase == JSTI_PROFILE_SAVED) {
        SetDlgItemTextW(GetWindow(window, GW_OWNER), jsti::voiceSources::noticeID, result.status.c_str());
        DestroyWindow(window);
        return;
    }
    SetDlgItemTextW(window, statusID, result.status.c_str());
    if (result.phase == JSTI_PROFILE_LEVEL) return;
    jsti::accessibility::announce(GetDlgItem(window, statusID), result.status, false);
    form.pending = false;
    form.recording = result.phase == JSTI_PROFILE_RECORDING;
    if (result.phase == JSTI_PROFILE_STAGED) form.ready = true;
    if (result.phase == JSTI_PROFILE_ADDED) { ++form.added; form.ready = false; }
    if (result.transcript) SetDlgItemTextW(window, transcriptID, result.transcript->c_str());
    refresh(window, form);
}

void choose(HWND window, Form &form) {
    wchar_t path[32768]{};
    OPENFILENAMEW picker{};
    picker.lStructSize = sizeof(picker);
    picker.hwndOwner = window;
    picker.lpstrFile = path;
    picker.nMaxFile = 32768;
    picker.lpstrFilter = L"Reference audio (*.wav;*.m4a;*.mp3)\0*.wav;*.m4a;*.mp3\0";
    picker.Flags = OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR;
    if (!GetOpenFileNameW(&picker)) return;
    form.reference = jsti::utf8(path);
    SetDlgItemTextW(window, referenceID, path + picker.nFileOffset);
    SetDlgItemTextW(window, transcriptID, L"");
    form.ready = false;
    request(window, form, JSTI_PROFILE_PREPARE);
}

LRESULT CALLBACK procedure(HWND window, UINT message, WPARAM wparam, LPARAM lparam) {
    Form *form = jsti::chrome::dialogInstance<Form>(window, message, lparam);
    if (!form) return DefWindowProcW(window, message, wparam, lparam);
    if (message == profileMessage) { applyResult(window, *form); return 0; }
    if (message == WM_CREATE) {
        form->font = jsti::chrome::dialogFont(window);
        auto add = [&](const wchar_t *type, const wchar_t *title, DWORD style, int id, int top, int height, int x = 16, int width = 490) {
            bool added = jsti::chrome::addControl(window, type, title, style, id,
                style & WS_TABSTOP && std::wstring(type) == L"EDIT" ? WS_EX_CLIENTEDGE : 0);
            if (!added) return false;
            HWND child = GetDlgItem(window, id);
            MoveWindow(child, scale(window, x), scale(window, top), scale(window, width), scale(window, height), TRUE);
            SendMessageW(child, WM_SETFONT, reinterpret_cast<WPARAM>(form->font), TRUE);
            return true;
        };
        if (!add(L"STATIC", L"Profile &name", 0, nameLabel, 12, 20) ||
            !add(L"EDIT", L"", WS_TABSTOP | ES_AUTOHSCROLL, nameID, 34, 26) ||
            !add(L"STATIC", L"&Language", 0, languageLabel, 66, 20) ||
            !add(L"EDIT", L"", WS_TABSTOP | ES_AUTOHSCROLL, languageID, 88, 26) ||
            !add(L"STATIC", form->reference.empty() ? L"Choose a reference clip." : L"Reference: selected History recording",
                 0, referenceID, 120, 24) ||
            !add(L"BUTTON", L"Choose audio &file...", WS_TABSTOP, chooseID, 148, 32) ||
            !add(L"STATIC", L"Reference clip &transcript", 0, transcriptLabel, 190, 20) ||
            !add(L"EDIT", L"", WS_TABSTOP | ES_MULTILINE | ES_AUTOVSCROLL | WS_VSCROLL, transcriptID, 212, 70) ||
            !add(L"BUTTON", L"Record guided script", WS_TABSTOP, recordID, 290, 34, 16, 150) ||
            !add(L"BUTTON", L"Play clip", WS_TABSTOP, previewID, 290, 34, 170, 85) ||
            !add(L"BUTTON", L"Auto-fill transcript", WS_TABSTOP, transcribeID, 290, 34, 259, 146) ||
            !add(L"BUTTON", L"Add clip", WS_TABSTOP, addID, 290, 34, 409, 97) ||
            !add(L"STATIC", L"", 0, statusID, 332, 48) ||
            !add(L"BUTTON", L"This is my voice, or I have the speaker's permission to copy it. "
                 L"I'll use it only for my own read aloud.", WS_TABSTOP | BS_AUTOCHECKBOX | BS_MULTILINE, consentID, 388, 52) ||
            !add(L"BUTTON", L"&Save voice profile", WS_TABSTOP | BS_PUSHBUTTON, saveID, 445, 32) ||
            !add(L"STATIC", L"Saved voice &profiles", 0, profilesLabel, 488, 20) ||
            !add(L"COMBOBOX", L"", CBS_DROPDOWNLIST | WS_TABSTOP | WS_VSCROLL, profilesID, 511, 180, 16, 320) ||
            !add(L"BUTTON", L"Delete selected...", WS_TABSTOP, removeID, 511, 32, 345, 161)) return -1;
        refresh(window, *form);
        return 0;
    }
    if (message == WM_COMMAND) {
        if (HIWORD(wparam) == EN_CHANGE || LOWORD(wparam) == consentID) refresh(window, *form);
        if (LOWORD(wparam) == chooseID && HIWORD(wparam) == BN_CLICKED) choose(window, *form);
        if (LOWORD(wparam) == IDCANCEL) DestroyWindow(window);
        if (HIWORD(wparam) == BN_CLICKED && IsWindowEnabled(GetDlgItem(window, LOWORD(wparam)))) {
            switch (LOWORD(wparam)) {
            case removeID: {
                auto index = SendDlgItemMessageW(window, profilesID, CB_GETCURSEL, 0, 0);
                if (index >= 0 && static_cast<size_t>(index) < form->profileIDs.size()) {
                    form->pending = true;
                    refresh(window, *form);
                    form->source.config.callback(120, JSTI_PROFILE_REVIEW_DELETE, "", form->session.c_str(),
                        form->profileIDs[index].c_str(), form->source.config.context);
                }
                break;
            }
            case previewID: request(window, *form, JSTI_PROFILE_PREVIEW); break;
            case transcribeID: request(window, *form, JSTI_PROFILE_TRANSCRIBE); break;
            case addID: request(window, *form, JSTI_PROFILE_ADD); break;
            case saveID: request(window, *form, JSTI_PROFILE_SAVE); break;
            case recordID:
                if (!form->recording) form->ready = false;
                request(window, *form, form->recording ? JSTI_PROFILE_STOP_RECORDING : JSTI_PROFILE_RECORD);
                break;
            }
        }
        return 0;
    }
    if (message == WM_DESTROY) {
        {
            std::lock_guard<std::mutex> lock(profileMutex);
            if (active == window) { active = nullptr; activeSession.clear(); results.clear(); }
        }
        form->source.config.callback(120, JSTI_PROFILE_CLOSE, "", form->session.c_str(), "", form->source.config.context);
        if (form->font) DeleteObject(form->font);
    }
    return DefWindowProcW(window, message, wparam, lparam);
}
HWND openForm(HWND owner, Form &form) {
    HWND window = jsti::chrome::createOwnedDialog(owner, L"JustSpeakToItVoiceProfile", procedure,
        L"Create voice profile", 524, 560, WS_CAPTION | WS_SYSMENU, WS_EX_CONTROLPARENT, &form);
    if (!window) return nullptr;
    {
        std::lock_guard<std::mutex> lock(profileMutex);
        active = window; activeSession = form.session;
    }
    request(window, form, JSTI_PROFILE_PREPARE);
    return window;
}

}

void jsti_show_voice_profile(HWND owner, jsti::voiceSources::Dialog &source) {
    GUID guid{};
    wchar_t token[40]{};
    if (FAILED(CoCreateGuid(&guid)) || !StringFromGUID2(guid, token, 40)) return;
    std::string session = jsti::utf8(std::wstring(token + 1, 36));
    for (char &ch : session) if (ch >= 'A' && ch <= 'F') ch += 'a' - 'A';
    Form form{source, source.record, session};
    HWND window = openForm(owner, form);
    if (!window) { jsti_window_update("The voice profile editor could not open.", nullptr, -1); return; }
    jsti::chrome::runModalDialog(owner, window, nameID, [](HWND child) { DestroyWindow(child); }, "voice profile");
}

int32_t jsti_window_voice_profile_result(const char *session, int32_t phase, const char *status, const char *transcript) {
    Result result{phase, {}, std::nullopt};
    if (!session || !status || !jsti::wide(status, result.status)) return -1;
    if (transcript && !jsti::wide(transcript, result.transcript.emplace())) return -1;
    std::lock_guard<std::mutex> lock(profileMutex);
    if (!active || activeSession != session) return 0;
    if (!PostMessageW(active, profileMessage, 0, 0)) return -1;
    results.push_back(std::move(result));
    return 0;
}

bool jsti_voice_profile_fixture(HWND owner, std::string &error) {
    int saves = 0;
    jsti::voiceSources::Dialog source{};
    source.config.context = &saves;
    source.config.callback = [](int32_t action, int32_t operation, const char *text, const char *metadata,
                                const char *, void *context) {
        if (action == 120 && operation == JSTI_PROFILE_SAVE && std::string(text) == "Edited fixture." &&
            std::string(metadata) == "fixture-session\nconsent-v1\nFixture\nen") ++*static_cast<int *>(context);
    };
    Form form{source, "", "fixture-session"};
    HWND window = openForm(owner, form);
    if (!window) { error = "Voice profile fixture could not open."; return false; }
    jsti_window_voice_profile_result(form.session.c_str(), JSTI_PROFILE_STAGED, "Synthetic clip ready", "Edited fixture.");
    MSG msg{};
    while (PeekMessageW(&msg, window, profileMessage, profileMessage, PM_REMOVE)) DispatchMessageW(&msg);
    SetDlgItemTextW(window, nameID, L"Fixture");
    SetDlgItemTextW(window, languageID, L"en");
    bool gated = !IsWindowEnabled(GetDlgItem(window, saveID));
    SendMessageW(window, WM_COMMAND, MAKEWPARAM(saveID, BN_CLICKED), 0);
    SendDlgItemMessageW(window, consentID, BM_CLICK, 0, 0);
    bool enabled = IsWindowEnabled(GetDlgItem(window, saveID));
    SendDlgItemMessageW(window, saveID, BM_CLICK, 0, 0);
    bool passed = gated && enabled && saves == 1 && !IsWindowEnabled(GetDlgItem(window, saveID));
    DestroyWindow(window);
    if (!passed) error = "Voice profile fixture failed consent, transcript or duplicate-save checks.";
    return passed;
}
