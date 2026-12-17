// Build details and HTTPS links the host supplies before the window runs.
#include "WindowsWindowInternal.hpp"
#include "WindowsWindowAboutPage.hpp"

namespace jsti_window {
namespace {
// Written under WindowState::mutex before the window runs; read-only afterwards.
AboutPageState about;

// Copies HTTPS links with a one-line title; false when any link is invalid.
bool copyLinks(const JSTIAboutLink *links, size_t count, std::vector<AboutLink> &copied) {
    for (size_t i = 0; i < count; ++i) {
        AboutLink link;
        if (!links[i].title || !links[i].url || std::strlen(links[i].title) > 128 ||
            std::strlen(links[i].url) > 2048 || !jsti::wide(links[i].title, link.title) ||
            !jsti::wide(links[i].url, link.url) || link.title.empty() ||
            link.title.find_first_of(L"\r\n\t") != std::wstring::npos ||
            link.url.compare(0, 8, L"https://") != 0 || link.url.size() <= 8 ||
            link.url.find_first_of(L" \r\n\t") != std::wstring::npos) return false;
        copied.push_back(std::move(link));
    }
    return true;
}
} // namespace

const AboutPageState &aboutState() { return about; }

bool AboutLink::open(HWND owner) const {
    const auto result = ShellExecuteW(owner, L"open", url.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
    return reinterpret_cast<INT_PTR>(result) > 32;
}

} // namespace jsti_window

int jsti_window_configure_about(const char *details, const JSTIAboutLink *links, size_t count) {
    if (!details || !links || count == 0 || count > 8 || std::strlen(details) > 4096) return -1;
    std::wstring information;
    if (!jsti::wide(details, information) || information.empty()) return -1;
    std::vector<AboutLink> copied;
    if (!copyLinks(links, count, copied)) return -1;
    std::lock_guard<std::mutex> lock(state.mutex);
    if (state.running) return -1;
    about.aboutDetails = std::move(information);
    about.aboutLinks = std::move(copied);
    return 0;
}

int jsti_window_configure_tip_links(const JSTIAboutLink *links, size_t count) {
    if (!links || count == 0 || count > static_cast<size_t>(maximumTipLinks)) return -1;
    std::vector<AboutLink> copied;
    if (!copyLinks(links, count, copied)) return -1;
    std::lock_guard<std::mutex> lock(state.mutex);
    if (state.running) return -1;
    about.tipLinks = std::move(copied);
    return 0;
}

int jsti_window_configure_azure_guide(const char *title, const char *url) {
    const JSTIAboutLink guide{title, url};
    std::vector<AboutLink> copied;
    if (!copyLinks(&guide, 1, copied)) return -1;
    std::lock_guard<std::mutex> lock(state.mutex);
    if (state.running) return -1;
    about.azureGuide = std::move(copied.front());
    return 0;
}
