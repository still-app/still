#include "tray_popup.h"

#include <dwmapi.h>
#include <objidl.h>
#include <windowsx.h>

#include <algorithm>
#include <cmath>
#include <cstring>

namespace Gdiplus {
using std::max;
using std::min;
}  // namespace Gdiplus
#pragma warning(push)
#pragma warning(disable : 4458)
#include <gdiplus.h>
#pragma warning(pop)

namespace {

constexpr wchar_t kTrayPopupClassName[] = L"StillTrayPopupWindow";
constexpr UINT kDismissPopupMessage = WM_APP + 77;
constexpr DWORD kDwmWindowCornerPreferenceAttr = 33;
constexpr DWORD kDwmDoNotRound = 1;
constexpr DWORD kDwmBorderColorAttr = 34;

struct TrayPalette {
  Gdiplus::Color background;
  Gdiplus::Color hover_fill;
  Gdiplus::Color border;
  Gdiplus::Color separator;
  Gdiplus::Color primary_ink;
  Gdiplus::Color secondary_ink;
  Gdiplus::Color muted_ink;
  COLORREF dwm_border;
};

bool SystemUsesLightTrayTheme() {
  DWORD light = 0;
  DWORD bytes = sizeof(light);
  const LSTATUS status = RegGetValueW(
      HKEY_CURRENT_USER,
      L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
      L"SystemUsesLightTheme", RRF_RT_REG_DWORD, nullptr, &light, &bytes);
  if (status == ERROR_SUCCESS) {
    return light != 0;
  }
  bytes = sizeof(light);
  if (RegGetValueW(
          HKEY_CURRENT_USER,
          L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize",
          L"AppsUseLightTheme", RRF_RT_REG_DWORD, nullptr, &light,
          &bytes) == ERROR_SUCCESS) {
    return light != 0;
  }
  return false;
}

TrayPalette PaletteForTheme(bool light) {
  if (light) {
    return TrayPalette{
        Gdiplus::Color(255, 0xF6, 0xF8, 0xFA),
        Gdiplus::Color(255, 0xE4, 0xE8, 0xEC),
        Gdiplus::Color(255, 0xD5, 0xDA, 0xE0),
        Gdiplus::Color(255, 0xE2, 0xE6, 0xEB),
        Gdiplus::Color(255, 0x1A, 0x1E, 0x23),
        Gdiplus::Color(255, 0x5D, 0x65, 0x6F),
        Gdiplus::Color(255, 0x8B, 0x93, 0x9D),
        RGB(0xD5, 0xDA, 0xE0),
    };
  }
  return TrayPalette{
      Gdiplus::Color(255, 0x20, 0x25, 0x2A),
      Gdiplus::Color(255, 0x2D, 0x34, 0x3B),
      Gdiplus::Color(255, 0x3E, 0x45, 0x4D),
      Gdiplus::Color(255, 0x31, 0x38, 0x40),
      Gdiplus::Color(255, 0xF4, 0xF6, 0xF8),
      Gdiplus::Color(255, 0xA8, 0xB0, 0xB9),
      Gdiplus::Color(255, 0x76, 0x7E, 0x87),
      RGB(0x3E, 0x45, 0x4D),
  };
}

bool ContainsCjkCharacters(const std::wstring& text) {
  for (size_t i = 0; i < text.size(); ++i) {
    uint32_t cp = static_cast<uint32_t>(text[i]);
    if (cp >= 0xD800 && cp <= 0xDBFF && i + 1 < text.size()) {
      const uint32_t low = static_cast<uint32_t>(text[i + 1]);
      if (low >= 0xDC00 && low <= 0xDFFF) {
        cp = 0x10000 + ((cp - 0xD800) << 10) + (low - 0xDC00);
        ++i;
      }
    }
    if ((cp >= 0x3040 && cp <= 0x30FF) || (cp >= 0x3400 && cp <= 0x4DBF) ||
        (cp >= 0x4E00 && cp <= 0x9FFF) || (cp >= 0xAC00 && cp <= 0xD7AF) ||
        (cp >= 0xF900 && cp <= 0xFAFF) || (cp >= 0x20000 && cp <= 0x323AF)) {
      return true;
    }
  }
  return false;
}

std::unique_ptr<Gdiplus::FontFamily> ResolveMenuFontFamily(
    const std::wstring& text) {
  if (ContainsCjkCharacters(text)) {
    auto yahei = std::make_unique<Gdiplus::FontFamily>(L"Microsoft YaHei UI");
    if (yahei->IsAvailable()) return yahei;
  }
  auto segoe = std::make_unique<Gdiplus::FontFamily>(L"Segoe UI");
  if (segoe->IsAvailable()) return segoe;
  return std::unique_ptr<Gdiplus::FontFamily>(
      Gdiplus::FontFamily::GenericSansSerif()->Clone());
}

float ScaleForMonitorPoint(POINT pt) {
  const HMONITOR monitor = MonitorFromPoint(pt, MONITOR_DEFAULTTONEAREST);
  HDC screen = GetDC(nullptr);
  UINT dpi = 96;
  if (screen) {
    dpi = static_cast<UINT>(GetDeviceCaps(screen, LOGPIXELSX));
    ReleaseDC(nullptr, screen);
  }
  // Prefer per-monitor DPI when GetDpiForMonitor is available in shcore.dll.
  if (monitor != nullptr) {
    if (HMODULE shcore = LoadLibraryExW(
            L"shcore.dll", nullptr, LOAD_LIBRARY_SEARCH_SYSTEM32)) {
      using GetDpiForMonitorFn = HRESULT(WINAPI*)(HMONITOR, int, UINT*, UINT*);
      if (auto fn = reinterpret_cast<GetDpiForMonitorFn>(
              GetProcAddress(shcore, "GetDpiForMonitor"))) {
        UINT x = 96;
        UINT y = 96;
        if (SUCCEEDED(fn(monitor, 0, &x, &y)) && x > 0) {
          dpi = x;
        }
      }
      FreeLibrary(shcore);
    }
  }
  return std::max(1.0f, static_cast<float>(dpi) / 96.0f);
}

void DrawSemanticIcon(Gdiplus::Graphics& g, const std::string& icon,
                      bool active, bool checked, const Gdiplus::RectF& box,
                      const Gdiplus::Color& color, float stroke_w) {
  const float cx = box.X + box.Width * 0.5f;
  const float cy = box.Y + box.Height * 0.5f;
  const float s = std::min(box.Width, box.Height);
  Gdiplus::Pen pen(color, stroke_w);
  pen.SetStartCap(Gdiplus::LineCapSquare);
  pen.SetEndCap(Gdiplus::LineCapSquare);
  pen.SetLineJoin(Gdiplus::LineJoinMiter);
  Gdiplus::SolidBrush brush(color);

  if (icon == "status_active" || icon == "status_paused") {
    const float sq = std::round(6.0f * (s / 14.0f));
    const Gdiplus::RectF r(cx - sq * 0.5f, cy - sq * 0.5f, sq, sq);
    if (icon == "status_active" || active) {
      g.FillRectangle(&brush, r);
    } else {
      g.DrawRectangle(&pen, r);
    }
    return;
  }

  if (checked && icon.empty()) {
    const Gdiplus::PointF pts[3] = {
        {cx - s * 0.28f, cy + s * 0.02f},
        {cx - s * 0.06f, cy + s * 0.24f},
        {cx + s * 0.30f, cy - s * 0.22f},
    };
    g.DrawLines(&pen, pts, 3);
    return;
  }

  if (icon == "open") {
    const float h = s * 0.68f;
    const float x0 = cx - h * 0.5f;
    const float y0 = cy - h * 0.5f;
    g.DrawRectangle(&pen, Gdiplus::RectF(x0, y0, h, h));
    g.DrawLine(&pen, x0, y0 + h * 0.30f, x0 + h, y0 + h * 0.30f);
    return;
  }

  if (icon == "wallpaper") {
    const float w = s * 0.74f;
    const float h = s * 0.58f;
    const float x0 = cx - w * 0.5f;
    const float y0 = cy - h * 0.5f;
    g.DrawRectangle(&pen, Gdiplus::RectF(x0, y0, w, h));
    const Gdiplus::PointF ridge[3] = {
        {x0 + w * 0.14f, y0 + h * 0.82f},
        {x0 + w * 0.44f, y0 + h * 0.40f},
        {x0 + w * 0.82f, y0 + h * 0.82f},
    };
    g.DrawLines(&pen, ridge, 3);
    return;
  }

  if (icon == "next") {
    const float half = s * 0.28f;
    const Gdiplus::PointF tri[3] = {
        {cx - s * 0.26f, cy - half},
        {cx + s * 0.10f, cy},
        {cx - s * 0.26f, cy + half},
    };
    g.FillPolygon(&brush, tri, 3);
    g.DrawLine(&pen, cx + s * 0.22f, cy - half, cx + s * 0.22f, cy + half);
    return;
  }

  if (icon == "pause") {
    const float half = s * 0.28f;
    const float bw = std::max(1.5f, stroke_w * 1.15f);
    g.FillRectangle(&brush, Gdiplus::RectF(cx - s * 0.20f, cy - half, bw, half * 2.0f));
    g.FillRectangle(&brush, Gdiplus::RectF(cx + s * 0.20f - bw, cy - half, bw, half * 2.0f));
    return;
  }

  if (icon == "play") {
    const float half = s * 0.30f;
    const Gdiplus::PointF tri[3] = {
        {cx - s * 0.20f, cy - half},
        {cx + s * 0.26f, cy},
        {cx - s * 0.20f, cy + half},
    };
    g.FillPolygon(&brush, tri, 3);
    return;
  }

  if (icon == "star_filled" || icon == "star_outline") {
    Gdiplus::PointF pts[10];
    const float outer = s * 0.38f;
    const float inner = outer * 0.44f;
    constexpr float kPi = 3.14159265f;
    for (int i = 0; i < 10; ++i) {
      const float r = (i % 2 == 0) ? outer : inner;
      const float angle = -kPi * 0.5f + static_cast<float>(i) * (kPi / 5.0f);
      pts[i] = {cx + std::cos(angle) * r, cy + std::sin(angle) * r};
    }
    if (icon == "star_filled") {
      g.FillPolygon(&brush, pts, 10);
    } else {
      pen.SetLineJoin(Gdiplus::LineJoinRound);
      g.DrawPolygon(&pen, pts, 10);
    }
    return;
  }

  if (icon == "widgets") {
    const float cell = s * 0.25f;
    const float gap = s * 0.12f;
    const float x0 = cx - cell - gap * 0.5f;
    const float y0 = cy - cell - gap * 0.5f;
    g.DrawRectangle(&pen, Gdiplus::RectF(x0, y0, cell, cell));
    g.DrawRectangle(&pen, Gdiplus::RectF(x0 + cell + gap, y0, cell, cell));
    g.DrawRectangle(&pen, Gdiplus::RectF(x0, y0 + cell + gap, cell, cell));
    g.DrawRectangle(&pen, Gdiplus::RectF(x0 + cell + gap, y0 + cell + gap, cell, cell));
    return;
  }

  if (icon == "plugins") {
    const float sq = s * 0.48f;
    const Gdiplus::PointF diamond[4] = {
        {cx, cy - sq * 0.5f},
        {cx + sq * 0.5f, cy},
        {cx, cy + sq * 0.5f},
        {cx - sq * 0.5f, cy},
    };
    g.DrawPolygon(&pen, diamond, 4);
    return;
  }

  if (icon == "navigation") {
    const float half = s * 0.32f;
    g.DrawLine(&pen, cx - half, cy - half * 0.55f, cx + half, cy - half * 0.55f);
    g.DrawLine(&pen, cx - half, cy, cx + half, cy);
    g.DrawLine(&pen, cx - half, cy + half * 0.55f, cx + half * 0.5f, cy + half * 0.55f);
    return;
  }

  if (icon == "source_link") {
    const float half = s * 0.34f;
    const Gdiplus::PointF frame[5] = {
        {cx, cy - half},
        {cx - half, cy - half},
        {cx - half, cy + half},
        {cx + half, cy + half},
        {cx + half, cy},
    };
    g.DrawLines(&pen, frame, 5);
    const float tip_x = cx + half;
    const float tip_y = cy - half;
    const float wing = s * 0.24f;
    g.DrawLine(&pen, cx - s * 0.04f, cy + s * 0.04f, tip_x, tip_y);
    const Gdiplus::PointF head[3] = {
        {tip_x - wing, tip_y},
        {tip_x, tip_y},
        {tip_x, tip_y + wing},
    };
    g.DrawLines(&pen, head, 3);
    return;
  }

  if (icon == "quit") {
    const float h = s * 0.64f;
    const float left = cx - s * 0.30f;
    const float top = cy - h * 0.5f;
    const Gdiplus::PointF frame[4] = {
        {left + s * 0.26f, top},
        {left, top},
        {left, top + h},
        {left + s * 0.26f, top + h},
    };
    g.DrawLines(&pen, frame, 4);
    g.DrawLine(&pen, left + s * 0.14f, cy, cx + s * 0.30f, cy);
    const Gdiplus::PointF arrow[3] = {
        {cx + s * 0.12f, cy - s * 0.18f},
        {cx + s * 0.30f, cy},
        {cx + s * 0.12f, cy + s * 0.18f},
    };
    g.DrawLines(&pen, arrow, 3);
    return;
  }
}

void DrawSubmenuChevron(Gdiplus::Graphics& g, float cx, float cy, float size,
                        const Gdiplus::Color& color, float stroke_w) {
  Gdiplus::Pen pen(color, stroke_w);
  pen.SetStartCap(Gdiplus::LineCapSquare);
  pen.SetEndCap(Gdiplus::LineCapSquare);
  pen.SetLineJoin(Gdiplus::LineJoinMiter);
  const Gdiplus::PointF pts[3] = {
      {cx - size * 0.22f, cy - size * 0.42f},
      {cx + size * 0.22f, cy},
      {cx - size * 0.22f, cy + size * 0.42f},
  };
  g.DrawLines(&pen, pts, 3);
}

void EnsurePopupWindowClassRegistered(WNDPROC proc) {
  static bool registered = false;
  if (registered) return;
  WNDCLASSEXW wc{};
  wc.cbSize = sizeof(wc);
  wc.style = CS_HREDRAW | CS_VREDRAW | CS_DROPSHADOW;
  wc.lpfnWndProc = proc;
  wc.hInstance = GetModuleHandleW(nullptr);
  wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
  wc.lpszClassName = kTrayPopupClassName;
  RegisterClassExW(&wc);
  registered = true;
}

}  // namespace

class TrayPopupHost::PopupWindow
    : public std::enable_shared_from_this<PopupWindow> {
 public:
  PopupWindow(TrayPopupHost* host, PopupWindow* parent,
              const std::vector<TrayMenuEntry>& entries, bool light, float scale)
      : host_(host),
        parent_(parent),
        entries_(entries),
        light_(light),
        scale_(scale),
        palette_(PaletteForTheme(light)) {
    ComputeLayout();
  }

  ~PopupWindow() { Destroy(); }

  HWND hwnd() const { return hwnd_; }

  bool OwnsWindow(HWND target) const {
    if (!target) return false;
    if (hwnd_ == target) return true;
    return child_ && child_->OwnsWindow(target);
  }

  bool Show(HWND owner, const RECT& anchor_rect, bool is_submenu) {
    EnsurePopupWindowClassRegistered(&PopupWindow::WndProc);
    owner_ = owner;
    RECT bounds = FitInWorkArea(anchor_rect, is_submenu);
    hwnd_ = CreateWindowExW(
        WS_EX_TOPMOST | WS_EX_TOOLWINDOW, kTrayPopupClassName, L"",
        WS_POPUP | WS_CLIPSIBLINGS, bounds.left, bounds.top, width_, height_,
        owner, nullptr, GetModuleHandleW(nullptr), this);
    if (!hwnd_) return false;
    DwmSetWindowAttribute(hwnd_, kDwmWindowCornerPreferenceAttr,
                          &kDwmDoNotRound, sizeof(kDwmDoNotRound));
    DwmSetWindowAttribute(hwnd_, kDwmBorderColorAttr, &palette_.dwm_border,
                          sizeof(palette_.dwm_border));
    ShowWindow(hwnd_, SW_SHOW);
    SetForegroundWindow(hwnd_);
    UpdateWindow(hwnd_);
    return true;
  }

  void Destroy() {
    auto child = std::move(child_);
    open_submenu_index_ = -1;
    if (child) {
      child->Destroy();
    }
    if (hwnd_) {
      HWND window = hwnd_;
      hwnd_ = nullptr;
      SetWindowLongPtrW(window, GWLP_USERDATA, 0);
      DestroyWindow(window);
    }
  }

 private:
  struct RowLayout {
    size_t index = 0;
    int top = 0;
    int height = 0;
    bool interactive = false;
    bool submenu = false;
  };

  void ComputeLayout() {
    const int base_width = parent_ == nullptr ? 256 : 210;
    width_ = static_cast<int>(std::lround(base_width * scale_));
    outer_pad_y_ = static_cast<int>(std::lround(6 * scale_));
    pad_x_ = static_cast<int>(std::lround(12 * scale_));
    icon_box_ = static_cast<int>(std::lround(16 * scale_));
    icon_gap_ = static_cast<int>(std::lround(10 * scale_));
    rows_.reserve(entries_.size());
    int y = outer_pad_y_;
    for (size_t i = 0; i < entries_.size(); ++i) {
      const auto& entry = entries_[i];
      int row_h = static_cast<int>(std::lround(34 * scale_));
      bool interactive = entry.kind == "item" || entry.kind == "submenu";
      if (entry.kind == "separator") {
        row_h = static_cast<int>(std::lround(9 * scale_));
        interactive = false;
      } else if (entry.kind == "header") {
        row_h = entry.id == "rotation_status"
                    ? static_cast<int>(std::lround(22 * scale_))
                    : static_cast<int>(std::lround(26 * scale_));
        interactive = false;
      } else if (!entry.enabled) {
        interactive = false;
      }
      rows_.push_back(
          RowLayout{i, y, row_h, interactive, entry.kind == "submenu"});
      y += row_h;
    }
    height_ = y + outer_pad_y_;
  }

  RECT FitInWorkArea(const RECT& anchor, bool is_submenu) const {
    const POINT pt{anchor.left, anchor.top};
    const HMONITOR monitor = MonitorFromPoint(pt, MONITOR_DEFAULTTONEAREST);
    MONITORINFO mi{};
    mi.cbSize = sizeof(mi);
    RECT work{0, 0, GetSystemMetrics(SM_CXSCREEN),
              GetSystemMetrics(SM_CYSCREEN)};
    if (GetMonitorInfoW(monitor, &mi)) {
      work = mi.rcWork;
    }
    const int margin = static_cast<int>(std::lround(8 * scale_));
    int x = anchor.left;
    int y = anchor.top;
    if (is_submenu) {
      const int overlap = static_cast<int>(std::lround(2 * scale_));
      x = anchor.right - overlap;
      if (x + width_ > work.right - margin) {
        x = anchor.left - width_ + overlap;
      }
      y = anchor.top - outer_pad_y_;
      if (y + height_ > work.bottom - margin) {
        y = work.bottom - margin - height_;
      }
    } else {
      // Anchor neatly above the taskbar tray click or beside top/side taskbars.
      if (y - height_ - margin >= work.top && y >= work.bottom - margin * 4) {
        y = y - height_ - margin;
      } else if (y + height_ > work.bottom - margin) {
        y = work.bottom - margin - height_;
      }
      if (x + width_ > work.right - margin) {
        x = work.right - margin - width_;
      }
    }
    x = std::clamp(x, static_cast<int>(work.left + margin),
                   std::max(static_cast<int>(work.left + margin),
                            static_cast<int>(work.right - width_ - margin)));
    y = std::clamp(y, static_cast<int>(work.top + margin),
                   std::max(static_cast<int>(work.top + margin),
                            static_cast<int>(work.bottom - height_ - margin)));
    return RECT{x, y, x + width_, y + height_};
  }

  int RowAtY(int y) const {
    for (size_t i = 0; i < rows_.size(); ++i) {
      const auto& row = rows_[i];
      if (y >= row.top && y < row.top + row.height) {
        return static_cast<int>(i);
      }
    }
    return -1;
  }

  void SetHotIndex(int next) {
    if (hot_index_ == next) return;
    hot_index_ = next;
    Invalidate();
  }

  void Invalidate() {
    if (hwnd_) InvalidateRect(hwnd_, nullptr, FALSE);
  }

  void OpenSubmenuAt(int index) {
    if (open_submenu_index_ == index && child_) return;
    open_submenu_index_ = -1;
    child_.reset();
    if (index < 0 || static_cast<size_t>(index) >= rows_.size()) return;
    const auto& entry = entries_[rows_[index].index];
    if (entry.kind != "submenu" || entry.items.empty() || !entry.enabled ||
        !hwnd_) {
      return;
    }
    RECT window_rect{};
    GetWindowRect(hwnd_, &window_rect);
    const auto& row = rows_[index];
    RECT item_rect{window_rect.left, window_rect.top + row.top,
                   window_rect.right, window_rect.top + row.top + row.height};
    auto submenu =
        std::make_shared<PopupWindow>(host_, this, entry.items, light_, scale_);
    child_ = submenu;
    open_submenu_index_ = index;
    if (!submenu->Show(owner_, item_rect, true)) {
      child_.reset();
      open_submenu_index_ = -1;
      return;
    }
    Invalidate();
  }

  void CloseSubmenu() {
    if (!child_ && open_submenu_index_ == -1) return;
    open_submenu_index_ = -1;
    if (auto child = std::move(child_)) {
      child->Destroy();
    }
    Invalidate();
  }

  void MoveSelection(int delta) {
    if (rows_.empty()) return;
    const int count = static_cast<int>(rows_.size());
    int idx = hot_index_;
    for (int step = 0; step < count; ++step) {
      idx = (idx + delta + count) % count;
      if (rows_[idx].interactive) {
        SetHotIndex(idx);
        if (!rows_[idx].submenu) {
          CloseSubmenu();
        }
        return;
      }
    }
  }

  void ActivateIndex(int index) {
    if (index < 0 || static_cast<size_t>(index) >= rows_.size()) return;
    const auto& row = rows_[index];
    const auto& entry = entries_[row.index];
    if (!row.interactive || !entry.enabled) return;
    if (entry.kind == "submenu") {
      OpenSubmenuAt(index);
      return;
    }
    host_->InvokeSelection(entry.id);
  }

  void Paint(HDC hdc) const {
    if (width_ <= 0 || height_ <= 0) return;
    HDC mem_dc = CreateCompatibleDC(hdc);
    BITMAPINFO bmi{};
    bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    bmi.bmiHeader.biWidth = width_;
    bmi.bmiHeader.biHeight = -height_;
    bmi.bmiHeader.biPlanes = 1;
    bmi.bmiHeader.biBitCount = 32;
    bmi.bmiHeader.biCompression = BI_RGB;
    void* bits = nullptr;
    HBITMAP dib = CreateDIBSection(hdc, &bmi, DIB_RGB_COLORS, &bits, nullptr, 0);
    if (!dib) {
      DeleteDC(mem_dc);
      return;
    }
    HGDIOBJ old_bmp = SelectObject(mem_dc, dib);

    {
      Gdiplus::Graphics g(mem_dc);
      g.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
      g.SetTextRenderingHint(Gdiplus::TextRenderingHintClearTypeGridFit);
      g.Clear(palette_.background);

      const float stroke_w = std::max(1.2f, 1.25f * scale_);
      for (size_t i = 0; i < rows_.size(); ++i) {
        const auto& row = rows_[i];
        const auto& entry = entries_[row.index];

        if (entry.kind == "separator") {
          const float line_y =
              static_cast<float>(row.top) + static_cast<float>(row.height) * 0.5f;
          Gdiplus::Pen sep_pen(palette_.separator, 1.0f);
          g.DrawLine(&sep_pen, static_cast<float>(pad_x_), line_y,
                     static_cast<float>(width_ - pad_x_), line_y);
          continue;
        }

        const bool highlighted =
            row.interactive &&
            (static_cast<int>(i) == hot_index_ ||
             static_cast<int>(i) == open_submenu_index_);
        if (highlighted) {
          Gdiplus::SolidBrush hover_brush(palette_.hover_fill);
          g.FillRectangle(&hover_brush, 1, row.top, width_ - 2, row.height);
        }

        Gdiplus::Color text_color = palette_.primary_ink;
        float font_px = 13.0f * scale_;
        int font_style = Gdiplus::FontStyleRegular;
        if (entry.kind == "header") {
          const bool is_status = entry.id == "rotation_status";
          font_px = (is_status ? 11.5f : 12.5f) * scale_;
          font_style = is_status ? Gdiplus::FontStyleRegular
                                 : Gdiplus::FontStyleBold;
          text_color = (is_status && !entry.active) ? palette_.secondary_ink
                                                    : palette_.primary_ink;
          if (!is_status) {
            text_color = palette_.primary_ink;
          }
        } else if (!entry.enabled) {
          text_color = palette_.muted_ink;
        } else if (entry.is_default) {
          font_style = Gdiplus::FontStyleBold;
        }

        const float icon_x = static_cast<float>(pad_x_);
        const float icon_y = static_cast<float>(row.top) +
                             (static_cast<float>(row.height) -
                              static_cast<float>(icon_box_)) *
                                 0.5f;
        const Gdiplus::RectF icon_box_rect(icon_x, icon_y,
                                           static_cast<float>(icon_box_),
                                           static_cast<float>(icon_box_));
        if (!entry.icon.empty() || entry.checked) {
          Gdiplus::Color icon_color = text_color;
          if (entry.kind == "header" &&
              entry.id == "current_wallpaper") {
            icon_color = palette_.secondary_ink;
          } else if (entry.icon == "wallpaper") {
            icon_color = palette_.secondary_ink;
          }
          DrawSemanticIcon(g, entry.icon, entry.active, entry.checked,
                           icon_box_rect, icon_color, stroke_w);
        }

        const bool has_icon_slot =
            parent_ == nullptr || !entry.icon.empty() || entry.checked ||
            std::any_of(entries_.begin(), entries_.end(),
                        [](const TrayMenuEntry& item) {
                          return !item.icon.empty() || item.checked;
                        });
        const float text_x = has_icon_slot
                                 ? static_cast<float>(pad_x_ + icon_box_ + icon_gap_)
                                 : static_cast<float>(pad_x_);
        const float right_reserve =
            entry.kind == "submenu"
                ? static_cast<float>(pad_x_ + icon_box_)
                : static_cast<float>(pad_x_);
        const float text_w = std::max(10.0f, static_cast<float>(width_) - text_x - right_reserve);
        const Gdiplus::RectF text_rect(text_x, static_cast<float>(row.top), text_w,
                                       static_cast<float>(row.height));
        const auto family = ResolveMenuFontFamily(entry.label);
        Gdiplus::Font font(family.get(), font_px, font_style, Gdiplus::UnitPixel);
        Gdiplus::StringFormat fmt;
        fmt.SetAlignment(Gdiplus::StringAlignmentNear);
        fmt.SetLineAlignment(Gdiplus::StringAlignmentCenter);
        fmt.SetTrimming(Gdiplus::StringTrimmingEllipsisCharacter);
        fmt.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap);
        Gdiplus::SolidBrush text_brush(text_color);
        g.DrawString(entry.label.c_str(), static_cast<INT>(entry.label.size()),
                     &font, text_rect, &fmt, &text_brush);

        if (entry.kind == "submenu") {
          const float chev_cx =
              static_cast<float>(width_ - pad_x_) - 4.0f * scale_;
          const float chev_cy =
              static_cast<float>(row.top) + static_cast<float>(row.height) * 0.5f;
          DrawSubmenuChevron(g, chev_cx, chev_cy, 10.0f * scale_,
                             palette_.secondary_ink, stroke_w);
        }
      }

      Gdiplus::Pen border_pen(palette_.border, 1.0f);
      g.DrawRectangle(&border_pen, 0, 0, width_ - 1, height_ - 1);
    }

    BitBlt(hdc, 0, 0, width_, height_, mem_dc, 0, 0, SRCCOPY);
    SelectObject(mem_dc, old_bmp);
    DeleteObject(dib);
    DeleteDC(mem_dc);
  }

  static LRESULT CALLBACK WndProc(HWND hwnd, UINT msg, WPARAM wparam,
                                  LPARAM lparam) {
    if (msg == WM_NCCREATE) {
      auto* cs = reinterpret_cast<CREATESTRUCTW*>(lparam);
      SetWindowLongPtrW(hwnd, GWLP_USERDATA,
                        reinterpret_cast<LONG_PTR>(cs->lpCreateParams));
      return TRUE;
    }
    auto* self =
        reinterpret_cast<PopupWindow*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (!self) return DefWindowProcW(hwnd, msg, wparam, lparam);
    auto keep_alive = self->weak_from_this().lock();
    if (!keep_alive) return DefWindowProcW(hwnd, msg, wparam, lparam);
    return keep_alive->HandleMessage(hwnd, msg, wparam, lparam);
  }

  LRESULT HandleMessage(HWND hwnd, UINT msg, WPARAM wparam, LPARAM lparam) {
    switch (msg) {
      case kDismissPopupMessage:
        host_->Dismiss();
        return 0;
      case WM_ERASEBKGND:
        return 1;
      case WM_PAINT: {
        PAINTSTRUCT ps{};
        HDC hdc = BeginPaint(hwnd, &ps);
        Paint(hdc);
        EndPaint(hwnd, &ps);
        return 0;
      }
      case WM_MOUSEMOVE: {
        if (!tracking_mouse_) {
          TRACKMOUSEEVENT tme{};
          tme.cbSize = sizeof(tme);
          tme.dwFlags = TME_LEAVE;
          tme.hwndTrack = hwnd;
          TrackMouseEvent(&tme);
          tracking_mouse_ = true;
        }
        const int idx = RowAtY(GET_Y_LPARAM(lparam));
        if (idx >= 0 && rows_[idx].interactive) {
          SetHotIndex(idx);
          if (rows_[idx].submenu) {
            OpenSubmenuAt(idx);
          } else {
            CloseSubmenu();
          }
        } else {
          SetHotIndex(-1);
        }
        return 0;
      }
      case WM_MOUSELEAVE:
        tracking_mouse_ = false;
        if (!child_) {
          SetHotIndex(-1);
        }
        return 0;
      case WM_LBUTTONUP:
      case WM_RBUTTONUP: {
        const int idx = RowAtY(GET_Y_LPARAM(lparam));
        ActivateIndex(idx);
        return 0;
      }
      case WM_KEYDOWN:
        switch (wparam) {
          case VK_DOWN:
            MoveSelection(1);
            return 0;
          case VK_UP:
            MoveSelection(-1);
            return 0;
          case VK_RIGHT:
            if (hot_index_ >= 0 && rows_[hot_index_].submenu) {
              OpenSubmenuAt(hot_index_);
            }
            return 0;
          case VK_LEFT:
            if (parent_ != nullptr) {
              if (HWND parent_hwnd = parent_->hwnd()) {
                SetFocus(parent_hwnd);
              }
              parent_->CloseSubmenu();
            }
            return 0;
          case VK_RETURN:
            ActivateIndex(hot_index_);
            return 0;
          case VK_ESCAPE:
            host_->Dismiss();
            return 0;
        }
        break;
      case WM_ACTIVATE: {
        if (LOWORD(wparam) == WA_INACTIVE) {
          HWND next = reinterpret_cast<HWND>(lparam);
          if (!host_->OwnsWindow(next)) {
            HWND target = host_->root_ && host_->root_->hwnd()
                              ? host_->root_->hwnd()
                              : hwnd;
            PostMessageW(target, kDismissPopupMessage, 0, 0);
          }
        }
        return 0;
      }
      case WM_NCDESTROY:
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);
        if (hwnd_ == hwnd) hwnd_ = nullptr;
        break;
    }
    return DefWindowProcW(hwnd, msg, wparam, lparam);
  }

  TrayPopupHost* host_;
  PopupWindow* parent_;
  HWND owner_ = nullptr;
  HWND hwnd_ = nullptr;
  std::vector<TrayMenuEntry> entries_;
  std::vector<RowLayout> rows_;
  std::shared_ptr<PopupWindow> child_;
  bool light_;
  float scale_;
  TrayPalette palette_;
  int width_ = 256;
  int height_ = 120;
  int outer_pad_y_ = 6;
  int pad_x_ = 12;
  int icon_box_ = 16;
  int icon_gap_ = 10;
  int hot_index_ = -1;
  int open_submenu_index_ = -1;
  bool tracking_mouse_ = false;
};

TrayPopupHost::TrayPopupHost() {
  Gdiplus::GdiplusStartupInput input;
  gdiplus_started_ =
      Gdiplus::GdiplusStartup(&gdiplus_token_, &input, nullptr) == Gdiplus::Ok;
}

TrayPopupHost::~TrayPopupHost() {
  Dismiss();
  if (gdiplus_started_) {
    Gdiplus::GdiplusShutdown(gdiplus_token_);
    gdiplus_started_ = false;
  }
}

void TrayPopupHost::Show(HWND owner, POINT anchor,
                         const std::vector<TrayMenuEntry>& entries,
                         std::function<void(const std::string&)> on_select) {
  Dismiss();
  if (entries.empty()) return;
  if (!gdiplus_started_) {
    Gdiplus::GdiplusStartupInput input;
    gdiplus_started_ =
        Gdiplus::GdiplusStartup(&gdiplus_token_, &input, nullptr) == Gdiplus::Ok;
  }
  on_select_ = std::move(on_select);
  const float scale = ScaleForMonitorPoint(anchor);
  const bool light = SystemUsesLightTrayTheme();
  auto popup = std::make_shared<PopupWindow>(this, nullptr, entries, light, scale);
  root_ = popup;
  const RECT anchor_rect{anchor.x, anchor.y, anchor.x, anchor.y};
  if (!popup->Show(owner, anchor_rect, false)) {
    root_.reset();
  }
}

void TrayPopupHost::Dismiss() {
  on_select_ = nullptr;
  if (auto root = std::move(root_)) {
    root->Destroy();
  }
}

bool TrayPopupHost::IsVisible() const {
  return root_ != nullptr && root_->hwnd() != nullptr;
}

bool TrayPopupHost::OwnsWindow(HWND hwnd) const {
  return root_ != nullptr && root_->OwnsWindow(hwnd);
}

void TrayPopupHost::InvokeSelection(const std::string& action) {
  auto callback = std::move(on_select_);
  std::string chosen = action;
  Dismiss();
  if (callback && !chosen.empty()) {
    callback(chosen);
  }
}
