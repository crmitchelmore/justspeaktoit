// About details and host-supplied web links, immutable while the window runs.
#pragma once

#include "WindowsSupportInternal.hpp"
#include <vector>

namespace jsti_window {

struct AboutLink {
    std::wstring title, url;
    bool open(HWND owner) const;
};
struct AboutPageState {
    std::wstring aboutDetails = L"Build metadata has not been supplied by this host.";
    std::vector<AboutLink> aboutLinks;
    std::vector<AboutLink> tipLinks;
    AboutLink azureGuide;
};

const AboutPageState &aboutState();

} // namespace jsti_window
