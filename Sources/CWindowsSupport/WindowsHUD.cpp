#include "WindowsHUD.hpp"
#include "WindowsWindowChrome.hpp"
#include "WindowsWindowInternal.hpp"

#include <cmath>
#include <cstdio>
#include <mutex>
#include <vector>

// GDI+ expects min and max from the Windows headers, which NOMINMAX removes.
namespace Gdiplus {
using std::max;
using std::min;
} // namespace Gdiplus
#include <objidl.h>
#include <gdiplus.h>
#include <shellscalingapi.h>

namespace jsti::hud {
namespace {

// DesktopHUDState.Phase raw values.
enum Phase { hidden = 0, recording, transcribing, postProcessing, delivering, success, failure, phaseCount };

struct Content {
    int phase = hidden;
    std::wstring headline, subheadline, live;
    int displayMilliseconds = 0;
    bool compact = false;
    bool expanded = false;
    std::string recordID;
    bool operator==(const Content &other) const {
        return phase == other.phase && headline == other.headline && subheadline == other.subheadline &&
               live == other.live && displayMilliseconds == other.displayMilliseconds && compact == other.compact &&
               expanded == other.expanded && recordID == other.recordID;
    }
};

constexpr wchar_t className[] = L"JSTIRecordingHUD";
constexpr UINT_PTR tickTimer = 1, hideTimer = 2;
constexpr UINT tickMilliseconds = 33;
// As on the Mac: a finished dictation stays up 2.4 s, a failure 6 s.
constexpr UINT successMilliseconds = 2400, failureMilliseconds = 6000;
// Room around the card for its shadow, in DIPs.
constexpr float margin = 18.0f;

std::mutex stagedLock;
Content staged;

// UI thread only.
HWND window = nullptr;
bool registered = false;
Content shown;
unsigned announcements = 0;
ULONGLONG phaseStarted = 0;
ULONGLONG hideDeadline = 0;
float meter = 0;

bool terminal(int phase) { return phase == success || phase == failure; }

// Narrator ignores notifications raised by a window that is not in the
// foreground, and the HUD never activates. When one of this thread's windows is
// in front (Record pressed in the app), announce from it; otherwise the HUD
// still speaks for screen readers that accept it, such as NVDA (#1400).
HWND announcementSource() {
    HWND foreground = GetForegroundWindow();
    return foreground && GetWindowThreadProcessId(foreground, nullptr) == GetCurrentThreadId() ? foreground : window;
}

UINT terminalDuration(const Content &content) {
    return content.displayMilliseconds > 0 ? static_cast<UINT>(content.displayMilliseconds) :
        (content.phase == success ? successMilliseconds : failureMilliseconds);
}

COLORREF phaseColor(int phase) {
    switch (phase) {
    case recording: case failure: return chrome::red;
    case transcribing: return chrome::lagoon;
    case postProcessing: return chrome::accent;
    default: return chrome::green;
    }
}

wchar_t phaseGlyph(int phase) {
    switch (phase) {
    case recording: return 0xE720;      // Microphone
    case transcribing: return 0xE895;   // Sync
    case postProcessing: return 0xE735; // FavoriteStarFill
    case delivering: return 0xE724;     // Send
    case success: return 0xE73E;        // CheckMark
    default: return 0xE7BA;             // Warning
    }
}

Gdiplus::Color color(COLORREF value, int alpha = 255) {
    return Gdiplus::Color(static_cast<BYTE>(std::clamp(alpha, 0, 255)), GetRValue(value), GetGValue(value),
                          GetBValue(value));
}

void roundedPath(Gdiplus::GraphicsPath &path, Gdiplus::RectF rect, float radius) {
    const float diameter = std::min({2.0f * radius, rect.Width, rect.Height});
    path.AddArc(rect.X, rect.Y, diameter, diameter, 180, 90);
    path.AddArc(rect.X + rect.Width - diameter, rect.Y, diameter, diameter, 270, 90);
    path.AddArc(rect.X + rect.Width - diameter, rect.Y + rect.Height - diameter, diameter, diameter, 0, 90);
    path.AddArc(rect.X, rect.Y + rect.Height - diameter, diameter, diameter, 90, 90);
    path.CloseFigure();
}

std::wstring clockText(ULONGLONG milliseconds, bool compact = false) {
    if (compact) {
        const unsigned long long seconds = milliseconds / 1000;
        wchar_t text[32];
        if (seconds >= 60) swprintf(text, 32, L"%llu:%02llus", seconds / 60, seconds % 60);
        else swprintf(text, 32, L"%llus", seconds);
        return text;
    }
    const unsigned long long hundredthsTotal = (milliseconds + 5) / 10;
    const unsigned minutes = static_cast<unsigned>(hundredthsTotal / 6000);
    const unsigned seconds = static_cast<unsigned>((hundredthsTotal / 100) % 60);
    const unsigned hundredths = static_cast<unsigned>(hundredthsTotal % 100);
    wchar_t text[32];
    if (minutes > 0) swprintf(text, 32, L"%02u:%02u.%02u", minutes, seconds, hundredths);
    else swprintf(text, 32, L"%02u.%02us", seconds, hundredths);
    return text;
}

const std::wstring &compactStatus(const Content &content) {
    return terminal(content.phase) && !content.subheadline.empty() ? content.subheadline : content.headline;
}

// GDI+ draws nothing with a missing family, so each falls back: Segoe UI to
// the system sans serif, and Segoe UI Semibold to bold.
struct Fonts {
    Gdiplus::FontFamily segoe{L"Segoe UI"}, segoeSemibold{L"Segoe UI Semibold"}, iconFamily{chrome::iconFace()};
    const Gdiplus::FontFamily &regular() const {
        return segoe.IsAvailable() ? segoe : *Gdiplus::FontFamily::GenericSansSerif();
    }
    const Gdiplus::FontFamily &strong() const { return segoeSemibold.IsAvailable() ? segoeSemibold : regular(); }
    INT strongStyle() const { return segoeSemibold.IsAvailable() ? Gdiplus::FontStyleRegular : Gdiplus::FontStyleBold; }
    const Gdiplus::FontFamily &icons() const { return iconFamily.IsAvailable() ? iconFamily : regular(); }
};

// Where each part of the card goes, for one content and DPI.
struct Layout {
    float scale = 1;
    int width = 0, height = 0;
    Gdiplus::RectF card, glyph, headline, subheadline, meter, clock, liveBox, live;
    std::wstring liveShown;
    bool showsMeter = false, showsClock = false, showsLive = false;
};

float measure(Gdiplus::Graphics &graphics, const std::wstring &text, const Gdiplus::Font &font, float width,
              const Gdiplus::StringFormat &format) {
    Gdiplus::RectF bounds;
    graphics.MeasureString(text.c_str(), static_cast<INT>(text.size()), &font, Gdiplus::RectF(0, 0, width, 10000),
                           &format, &bounds);
    return std::ceil(bounds.Height);
}

Layout layoutFor(const Content &content, UINT dpi) {
    Layout layout;
    layout.scale = static_cast<float>(dpi) / 96.0f;
    const float s = layout.scale;
    layout.showsLive = content.phase == recording && !content.live.empty();
    layout.showsMeter = content.phase == recording;
    layout.showsClock = !terminal(content.phase);
    const float cardWidth = (content.compact ? 244.0f : content.expanded ? 500.0f : 340.0f) * s;
    const float inner = cardWidth - (content.compact ? 36.0f : 48.0f) * s;
    Fonts fonts;
    const Gdiplus::Font headline(&fonts.strong(), 15.0f * s, fonts.strongStyle(), Gdiplus::UnitPixel);
    const Gdiplus::Font detail(&fonts.regular(), 12.5f * s, Gdiplus::FontStyleRegular, Gdiplus::UnitPixel);
    const Gdiplus::Font live(&fonts.regular(), 13.0f * s, Gdiplus::FontStyleRegular, Gdiplus::UnitPixel);
    Gdiplus::Bitmap scratch(1, 1, PixelFormat32bppPARGB);
    Gdiplus::Graphics graphics(&scratch);
    Gdiplus::StringFormat centred;
    centred.SetAlignment(Gdiplus::StringAlignmentCenter);
    const float left = margin * s, top = (margin - 6.0f) * s;
    float y = top + (content.compact ? 12.0f : 16.0f) * s;
    if (content.compact) {
        layout.glyph = Gdiplus::RectF(left + 18.0f * s, y + 4.5f * s, 15.0f * s, 15.0f * s);
        layout.meter = Gdiplus::RectF(left + 82.0f * s, y + 10.0f * s, 80.0f * s, 4.0f * s);
        layout.clock = Gdiplus::RectF(left + 164.0f * s, y, 62.0f * s, 24.0f * s);
        y += 24.0f * s;
        if (content.phase != recording && !compactStatus(content).empty()) {
            y += 7.0f * s;
            const float height = measure(graphics, L" ", detail, inner, centred);
            layout.subheadline = Gdiplus::RectF(left + 18.0f * s, y, inner, height);
            y += height;
        }
    } else {
        layout.glyph = Gdiplus::RectF(left + (cardWidth - 40.0f * s) / 2, y, 40.0f * s, 40.0f * s);
        y += 40.0f * s + 12.0f * s;
        const float headlineHeight = measure(graphics, content.headline.empty() ? L" " : content.headline, headline,
                                             inner, centred);
        layout.headline = Gdiplus::RectF(left + 24.0f * s, y, inner, headlineHeight);
        y += headlineHeight;
        if (!content.subheadline.empty()) {
            const float lineHeight = measure(graphics, L" ", detail, inner, centred);
            const float height = std::min(measure(graphics, content.subheadline, detail, inner, centred), 3 * lineHeight);
            y += 4.0f * s;
            layout.subheadline = Gdiplus::RectF(left + 24.0f * s, y, inner, height);
            y += height;
        }
        if (layout.showsMeter) {
            y += 10.0f * s;
            layout.meter = Gdiplus::RectF(left + (cardWidth - 100.0f * s) / 2, y, 100.0f * s, 4.0f * s);
            y += 4.0f * s;
        }
        if (layout.showsClock) {
            y += 8.0f * s;
            const float height = measure(graphics, L"00.00s", detail, inner, centred);
            layout.clock = Gdiplus::RectF(left + 24.0f * s, y, inner, height);
            y += height;
        }
    }
    if (layout.showsLive) {
        // Keep the newest words within the selected presentation.
        Gdiplus::StringFormat leading;
        const float boxInner = inner - (content.compact ? 0.0f : 20.0f) * s;
        const float lineLimit = (content.compact ? 1 : content.expanded ? 6 : 2) *
            measure(graphics, L" ", live, boxInner, leading) + 1;
        std::wstring text = content.live;
        bool trimmed = false;
        while (text.size() > 1 && measure(graphics, (trimmed ? L"…" : L"") + text, live, boxInner, leading) > lineLimit) {
            const size_t space = text.find(L' ', 1);
            size_t offset = space == std::wstring::npos || space + 1 >= text.size() ? text.size() / 2 : space + 1;
            if (offset < text.size() && text[offset] >= 0xDC00 && text[offset] <= 0xDFFF) ++offset;
            text = text.substr(offset);
            trimmed = true;
        }
        layout.liveShown = (trimmed ? L"…" : L"") + text;
        y += (content.compact ? 7.0f : 12.0f) * s;
        const float height = measure(graphics, layout.liveShown, live, boxInner, leading);
        const float padding = content.compact ? 0.0f : 10.0f * s;
        layout.liveBox = Gdiplus::RectF(left + (content.compact ? 18.0f : 24.0f) * s, y, inner, height + 2 * padding);
        layout.live = Gdiplus::RectF(layout.liveBox.X + padding, y + padding, boxInner, height);
        y += height + 2 * padding;
    }
    y += (content.compact ? 12.0f : 16.0f) * s;
    layout.card = Gdiplus::RectF(left, top, cardWidth, y - top);
    layout.width = static_cast<int>(std::ceil(cardWidth + 2 * margin * s));
    layout.height = static_cast<int>(std::ceil(y + margin * s));
    return layout;
}

// A top-down 32-bit premultiplied DIB for UpdateLayeredWindow.
struct Surface {
    HDC dc = nullptr;
    HBITMAP bitmap = nullptr;
    HGDIOBJ previous = nullptr;
    uint32_t *pixels = nullptr;
    int width = 0, height = 0;
    Surface(int width, int height) : width(width), height(height) {
        BITMAPINFO info{};
        info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
        info.bmiHeader.biWidth = width;
        info.bmiHeader.biHeight = -height;
        info.bmiHeader.biPlanes = 1;
        info.bmiHeader.biBitCount = 32;
        info.bmiHeader.biCompression = BI_RGB;
        dc = CreateCompatibleDC(nullptr);
        void *bits = nullptr;
        bitmap = dc ? CreateDIBSection(dc, &info, DIB_RGB_COLORS, &bits, nullptr, 0) : nullptr;
        if (bitmap) {
            pixels = static_cast<uint32_t *>(bits);
            std::fill_n(pixels, static_cast<size_t>(width) * height, 0u);
            previous = SelectObject(dc, bitmap);
        }
    }
    ~Surface() {
        if (previous) SelectObject(dc, previous);
        if (bitmap) DeleteObject(bitmap);
        if (dc) DeleteDC(dc);
    }
    Surface(const Surface &) = delete;
    Surface &operator=(const Surface &) = delete;
    bool valid() const { return pixels != nullptr; }
};

void draw(Surface &surface, const Layout &layout, const Content &content, ULONGLONG elapsed, float level) {
    Gdiplus::Bitmap bitmap(surface.width, surface.height, surface.width * 4, PixelFormat32bppPARGB,
                           reinterpret_cast<BYTE *>(surface.pixels));
    Gdiplus::Graphics graphics(&bitmap);
    graphics.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
    graphics.SetPixelOffsetMode(Gdiplus::PixelOffsetModeHalf);
    graphics.SetTextRenderingHint(Gdiplus::TextRenderingHintAntiAliasGridFit);
    const float s = layout.scale;
    const bool dark = chrome::dark();
    const auto &palette = chrome::palette();
    const COLORREF tint = phaseColor(content.phase);

    // Shadow: stacked translucent layers under the card.
    for (int step = 12; step > 0; step -= 2) {
        Gdiplus::GraphicsPath path;
        Gdiplus::RectF layer = layout.card;
        layer.Inflate(step * 0.5f * s, step * 0.5f * s);
        layer.Offset(0, (6.0f + step * 0.5f) * s);
        roundedPath(path, layer, (20.0f + step * 0.5f) * s);
        Gdiplus::SolidBrush brush(color(RGB(0, 0, 0), dark ? 16 : 7));
        graphics.FillPath(&brush, &path);
    }
    Gdiplus::GraphicsPath card;
    roundedPath(card, layout.card, 20.0f * s);
    Gdiplus::SolidBrush background(dark ? color(RGB(0x1C, 0x1C, 0x1E), 242) : color(RGB(0xFF, 0xFF, 0xFF), 247));
    graphics.FillPath(&background, &card);
    if (content.phase == failure || content.phase == postProcessing) {
        Gdiplus::SolidBrush wash(color(tint, content.phase == failure ? 46 : 15));
        graphics.FillPath(&wash, &card);
    }
    Gdiplus::Pen stroke(color(tint, 115), 1.5f * s);
    graphics.DrawPath(&stroke, &card);

    // Phase glyph: a filled circle, pulsing while recording.
    if (content.phase == recording) {
        const float pulse = 0.5f + 0.5f * std::sin(static_cast<float>(elapsed) / 1000.0f * 3.14159f * 1.6f);
        Gdiplus::RectF ring = layout.glyph;
        ring.Inflate((3.0f + 3.0f * pulse) * s, (3.0f + 3.0f * pulse) * s);
        Gdiplus::SolidBrush halo(color(tint, static_cast<int>(40 + 40 * (1 - pulse))));
        graphics.FillEllipse(&halo, ring);
    }
    Gdiplus::LinearGradientBrush fill(layout.glyph, color(chrome::mix(tint, RGB(0xFF, 0xFF, 0xFF), 50)), color(tint),
                                      Gdiplus::LinearGradientModeVertical);
    graphics.FillEllipse(&fill, layout.glyph);
    Fonts fonts;
    const Gdiplus::Font icon(&fonts.icons(), 17.0f * s, Gdiplus::FontStyleRegular, Gdiplus::UnitPixel);
    Gdiplus::StringFormat centred;
    centred.SetAlignment(Gdiplus::StringAlignmentCenter);
    centred.SetLineAlignment(Gdiplus::StringAlignmentCenter);
    Gdiplus::SolidBrush white(color(RGB(0xFF, 0xFF, 0xFF)));
    const wchar_t glyph = phaseGlyph(content.phase);
    if (!content.compact) graphics.DrawString(&glyph, 1, &icon, layout.glyph, &centred, &white);

    Gdiplus::StringFormat top;
    top.SetAlignment(Gdiplus::StringAlignmentCenter);
    top.SetTrimming(Gdiplus::StringTrimmingEllipsisWord);
    if (content.compact) top.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap);
    const Gdiplus::Font headline(&fonts.strong(), 15.0f * s, fonts.strongStyle(), Gdiplus::UnitPixel);
    const Gdiplus::Font detail(&fonts.regular(), 12.5f * s, Gdiplus::FontStyleRegular, Gdiplus::UnitPixel);
    Gdiplus::SolidBrush primary(color(content.phase == failure ? tint : palette.text));
    Gdiplus::SolidBrush secondary(color(palette.secondary));
    if (!content.compact)
        graphics.DrawString(content.headline.c_str(), static_cast<INT>(content.headline.size()), &headline,
                            layout.headline, &top, &primary);
    const std::wstring &status = content.compact ? compactStatus(content) : content.subheadline;
    if (layout.subheadline.Width > 0) {
        graphics.DrawString(status.c_str(), static_cast<INT>(status.size()), &detail,
                            layout.subheadline, &top, &secondary);
    }
    if (layout.showsMeter) {
        Gdiplus::GraphicsPath track;
        roundedPath(track, layout.meter, 2.0f * s);
        Gdiplus::SolidBrush trackBrush(color(palette.text, 38));
        graphics.FillPath(&trackBrush, &track);
        Gdiplus::RectF filled = layout.meter;
        filled.Width = std::max(filled.Height, layout.meter.Width * std::clamp(level, 0.0f, 1.0f));
        Gdiplus::GraphicsPath bar;
        roundedPath(bar, filled, 2.0f * s);
        Gdiplus::SolidBrush barBrush(color(tint));
        graphics.FillPath(&barBrush, &bar);
    }
    if (layout.showsClock) {
        const std::wstring text = clockText(elapsed, content.compact);
        const Gdiplus::Font clock(&fonts.regular(), (content.compact ? 16.0f : 12.5f) * s,
                                  Gdiplus::FontStyleRegular, Gdiplus::UnitPixel);
        Gdiplus::StringFormat clockFormat(&top);
        if (content.compact) {
            clockFormat.SetAlignment(Gdiplus::StringAlignmentFar);
            clockFormat.SetLineAlignment(Gdiplus::StringAlignmentCenter);
        }
        graphics.DrawString(text.c_str(), static_cast<INT>(text.size()), &clock, layout.clock, &clockFormat, &secondary);
    }
    if (layout.showsLive) {
        Gdiplus::GraphicsPath box;
        roundedPath(box, layout.liveBox, 10.0f * s);
        Gdiplus::SolidBrush field(color(palette.text, dark ? 20 : 12));
        if (!content.compact) graphics.FillPath(&field, &box);
        const Gdiplus::Font live(&fonts.regular(), 13.0f * s, Gdiplus::FontStyleRegular, Gdiplus::UnitPixel);
        Gdiplus::StringFormat leading;
        if (content.compact) {
            leading.SetAlignment(Gdiplus::StringAlignmentFar);
            leading.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap);
        }
        Gdiplus::SolidBrush text(color(palette.text));
        graphics.DrawString(layout.liveShown.c_str(), static_cast<INT>(layout.liveShown.size()), &live, layout.live,
                            &leading, &text);
    }
}

UINT monitorDPI(HMONITOR monitor) {
    UINT x = 96, y = 96;
    return SUCCEEDED(GetDpiForMonitor(monitor, MDT_EFFECTIVE_DPI, &x, &y)) && x ? x : 96;
}

// Real child controls expose the label, clock and Stop action to UI Automation.
constexpr int sourceID = 4511, clockID = 4512, stopID = 4513;

// The stock button takes focus on mouse down, even in a WS_EX_NOACTIVATE top-level window.
// Keep its native accessible Invoke action and capture a pointer press without changing the insertion target.
LRESULT CALLBACK backgroundStopInput(HWND button, UINT message, WPARAM wparam, LPARAM lparam,
                                     UINT_PTR subclass, DWORD_PTR data) {
    if (message == WM_LBUTTONDOWN) {
        SetCapture(button);
        SendMessageW(button, BM_SETSTATE, TRUE, 0);
        return 0;
    }
    if (message == WM_LBUTTONUP && GetCapture() == button) {
        POINT point{static_cast<short>(LOWORD(lparam)), static_cast<short>(HIWORD(lparam))};
        RECT bounds{};
        GetClientRect(button, &bounds);
        ReleaseCapture();
        if (PtInRect(&bounds, point)) SendMessageW(GetParent(button), WM_COMMAND, MAKEWPARAM(stopID, BN_CLICKED),
                                                  reinterpret_cast<LPARAM>(button));
        return 0;
    }
    if (message == WM_CAPTURECHANGED) SendMessageW(button, BM_SETSTATE, FALSE, 0);
    if (message == WM_NCDESTROY) RemoveWindowSubclass(button, backgroundStopInput, subclass);
    (void)data;
    return DefSubclassProc(button, message, wparam, lparam);
}

void drawBackground(const RECT &work, UINT dpi) {
    const auto px = [dpi](int value) { return MulDiv(value, static_cast<int>(dpi), 96); };
    const bool canStop = shown.phase == recording;
    const int width = px(canStop ? 300 : 216), height = px(40);
    SetWindowPos(window, HWND_TOPMOST, work.right - width - px(12), work.top + px(12), width, height,
                 SWP_NOACTIVATE | SWP_NOOWNERZORDER);
    SetDlgItemTextW(window, sourceID, shown.headline.c_str());
    const std::wstring elapsed = terminal(shown.phase) ? L"" : clockText(GetTickCount64() - phaseStarted, true);
    SetDlgItemTextW(window, clockID, elapsed.c_str());
    MoveWindow(GetDlgItem(window, sourceID), px(10), px(9), px(139), px(24), TRUE);
    MoveWindow(GetDlgItem(window, clockID), px(150), px(9), px(55), px(24), TRUE);
    MoveWindow(GetDlgItem(window, stopID), px(208), px(4), px(88), px(32), TRUE);
    ShowWindow(GetDlgItem(window, stopID), canStop ? SW_SHOWNOACTIVATE : SW_HIDE);
}

void render() {
    if (!window) return;
    // The screen the user is working on: the foreground window's monitor.
    const HMONITOR monitor = MonitorFromWindow(GetForegroundWindow(), MONITOR_DEFAULTTOPRIMARY);
    MONITORINFO info{};
    info.cbSize = sizeof(info);
    if (!GetMonitorInfoW(monitor, &info)) return;
    if (!shown.recordID.empty()) {
        drawBackground(info.rcWork, monitorDPI(monitor));
        return;
    }
    const Layout layout = layoutFor(shown, monitorDPI(monitor));
    Surface surface(layout.width, layout.height);
    if (!surface.valid()) return;
    // Rises with each frame and falls back smoothly between them.
    meter = shown.phase == recording ? std::max(captureLevel(), meter * 0.82f) : 0.0f;
    draw(surface, layout, shown, GetTickCount64() - phaseStarted, meter);
    const RECT &work = info.rcWork;
    // The card's bottom edge sits 24 DIPs above the work area, as on the Mac.
    POINT position{work.left + (work.right - work.left - layout.width) / 2,
                   work.bottom - layout.height + static_cast<LONG>((margin - 24.0f) * layout.scale)};
    SIZE size{layout.width, layout.height};
    POINT origin{0, 0};
    BLENDFUNCTION blend{AC_SRC_OVER, 0, 255, AC_SRC_ALPHA};
    UpdateLayeredWindow(window, nullptr, &position, &size, surface.dc, &origin, 0, &blend, ULW_ALPHA);
}

void hide() {
    hideDeadline = 0;
    if (!window) return;
    KillTimer(window, tickTimer);
    KillTimer(window, hideTimer);
    ShowWindow(window, SW_HIDE);
    meter = 0;
}

LRESULT CALLBACK procedure(HWND handle, UINT message, WPARAM wparam, LPARAM lparam) {
    switch (message) {
    case WM_MOUSEACTIVATE: return MA_NOACTIVATE;
    case WM_NCHITTEST:
        return shown.recordID.empty() ? HTTRANSPARENT : DefWindowProcW(handle, message, wparam, lparam);
    case WM_COMMAND:
        if (LOWORD(wparam) == stopID && HIWORD(wparam) == BN_CLICKED && shown.phase == recording &&
            !shown.recordID.empty() && handle == window) {
            jsti_window::emit(jsti_window::state.window, JSTI_EVENT_STOP_BACKGROUND_RECORDING, shown.recordID.c_str());
        }
        return 0;
    case WM_TIMER:
        if (wparam == tickTimer) render();
        if (wparam == hideTimer && terminal(shown.phase) && hideDeadline != 0) {
            const ULONGLONG now = GetTickCount64();
            if (now < hideDeadline) {
                SetTimer(handle, hideTimer, static_cast<UINT>(hideDeadline - now), nullptr);
                return 0;
            }
            const bool retiringBackgroundWindow = !shown.recordID.empty();
            shown = Content{};
            hide();
            if (retiringBackgroundWindow) DestroyWindow(handle);
        }
        return 0;
    case WM_DESTROY:
        KillTimer(handle, tickTimer);
        KillTimer(handle, hideTimer);
        hideDeadline = 0;
        if (handle == window) window = nullptr;
        return 0;
    default: return DefWindowProcW(handle, message, wparam, lparam);
    }
}

bool ensureWindow() {
    if (window) return true;
    const HINSTANCE instance = GetModuleHandleW(nullptr);
    if (!registered) {
        WNDCLASSW type{};
        type.lpfnWndProc = procedure;
        type.hInstance = instance;
        type.lpszClassName = className;
        type.hbrBackground = GetSysColorBrush(COLOR_WINDOW);
        type.hCursor = LoadCursorW(nullptr, IDC_ARROW);
        registered = RegisterClassW(&type) != 0 || GetLastError() == ERROR_CLASS_ALREADY_EXISTS;
        if (!registered) return false;
    }
    // Never activated and click-through: insertion keeps the user's field.
    DWORD style = WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE;
    if (shown.recordID.empty()) style |= WS_EX_LAYERED | WS_EX_TRANSPARENT;
    window = CreateWindowExW(style,
                             className, L"Just Speak to It", WS_POPUP, 0, 0, 1, 1, nullptr, nullptr, instance, nullptr);
    if (window && !shown.recordID.empty()) {
        for (int id : {sourceID, clockID, stopID}) {
            const bool button = id == stopID;
            HWND child = CreateWindowW(button ? L"BUTTON" : L"STATIC", button ? L"Stop recording" : L"",
                WS_VISIBLE | WS_CHILD | (button ? BS_PUSHBUTTON : SS_LEFT), 0, 0, 0, 0, window,
                reinterpret_cast<HMENU>(static_cast<INT_PTR>(id)), instance, nullptr);
            if (!child) { DestroyWindow(window); return false; }
            if (button && !SetWindowSubclass(child, backgroundStopInput, 1, 0)) {
                DestroyWindow(window);
                return false;
            }
            SendMessageW(child, WM_SETFONT, reinterpret_cast<WPARAM>(GetStockObject(DEFAULT_GUI_FONT)), FALSE);
        }
    }
    jsti::accessibility::attach(window);
    return window != nullptr;
}

} // namespace

bool stage(int phase, std::wstring headline, std::wstring subheadline, std::wstring live, int displayMilliseconds,
            bool compact, bool expanded, std::string recordID) {
    if (phase < hidden || phase >= phaseCount || headline.size() > 256 || subheadline.size() > 1024 ||
        live.size() > 2048 || displayMilliseconds < 0 || displayMilliseconds > 60000) {
        return false;
    }
    std::lock_guard<std::mutex> lock(stagedLock);
    staged = Content{phase, std::move(headline), std::move(subheadline), std::move(live), displayMilliseconds,
        compact, expanded && !compact, std::move(recordID)};
    return true;
}

void apply() {
    Content next;
    {
        std::lock_guard<std::mutex> lock(stagedLock);
        next = staged;
    }
    if (next == shown && !terminal(next.phase) &&
        (next.phase == hidden || (window && IsWindowVisible(window)))) return;
    const bool newRecord = next.recordID != shown.recordID;
    if (newRecord && window) DestroyWindow(window);
    const bool newPhase = next.phase != shown.phase || newRecord;
    shown = std::move(next);
    if (newPhase) phaseStarted = GetTickCount64();
    if (shown.phase == hidden) { hide(); return; }
    if (!ensureWindow()) return;
    KillTimer(window, hideTimer);
    hideDeadline = 0;
    if (terminal(shown.phase)) {
        KillTimer(window, tickTimer);
        const UINT duration = terminalDuration(shown);
        hideDeadline = GetTickCount64() + duration;
        SetTimer(window, hideTimer, duration, nullptr);
    } else {
        SetTimer(window, tickTimer, shown.recordID.empty() ? tickMilliseconds : 500, nullptr);
    }
    // The window's name is the current phase; screen readers announce each new phase.
    const std::wstring name = shown.subheadline.empty() ? shown.headline : shown.headline + L". " + shown.subheadline;
    SetWindowTextW(window, name.c_str());
    render();
    SetWindowPos(window, HWND_TOPMOST, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW | SWP_NOOWNERZORDER);
    // A result is announced every time it is staged: a repeated failure, such
    // as pressing Record again without a key, otherwise says nothing (#1400).
    if (newPhase || terminal(shown.phase)) {
        ++announcements;
        jsti::accessibility::announce(announcementSource(), name, shown.phase == failure);
    }
}

bool visible() { return window && IsWindowVisible(window); }

void refresh() {
    if (window && IsWindowVisible(window)) render();
}

void destroy() {
    hide();
    if (window) DestroyWindow(window);
    window = nullptr;
    shown = Content{};
    if (registered) UnregisterClassW(className, GetModuleHandleW(nullptr));
    registered = false;
}

bool saveSnapshot(const std::wstring &path, std::string &error) {
    const Layout layout = layoutFor(shown, 96);
    Surface surface(layout.width, layout.height);
    if (shown.phase == hidden || !surface.valid()) { error = "The recording HUD has nothing to show."; return false; }
    draw(surface, layout, shown, GetTickCount64() - phaseStarted, 0.55f);
    // Composite the premultiplied card over the window background.
    const COLORREF back = chrome::palette().window;
    std::vector<uint32_t> opaque(static_cast<size_t>(layout.width) * layout.height);
    for (size_t index = 0; index < opaque.size(); ++index) {
        const uint32_t pixel = surface.pixels[index];
        const uint32_t alpha = pixel >> 24;
        auto channel = [&](int shift, BYTE under) {
            return std::min<uint32_t>(255, ((pixel >> shift) & 0xFF) + under * (255 - alpha) / 255);
        };
        opaque[index] = 0xFF000000u | channel(16, GetRValue(back)) << 16 | channel(8, GetGValue(back)) << 8 |
                        channel(0, GetBValue(back));
    }
    BITMAPINFOHEADER info{};
    info.biSize = sizeof(info);
    info.biWidth = layout.width;
    info.biHeight = -layout.height;
    info.biPlanes = 1;
    info.biBitCount = 32;
    info.biCompression = BI_RGB;
    const DWORD bytes = static_cast<DWORD>(opaque.size() * sizeof(uint32_t));
    BITMAPFILEHEADER header{};
    header.bfType = 0x4D42;
    header.bfOffBits = sizeof(BITMAPFILEHEADER) + sizeof(BITMAPINFOHEADER);
    header.bfSize = header.bfOffBits + bytes;
    HANDLE file = CreateFileW(path.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE) { error = systemError("Creating the HUD snapshot file"); return false; }
    DWORD written = 0;
    const bool ok = WriteFile(file, &header, sizeof(header), &written, nullptr) && written == sizeof(header) &&
                    WriteFile(file, &info, sizeof(info), &written, nullptr) && written == sizeof(info) &&
                    WriteFile(file, opaque.data(), bytes, &written, nullptr) && written == bytes;
    CloseHandle(file);
    if (!ok) error = systemError("Writing the HUD snapshot file");
    return ok;
}

bool selfTest(std::string &error) {
    Content saved;
    {
        std::lock_guard<std::mutex> lock(stagedLock);
        saved = staged;
    }
    auto restore = [&] {
        {
            std::lock_guard<std::mutex> lock(stagedLock);
            staged = saved;
        }
        apply();
    };
    auto check = [&](bool condition, const char *problem) {
        if (!condition && error.empty()) error = std::string("Recording HUD: ") + problem;
        return condition;
    };
    const HWND foreground = GetForegroundWindow();
    stage(recording, L"Recording", L"Capturing audio", L"Could we move the catch-up to Friday?");
    apply();
    bool passed = check(window && IsWindowVisible(window), "the recording phase did not show the HUD.");
    if (passed) {
        const LONG_PTR style = GetWindowLongPtrW(window, GWL_EXSTYLE);
        const LONG_PTR required = WS_EX_LAYERED | WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_TRANSPARENT;
        passed = check((style & required) == required, "the window can take focus, clicks or a taskbar button.") &&
                 check(GetForegroundWindow() == foreground, "showing the HUD changed the foreground window.");
        RECT bounds{};
        MONITORINFO info{};
        info.cbSize = sizeof(info);
        GetWindowRect(window, &bounds);
        GetMonitorInfoW(MonitorFromWindow(window, MONITOR_DEFAULTTOPRIMARY), &info);
        const LONG centre = (bounds.left + bounds.right) / 2, workCentre = (info.rcWork.left + info.rcWork.right) / 2;
        passed = passed && check(bounds.bottom <= info.rcWork.bottom && bounds.top >= info.rcWork.top &&
                                 std::abs(centre - workCentre) <= 1 && info.rcWork.bottom - bounds.bottom < 64,
                                 "the HUD is not at the bottom centre of the work area.");
    }
    const Layout full = layoutFor(shown, 96);
    const ULONGLONG started = phaseStarted;
    stage(recording, L"Recording", L"Capturing audio",
          L"Could we move the catch-up to Friday? That gives us a little more time", 0, false, true);
    apply();
    const Layout expanded = layoutFor(shown, 96);
    passed = passed && check(expanded.card.Width == 500 && expanded.width > full.width &&
                             expanded.showsLive && phaseStarted == started && GetForegroundWindow() == foreground,
                             "expanded presentation did not widen the live card without resetting its clock or focus.");
    stage(recording, L"Recording", L"Capturing audio",
          L"Could we move the catch-up to Friday? That gives us a little more time", 0, true);
    apply();
    const Layout compact = layoutFor(shown, 96);
    passed = passed && check(compact.width < full.width && compact.height < full.height &&
                             compact.card.Width == 244 && compact.headline.Width == 0 && compact.showsMeter &&
                             compact.showsClock && compact.showsLive && phaseStarted == started &&
                             compact.liveShown.find(L"time") != std::wstring::npos,
                             "the compact card lost its layout, newest transcript or session clock.");
    passed = passed && check(clockText(59999, true) == L"59s" && clockText(83999, true) == L"1:23s",
                             "the compact clock did not use whole seconds.");
    stage(recording, L"Recording", L"Capturing audio", L"", 0, true);
    apply();
    passed = passed && check(!layoutFor(shown, 96).showsLive && layoutFor(shown, 96).subheadline.Width == 0,
                             "a disabled compact transcript showed placeholder status text.");
    stage(recording, L"Recording", L"Capturing audio", L"");
    apply();
    passed = passed && check(!shown.compact && phaseStarted == started && GetForegroundWindow() == foreground,
                             "switching back to the full card reset the clock or took focus.");
    stage(success, L"Completed", L"Transcript copied to the clipboard and saved to History.", L"");
    apply();
    passed = passed && check(IsWindowVisible(window), "the completed phase did not stay up.");
    stage(failure, L"Something went wrong", L"Synthetic failure.", L"", 3600, true);
    apply();
    passed = passed && check(terminalDuration(shown) == 3600, "the shortened error timer was not used.");
    passed = passed && check(!layoutFor(shown, 96).showsClock && compactStatus(shown) == L"Synthetic failure.",
                             "the compact error card lost its status or retained a clock.");
    passed = passed && check(!stage(failure, L"Error", L"", L"", -1), "an invalid error duration was accepted.");
    stage(failure, L"Something went wrong", L"Synthetic failure.", L"", 6000);
    apply();
    SendMessageW(window, WM_TIMER, hideTimer, 0);
    passed = passed && check(IsWindowVisible(window) && terminalDuration(shown) == 6000,
                             "an old short error timer hid a replacement error.");
    hideDeadline = GetTickCount64() - 1;
    const unsigned announcedBefore = announcements;
    stage(failure, L"Something went wrong", L"Synthetic failure.", L"", 6000);
    apply();
    SendMessageW(window, WM_TIMER, hideTimer, 0);
    passed = passed && check(IsWindowVisible(window) && hideDeadline > GetTickCount64(),
                             "an identical replacement error did not restart its timer.");
    passed = passed && check(announcements == announcedBefore + 1,
                             "an identical replacement error was not announced to screen readers.");
    stage(recording, L"Recording", L"Capturing audio", L"Live words");
    apply();
    const unsigned announcedRecording = announcements;
    stage(recording, L"Recording", L"Capturing audio", L"Live words and more");
    apply();
    passed = passed && check(announcements == announcedRecording,
                             "a live transcript update repeated the recording announcement.");
    stage(recording, L"Recording", L"Capturing audio", L"");
    apply();
    SendMessageW(window, WM_TIMER, hideTimer, 0);
    passed = passed && check(IsWindowVisible(window) && shown.phase == recording && hideDeadline == 0,
                             "an old error timer hid an active recording.");
    stage(recording, L"System Audio", L"", L"private words", 0, true, false, "9d044765-69ed-4bdf-bffc-82c7c18742cf");
    apply();
    RECT indicator{};
    GetWindowRect(window, &indicator);
    MONITORINFO info{sizeof(MONITORINFO)};
    GetMonitorInfoW(MonitorFromWindow(foreground, MONITOR_DEFAULTTOPRIMARY), &info);
    passed = passed && check(GetForegroundWindow() == foreground && IsWindowVisible(GetDlgItem(window, stopID)) &&
                             GetDlgItem(window, sourceID) && GetDlgItem(window, clockID) &&
                             indicator.top < info.rcWork.top + (info.rcWork.bottom - info.rcWork.top) / 2 &&
                             indicator.left > info.rcWork.left + (info.rcWork.right - info.rcWork.left) / 2,
                             "system-audio indicator lost its top-right placement, controls or focus safety.");
    stage(success, L"Completed", L"", L"", 100, true, false, "9d044765-69ed-4bdf-bffc-82c7c18742cf");
    apply();
    hideDeadline = GetTickCount64();
    SendMessageW(window, WM_TIMER, hideTimer, 0);
    stage(recording, L"Recording", L"Capturing audio", L"Microphone preview");
    apply();
    passed = passed && check(window && (GetWindowLongPtrW(window, GWL_EXSTYLE) & WS_EX_LAYERED) &&
                             !GetDlgItem(window, stopID) && IsWindowVisible(window) && GetForegroundWindow() == foreground,
                             "an expired background indicator prevented the next microphone HUD from rendering.");
    stage(hidden, L"", L"", L"");
    apply();
    passed = passed && check(!IsWindowVisible(window), "hiding the HUD left it on screen.");
    destroy();
    passed = passed && check(window == nullptr && hideDeadline == 0, "shutdown left the HUD or its timer alive.");
    restore();
    return passed;
}

} // namespace jsti::hud
