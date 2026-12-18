// General > Backup and audio cleanup: migration backups, restore and cleanup confirmations.
#include "WindowsWindowBackup.hpp"

namespace jsti_window {
namespace {
// The audio cleanup confirmation and backup report waiting for the UI thread,
// under WindowState::mutex.
struct Housekeeping {
    std::string importToken;
    std::wstring importMessage;
    std::string audioCleanupToken;
    size_t audioCleanupCount = 0;
    std::wstring migrationReport;
    std::string verificationPath;
};
Housekeeping housekeeping;
} // namespace

void takeAudioCleanup(std::string &token, size_t &count) {
    token.swap(housekeeping.audioCleanupToken);
    count = housekeeping.audioCleanupCount;
}

void takeAudioImport(std::string &token, std::wstring &message) {
    token.swap(housekeeping.importToken);
    message.swap(housekeeping.importMessage);
}

std::wstring takeMigrationReport() {
    std::wstring report;
    report.swap(housekeeping.migrationReport);
    return report;
}

std::string takeMigrationVerificationPath() {
    std::string path;
    path.swap(housekeeping.verificationPath);
    return path;
}

void retireHousekeeping() {
    housekeeping.importToken.clear();
    housekeeping.importMessage.clear();
    housekeeping.audioCleanupToken.clear();
    housekeeping.migrationReport.clear();
    housekeeping.verificationPath.clear();
}


void emitMigrationInspection(const std::string &path) {
    if (state.callback) state.callback(JSTI_EVENT_MIGRATION_INSPECT, path.c_str(), 0, state.context);
}

void inspectMigrationBackup(HWND window) {
    std::vector<wchar_t> path(32768);
    OPENFILENAMEW chooser{};
    chooser.lStructSize = sizeof(chooser);
    chooser.hwndOwner = window;
    chooser.lpstrFile = path.data();
    chooser.nMaxFile = static_cast<DWORD>(path.size());
    chooser.lpstrFilter = L"ZIP backups (*.zip)\0*.zip\0\0";
    chooser.lpstrTitle = L"Inspect backup (no data will be imported)";
    chooser.Flags = OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR | OFN_EXPLORER;
    if (!GetOpenFileNameW(&chooser)) {
        const DWORD code = CommDlgExtendedError();
        if (code) showFailure(window, jsti::systemError("Choosing backup for inspection", code));
        return;
    }
    const std::string selected = jsti::utf8(path.data());
    if (selected.empty()) {
        showFailure(window, "Windows returned an invalid backup path. Choose a local ZIP file.");
        return;
    }
    emitMigrationInspection(selected);
}

int migrationBackupOptions(HWND window) {
    const int audio = SendDlgItemMessageW(window, backupAudioID, BM_GETCHECK, 0, 0) == BST_CHECKED ? 1 : 0;
    const int profiles = SendDlgItemMessageW(window, backupProfilesID, BM_GETCHECK, 0, 0) == BST_CHECKED ? 2 : 0;
    return audio | profiles;
}

void emitMigrationBackup(HWND window, const std::string &path, int options) {
    if (state.callback) state.callback(JSTI_EVENT_MIGRATION_EXPORT, path.c_str(), options, state.context);
}

// Settings, vocabulary, connections and model references are always saved.
// API keys need an explicit Yes each time; the default is No.
constexpr int backupSettingsFlag = 4, backupAPIKeysFlag = 8;

int askIncludeAPIKeys(HWND window, const wchar_t *body, const wchar_t *title) {
    const int answer = MessageBoxW(window, body, title, MB_YESNOCANCEL | MB_ICONWARNING | MB_DEFBUTTON2);
    if (answer == IDYES) return backupAPIKeysFlag;
    return answer == IDNO ? 0 : -1;
}

void exportMigrationBackup(HWND window) {
    const int keys = askIncludeAPIKeys(window,
        L"Include your API keys in this backup?\n\n"
        L"Settings and vocabulary are always included. API keys are stored unencrypted in the ZIP, "
        L"so keep it private.\n\nYes includes API keys. No leaves them out. Cancel stops.",
        L"Include API keys?");
    if (keys < 0) return;
    const int options = migrationBackupOptions(window) | backupSettingsFlag | keys;
    std::vector<wchar_t> path(32768);
    const std::wstring name = L"JustSpeakToIt-History.zip";
    std::copy(name.begin(), name.end(), path.begin());
    OPENFILENAMEW chooser{};
    chooser.lStructSize = sizeof(chooser);
    chooser.hwndOwner = window;
    chooser.lpstrFilter = L"ZIP backups (*.zip)\0*.zip\0\0";
    chooser.lpstrFile = path.data();
    chooser.nMaxFile = static_cast<DWORD>(path.size());
    chooser.lpstrDefExt = L"zip";
    chooser.lpstrTitle = L"Save ZIP backup (existing files are never replaced)";
    chooser.Flags = OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR | OFN_EXPLORER | OFN_DONTADDTORECENT;
    if (!GetSaveFileNameW(&chooser)) {
        const DWORD code = CommDlgExtendedError();
        if (code) showFailure(window, jsti::systemError("Choosing History backup destination", code));
        return;
    }
    const DWORD attributes = GetFileAttributesW(path.data());
    if (attributes != INVALID_FILE_ATTRIBUTES) {
        showFailure(window, "A file or folder already exists at that destination. "
                    "Choose a new backup filename; existing files are never replaced.");
        return;
    }
    const DWORD code = GetLastError();
    if (code != ERROR_FILE_NOT_FOUND) {
        showFailure(window, jsti::systemError("Checking History backup destination", code));
        return;
    }
    const std::string selected = jsti::utf8(path.data());
    if (selected.empty()) {
        showFailure(window, "Windows returned an invalid History backup path. Choose another filename.");
        return;
    }
    emitMigrationBackup(window, selected, options);
}

void restoreMigrationBackup(HWND window) {
    std::string failure;
    const std::string selected = jsti::migrationRestore::choose(window, failure);
    if (!failure.empty()) {
        showFailure(window, failure);
        return;
    }
    if (selected.empty()) return;
    const int keys = askIncludeAPIKeys(window,
        L"Restore API keys from this backup?\n\n"
        L"You will see a preview before anything is written. Without this, API keys in the backup "
        L"are left out and the keys on this PC stay as they are.\n\n"
        L"Yes includes API keys. No leaves them out. Cancel stops.",
        L"Restore API keys?");
    if (keys < 0) return;
    if (state.callback) state.callback(JSTI_EVENT_MIGRATION_RESTORE, selected.c_str(), keys, state.context);
}
} // namespace jsti_window

int32_t jsti_window_confirm_audio_import(const char *token, const char *message) {
    std::wstring body;
    if (!token || !*token || !message || !jsti::wide(message, body) || body.empty()) return -1;
    std::lock_guard<std::mutex> lock(state.mutex);
    if (!state.window || !housekeeping.importToken.empty()) return -1;
    housekeeping.importToken = token;
    housekeeping.importMessage = std::move(body);
    if (PostMessageW(state.window, audioImportMessage, 0, 0)) return 0;
    housekeeping.importToken.clear();
    housekeeping.importMessage.clear();
    return -1;
}

int jsti_window_confirm_audio_cleanup(const char *token, size_t count, char *error, size_t capacity) {
    std::wstring checked;
    if (!token || !jsti::wide(token, checked) || checked.empty() || count == 0) {
        return jsti::fail("The recording audio confirmation is invalid.", error, capacity);
    }
    std::lock_guard<std::mutex> lock(state.mutex);
    if (!state.window || !housekeeping.audioCleanupToken.empty()) {
        return jsti::fail("The recording audio confirmation is unavailable.", error, capacity);
    }
    housekeeping.audioCleanupToken = token;
    housekeeping.audioCleanupCount = count;
    if (!PostMessageW(state.window, audioCleanupMessage, 0, 0)) {
        housekeeping.audioCleanupToken.clear();
        return jsti::fail("Could not show the recording audio confirmation.", error, capacity);
    }
    return 0;
}

int jsti_window_confirm_migration_restore(const char *token, const char *text, int offers_replace,
                                          char *error, size_t capacity) {
    std::wstring checkedToken, preview;
    if (!token || !jsti::wide(token, checkedToken) || checkedToken.empty() || !text || !jsti::wide(text, preview) ||
        preview.empty() || (offers_replace != 0 && offers_replace != 1)) {
        return jsti::fail("The backup restore preview is invalid.", error, capacity);
    }
    std::lock_guard<std::mutex> lock(state.mutex);
    if (!state.window || !jsti::migrationRestore::stage(token, std::move(preview), offers_replace == 1)) {
        return jsti::fail("The backup restore preview is unavailable.", error, capacity);
    }
    if (!PostMessageW(state.window, jsti::migrationRestore::message, 0, 0)) {
        jsti::migrationRestore::clear();
        return jsti::fail("Could not show the backup restore preview.", error, capacity);
    }
    return 0;
}

int jsti_window_offer_migration_verification(const char *path, char *error, size_t capacity) {
    std::wstring checked;
    if (!path || !jsti::wide(path, checked) || checked.empty()) {
        return jsti::fail("The saved backup path is invalid.", error, capacity);
    }
    std::lock_guard<std::mutex> lock(state.mutex);
    if (!state.window || !housekeeping.verificationPath.empty()) {
        return jsti::fail("The backup verification prompt is unavailable.", error, capacity);
    }
    housekeeping.verificationPath = path;
    if (!state.posted) state.posted = PostMessageW(state.window, updateMessage, 0, 0) != 0;
    if (!state.posted) {
        housekeeping.verificationPath.clear();
        return jsti::fail("Could not show the backup verification prompt.", error, capacity);
    }
    return 0;
}

int jsti_window_show_migration_report(const char *text, char *error, size_t capacity) {
    std::wstring report;
    if (!text || !jsti::wide(text, report) || report.empty()) {
        return jsti::fail("The backup inspection report is invalid.", error, capacity);
    }
    std::lock_guard<std::mutex> lock(state.mutex);
    if (!state.window || !housekeeping.migrationReport.empty()) {
        return jsti::fail("The backup inspection report is unavailable.", error, capacity);
    }
    housekeeping.migrationReport = std::move(report);
    if (!state.posted) {
        state.posted = PostMessageW(state.window, updateMessage, 0, 0) != 0;
        if (!state.posted) {
            housekeeping.migrationReport.clear();
            return jsti::fail("Could not show the backup inspection report.", error, capacity);
        }
    }
    return 0;
}
