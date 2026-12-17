#include "WindowsTranscriptionHotKeys.hpp"
#include "WindowsWindowChrome.hpp"
#include <mutex>

namespace jsti::transcription {
namespace {
std::mutex mutex;
Editor saved;
enum Control { introID = 820, selectionLabelID, selectionID, keyLabelID, keyID, ctrlID, altID, shiftID,
               statusID, removeID };
constexpr auto combo = WS_TABSTOP | WS_VSCROLL | CBS_DROPDOWNLIST;
constexpr auto check = WS_TABSTOP | BS_AUTOCHECKBOX;
constexpr chrome::DialogFrame frame{500, 350, WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_THICKFRAME,
                                    WS_EX_DLGMODALFRAME | WS_EX_CONTROLPARENT, selectionID, IDOK};
struct Dialog {
    Editor editor;
    HWND focus = nullptr;
    HFONT font = nullptr;
    std::vector<HWND> controls;
};

void layout(HWND window) {
    RECT bounds{};
    GetClientRect(window, &bounds);
    auto at = [&](int value) { return chrome::scale(window, value); };
    const int width = static_cast<int>(bounds.right) - at(40);
    auto move = [&](int id, int x, int y, int w, int h) {
        MoveWindow(GetDlgItem(window, id), at(x), at(y), w, at(h), TRUE);
    };
    move(introID, 20, 16, width, 46);
    move(selectionLabelID, 20, 68, width, 22);
    move(selectionID, 20, 92, width, 230);
    move(keyLabelID, 20, 132, width, 22);
    move(keyID, 20, 156, width, 240);
    move(ctrlID, 20, 196, at(88), 26);
    move(altID, 120, 196, at(88), 26);
    move(shiftID, 220, 196, at(100), 26);
    move(statusID, 20, 232, width, 60);
    const int top = static_cast<int>(bounds.bottom) - at(52);
    MoveWindow(GetDlgItem(window, removeID), at(20), top, at(104), at(32), TRUE);
    MoveWindow(GetDlgItem(window, IDOK), width - at(200), top, at(104), at(32), TRUE);
    MoveWindow(GetDlgItem(window, IDCANCEL), width - at(84), top, at(104), at(32), TRUE);
}

void refreshFont(HWND window, Dialog &dialog) {
    chrome::refreshDialogFont(window, dialog.controls, dialog.font);
}

int selected(HWND window, int id) {
    return static_cast<int>(SendDlgItemMessageW(window, id, CB_GETCURSEL, 0, 0));
}

void selectRow(HWND window, Dialog &dialog) {
    const int index = selected(window, selectionID) - 1;
    const Row *row = index >= 0 && static_cast<size_t>(index) < dialog.editor.rows.size()
        ? &dialog.editor.rows[static_cast<size_t>(index)] : nullptr;
    const UINT modifiers = row ? row->modifiers : 0;
    CheckDlgButton(window, ctrlID, modifiers & MOD_CONTROL ? BST_CHECKED : BST_UNCHECKED);
    CheckDlgButton(window, altID, modifiers & MOD_ALT ? BST_CHECKED : BST_UNCHECKED);
    CheckDlgButton(window, shiftID, modifiers & MOD_SHIFT ? BST_CHECKED : BST_UNCHECKED);
    const auto &keys = dialog.editor.keys;
    const auto key = std::find_if(keys.begin(), keys.end(), [&](const Row &item) { return row && item.key == row->key; });
    SendDlgItemMessageW(window, keyID, CB_SETCURSEL,
        key == keys.end() ? static_cast<WPARAM>(-1) : static_cast<WPARAM>(key - keys.begin()), 0);
    EnableWindow(GetDlgItem(window, removeID), row != nullptr);
    SetDlgItemTextW(window, IDOK, row ? L"&Save" : L"&Add");
    SetDlgItemTextW(window, statusID, row ? row->title.c_str() : L"");
}

bool create(HWND window, Dialog &dialog) {
    auto add = [&](const wchar_t *type, const wchar_t *text, DWORD style, int id) {
        if (!chrome::addControl(window, type, text, style, id)) return false;
        dialog.controls.push_back(GetDlgItem(window, id));
        return true;
    };
    if (!add(L"STATIC", L"These hotkeys share the primary shortcut's activation and timing. "
             L"Use Ctrl or Alt with a key, or use F13-F24 or Insert on its own.", SS_LEFT, introID) ||
        !add(L"STATIC", L"Additional transcription &hotkey", 0, selectionLabelID) ||
        !add(L"COMBOBOX", L"", combo, selectionID) ||
        !add(L"STATIC", L"&Key", 0, keyLabelID) || !add(L"COMBOBOX", L"", combo, keyID) ||
        !add(L"BUTTON", L"Ctrl", check, ctrlID) || !add(L"BUTTON", L"Alt", check, altID) ||
        !add(L"BUTTON", L"Shift", check, shiftID) || !add(L"STATIC", L"", SS_LEFT | SS_NOPREFIX, statusID) ||
        !add(L"BUTTON", L"&Remove", WS_TABSTOP | BS_PUSHBUTTON, removeID) ||
        !add(L"BUTTON", L"&Add", WS_TABSTOP | BS_DEFPUSHBUTTON, IDOK) ||
        !add(L"BUTTON", L"Cancel", WS_TABSTOP | BS_PUSHBUTTON, IDCANCEL)) return false;
    auto append = [&](int id, const std::wstring &title) {
        return SendDlgItemMessageW(window, id, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(title.c_str())) >= 0;
    };
    if (!append(selectionID, L"Add a new hotkey")) return false;
    for (const auto &row : dialog.editor.rows) if (!append(selectionID, row.title)) return false;
    for (const auto &key : dialog.editor.keys) if (!append(keyID, key.title)) return false;
    SendDlgItemMessageW(window, selectionID, CB_SETCURSEL, 0, 0);
    selectRow(window, dialog);
    refreshFont(window, dialog);
    layout(window);
    return true;
}

void close(HWND window) {
    EnableWindow(GetWindow(window, GW_OWNER), TRUE);
    DestroyWindow(window);
}

void submit(HWND window, Dialog &dialog, bool remove) {
    const int index = selected(window, selectionID) - 1, key = selected(window, keyID);
    if (index < -1 || (remove && index < 0)) return;
    JSTITranscriptionEdit edit{dialog.editor.revision, index, 0, 0};
    if (!remove) {
        if (key < 0 || static_cast<size_t>(key) >= dialog.editor.keys.size()) {
            SetDlgItemTextW(window, statusID, L"Choose a key first.");
            return;
        }
        edit.virtual_key = dialog.editor.keys[static_cast<size_t>(key)].key;
        if (IsDlgButtonChecked(window, ctrlID) == BST_CHECKED) edit.modifiers |= MOD_CONTROL;
        if (IsDlgButtonChecked(window, altID) == BST_CHECKED) edit.modifiers |= MOD_ALT;
        if (IsDlgButtonChecked(window, shiftID) == BST_CHECKED) edit.modifiers |= MOD_SHIFT;
    }
    char error[512] = {};
    if (dialog.editor.callback(edit, dialog.editor.context, error, sizeof error) == 0) { close(window); return; }
    std::wstring reason;
    if (!jsti::wide(error, reason) || reason.empty()) reason = L"Could not change this hotkey.";
    SetDlgItemTextW(window, statusID, reason.c_str());
    jsti::accessibility::announce(window, reason, true);
}

bool handle(HWND window, Dialog &dialog, UINT message, WPARAM wparam, LPARAM, LRESULT &) {
    if (message != WM_COMMAND) return false;
    if (LOWORD(wparam) == selectionID && HIWORD(wparam) == CBN_SELCHANGE) selectRow(window, dialog);
    else if (HIWORD(wparam) == BN_CLICKED) {
        if (LOWORD(wparam) == IDCANCEL) close(window);
        else if (LOWORD(wparam) == IDOK || LOWORD(wparam) == removeID)
            submit(window, dialog, LOWORD(wparam) == removeID);
    }
    return true;
}

LRESULT CALLBACK procedure(HWND window, UINT message, WPARAM wparam, LPARAM lparam) {
    static const chrome::DialogProcedure<Dialog> parts{frame, layout, refreshFont, create, close, handle};
    return chrome::dialogProcedure(parts, window, message, wparam, lparam);
}
} // namespace

Editor snapshot() {
    std::lock_guard<std::mutex> lock(mutex);
    return saved;
}
void clear() {
    std::lock_guard<std::mutex> lock(mutex);
    saved = Editor();
}
void show(HWND owner, Editor editor) {
    Dialog dialog;
    dialog.editor = std::move(editor);
    HWND window = chrome::createOwnedDialog(owner, L"JustSpeakToItTranscriptionHotKeys", procedure,
        L"Additional Transcription Hotkeys", 560, 360, frame.style, frame.exStyle, &dialog);
    if (!window) {
        jsti_window_update(jsti::systemError("Opening transcription hotkeys").c_str(), nullptr, -1);
        return;
    }
    chrome::runModalDialog(owner, window, selectionID, close, "transcription hotkeys");
}

bool copyRows(const JSTITranscriptionHotKey *source, size_t count, std::vector<Row> &rows) {
    if (count && !source) return false;
    for (size_t index = 0; index < count; ++index) {
        const auto &item = source[index];
        Row row{L"", item.modifiers, item.virtual_key, item.enabled != 0};
        if (!item.title || !jsti::wide(item.title, row.title) || row.key > 0xFE || row.modifiers > 7) return false;
        rows.push_back(std::move(row));
    }
    return true;
}
} // namespace jsti::transcription

int32_t jsti_window_set_transcription_hotkeys(uint64_t revision, const JSTITranscriptionHotKey *rows, size_t count,
    const JSTITranscriptionHotKey *keys, size_t keyCount, JSTITranscriptionEditCallback callback, void *context) {
    using namespace jsti::transcription;
    if (!callback || !keyCount) return -1;
    try {
        Editor editor;
        editor.revision = revision;
        editor.callback = callback;
        editor.context = context;
        if (!copyRows(rows, count, editor.rows) || !copyRows(keys, keyCount, editor.keys)) return -1;
        std::lock_guard<std::mutex> lock(mutex);
        saved = std::move(editor);
    } catch (const std::exception &) { return -1; }
    return 0;
}
