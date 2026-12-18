// Housekeeping confirmations staged for the UI thread, owned by
// WindowsWindowBackup.cpp. Each function requires WindowState::mutex.
#pragma once

#include "WindowsWindowInternal.hpp"

namespace jsti_window {

// Moves out the pending audio cleanup token (empty when none) and its count.
void takeAudioCleanup(std::string &token, size_t &count);
constexpr UINT audioImportMessage = WM_APP + 136;
void takeAudioImport(std::string &token, std::wstring &message);
// Moves out the pending read-only backup report (empty when none).
std::wstring takeMigrationReport();
std::string takeMigrationVerificationPath();
// The window closed: nothing staged may be shown.
void retireHousekeeping();

} // namespace jsti_window
