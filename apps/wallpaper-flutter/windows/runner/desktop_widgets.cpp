#include "desktop_widgets.h"

#include <flutter/standard_method_codec.h>
#include <objidl.h>
#include <shellscalingapi.h>
#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <unordered_set>

namespace Gdiplus { using std::max; using std::min; }
#pragma warning(push)
#pragma warning(disable : 4458)
#include <gdiplus.h>
#pragma warning(pop)

#include "desktop_widget_renderer.h"
#include "utils.h"

namespace {

using Val = flutter::EncodableValue;
using Map = flutter::EncodableMap;
using List = flutter::EncodableList;
constexpr wchar_t kOverlayClassName[] = L"StillDesktopWidgetOverlay";

const Val* FindVal(const Map* m, const char* k, const char* alt = nullptr) {
  if (!m) return nullptr;
  if (auto it = m->find(Val(k)); it != m->end()) return &it->second;
  if (alt) if (auto it = m->find(Val(alt)); it != m->end()) return &it->second;
  return nullptr;
}
template <typename T>
std::optional<T> ReadAs(const Val* v) {
  const auto* p = v ? std::get_if<T>(v) : nullptr;
  return p ? std::optional<T>(*p) : std::nullopt;
}
std::optional<double> ReadNum(const Val* v) {
  if (!v) return std::nullopt;
  if (auto* d = std::get_if<double>(v)) return *d;
  if (auto* i = std::get_if<int32_t>(v)) return static_cast<double>(*i);
  if (auto* i64 = std::get_if<int64_t>(v)) return static_cast<double>(*i64);
  return std::nullopt;
}
std::optional<uint32_t> ReadColor(const Val* v) {
  if (!v) return std::nullopt;
  if (auto* i = std::get_if<int32_t>(v)) return static_cast<uint32_t>(*i);
  if (auto* i64 = std::get_if<int64_t>(v)) return static_cast<uint32_t>(*i64);
  const auto* s = std::get_if<std::string>(v);
  if (!s || s->empty()) return std::nullopt;
  size_t pos = (*s)[0] == '#' ? 1 : (s->size() > 2 && (*s)[0] == '0' && ((*s)[1] == 'x' || (*s)[1] == 'X') ? 2 : 0);
  const size_t digits = s->size() - pos;
  if (digits != 6 && digits != 8) return std::nullopt;
  char* end = nullptr;
  const unsigned long val = std::strtoul(s->c_str() + pos, &end, 16);
  if (end != s->c_str() + s->size()) return std::nullopt;
  return digits == 6 ? (0xFF000000u | static_cast<uint32_t>(val)) : static_cast<uint32_t>(val);
}

double MonitorDpiScale(HMONITOR mon) {
  UINT dx = 96, dy = 96;
  if (mon && SUCCEEDED(GetDpiForMonitor(mon, MDT_EFFECTIVE_DPI, &dx, &dy)) && dx > 0)
    return static_cast<double>(dx) / 96.0;
  if (HDC dc = GetDC(nullptr)) {
    const int lx = GetDeviceCaps(dc, LOGPIXELSX);
    ReleaseDC(nullptr, dc);
    if (lx > 0) return static_cast<double>(lx) / 96.0;
  }
  return 1.0;
}

List EnumerateMonitors() {
  List monitors;
  EnumDisplayMonitors(
      nullptr, nullptr,
      [](HMONITOR mon, HDC, LPRECT, LPARAM lp) -> BOOL {
        auto* out = reinterpret_cast<List*>(lp);
        MONITORINFOEXW mi{}; mi.cbSize = sizeof(mi);
        if (!GetMonitorInfoW(mon, &mi)) return TRUE;
        std::string id = Utf8FromUtf16(mi.szDevice);
        if (id.empty()) id = "monitor_" + std::to_string(out->size());
        std::string name = id.rfind("\\\\.\\", 0) == 0 ? id.substr(4) : id;
        out->emplace_back(Map{
            {Val("id"), Val(id)}, {Val("name"), Val(name)},
            {Val("left"), Val(static_cast<int>(mi.rcMonitor.left))}, {Val("top"), Val(static_cast<int>(mi.rcMonitor.top))},
            {Val("x"), Val(static_cast<int>(mi.rcMonitor.left))}, {Val("y"), Val(static_cast<int>(mi.rcMonitor.top))},
            {Val("width"), Val(static_cast<int>(mi.rcMonitor.right - mi.rcMonitor.left))},
            {Val("height"), Val(static_cast<int>(mi.rcMonitor.bottom - mi.rcMonitor.top))},
            {Val("workLeft"), Val(static_cast<int>(mi.rcWork.left))}, {Val("workTop"), Val(static_cast<int>(mi.rcWork.top))},
            {Val("workX"), Val(static_cast<int>(mi.rcWork.left))}, {Val("workY"), Val(static_cast<int>(mi.rcWork.top))},
            {Val("workWidth"), Val(static_cast<int>(mi.rcWork.right - mi.rcWork.left))},
            {Val("workHeight"), Val(static_cast<int>(mi.rcWork.bottom - mi.rcWork.top))},
            {Val("dpiScale"), Val(MonitorDpiScale(mon))},
            {Val("primary"), Val((mi.dwFlags & MONITORINFOF_PRIMARY) != 0)},
            {Val("isPrimary"), Val((mi.dwFlags & MONITORINFOF_PRIMARY) != 0)},
        });
        return TRUE;
      },
      reinterpret_cast<LPARAM>(&monitors));
  return monitors;
}

bool ParsePayload(const Map& map, DesktopWidgetPayload* out) {
  const auto id = ReadAs<std::string>(FindVal(&map, "id"));
  if (!id || id->empty()) return false;
  DesktopWidgetPayload p;
  p.id = *id;
  const Map* style = FindVal(&map, "style") ? std::get_if<Map>(FindVal(&map, "style")) : nullptr;
  const Map* rect = FindVal(&map, "rect") ? std::get_if<Map>(FindVal(&map, "rect")) : nullptr;
  const Map* content = FindVal(&map, "content") ? std::get_if<Map>(FindVal(&map, "content")) : nullptr;
  auto get = [&](const char* k, const char* alt = nullptr) -> const Val* {
    if (auto* v = FindVal(&map, k, alt)) return v;
    if (auto* v = FindVal(style, k, alt)) return v;
    return FindVal(rect, k, alt);
  };
  auto str = [&](const char* k, const char* alt, std::string* d, bool allow_empty = true) {
    if (auto v = ReadAs<std::string>(get(k, alt)); v && (allow_empty || !v->empty())) *d = *v;
  };
  auto flg = [&](const char* k, const char* alt, bool* d) { if (auto v = ReadAs<bool>(get(k, alt))) *d = *v; };
  auto dbl = [&](const char* k, const char* alt, double* d) { if (auto v = ReadNum(get(k, alt))) *d = *v; };
  auto col = [&](const char* k, const char* alt, uint32_t* d) { if (auto v = ReadColor(get(k, alt))) *d = *v; };

  str("renderHash", "render_hash", &p.render_hash);
  if (auto v = ReadNum(get("x"))) p.x = static_cast<int>(std::lround(*v));
  if (auto v = ReadNum(get("y"))) p.y = static_cast<int>(std::lround(*v));
  if (auto v = ReadNum(get("width"))) p.width = std::max(1, static_cast<int>(std::lround(*v)));
  if (auto v = ReadNum(get("height"))) p.height = std::max(1, static_cast<int>(std::lround(*v)));
  if (auto v = ReadNum(get("dpiScale", "dpi_scale")); v && *v > 0.0) p.dpi_scale = *v;
  else p.dpi_scale = MonitorDpiScale(MonitorFromPoint(POINT{p.x, p.y}, MONITOR_DEFAULTTONEAREST));
  str("layer", nullptr, &p.layer); flg("locked", nullptr, &p.locked);
  flg("clickThrough", "click_through", &p.click_through);
  flg("shadowEnabled", "shadow_enabled", &p.shadow_enabled);
  dbl("shadowBlur", "shadow_blur", &p.shadow_blur);
  dbl("shadowOpacity", "shadow_opacity", &p.shadow_opacity);
  col("backgroundColor", "background_color", &p.background_color);
  if (auto v = ReadNum(get("backgroundOpacity", "background_opacity"))) {
    p.background_opacity = *v; p.has_background_opacity = true;
  }
  dbl("borderRadius", "border_radius", &p.border_radius);
  flg("glass", nullptr, &p.glass);
  dbl("borderWidth", "border_width", &p.border_width);
  col("borderColor", "border_color", &p.border_color);
  str("fontFamily", "font_family", &p.font_family, false);
  dbl("fontSize", "font_size", &p.font_size);
  col("textColor", "text_color", &p.text_color);
  dbl("padding", nullptr, &p.padding); str("alignment", nullptr, &p.alignment);

  const Val* bv = content ? FindVal(content, "blocks", "contentBlocks") : nullptr;
  if (!bv) bv = FindVal(&map, "blocks", "contentBlocks");
  if (bv) {
    if (const auto* list = std::get_if<List>(bv)) {
      for (const auto& item : *list) {
        const auto* bm = std::get_if<Map>(&item);
        if (!bm) continue;
        DesktopWidgetBlock b;
        if (auto v = ReadAs<std::string>(FindVal(bm, "type", "kind"))) b.type = *v;
        if (auto v = ReadAs<std::string>(FindVal(bm, "text", "content"))) b.text = *v;
        if (auto v = ReadAs<std::string>(FindVal(bm, "attribution"))) b.attribution = *v;
        if (auto v = ReadAs<std::string>(FindVal(bm, "label"))) b.label = *v;
        if (auto v = ReadAs<std::string>(FindVal(bm, "value"))) b.value = *v;
        if (auto v = ReadNum(FindVal(bm, "max_lines", "maxLines"))) b.max_lines = static_cast<int>(std::lround(*v));
        b.font_size = ReadNum(FindVal(bm, "fontSize", "font_size"));
        b.text_color = ReadColor(FindVal(bm, "textColor", "text_color"));
        b.alignment = ReadAs<std::string>(FindVal(bm, "alignment"));
        p.blocks.push_back(std::move(b));
      }
    }
  }
  const Val* ev = content ? FindVal(content, "emptyState", "empty_state") : nullptr;
  if (!ev) ev = FindVal(&map, "emptyState", "empty_state");
  if (ev) {
    if (const auto* em = std::get_if<Map>(ev)) {
      DesktopWidgetEmptyState es;
      if (auto v = ReadAs<std::string>(FindVal(em, "title"))) es.title = *v;
      if (auto v = ReadAs<std::string>(FindVal(em, "detail", "subtitle"))) es.detail = *v;
      p.empty_state = std::move(es);
    }
  }
  *out = std::move(p);
  return true;
}

void DestroyOverlayHwnd(HWND hwnd) {
  if (!hwnd) return;
  SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);
  DestroyWindow(hwnd);
}

HWND LayerInsertAfter(const std::string& layer) {
  if (layer == "always_on_top") return HWND_TOPMOST;
  if (layer == "normal") return HWND_NOTOPMOST;
  return HWND_BOTTOM;
}

// Locates the desktop shell host (Progman or the WorkerW hosting SHELLDLL_DefView).
// Setting this window as the *owner* (GWLP_HWNDPARENT) of a WS_POPUP widget keeps
// desktop_bottom widgets visible across Win+D without converting them to WS_CHILD
// or breaking UpdateLayeredWindow / WM_NCHITTEST hit-testing.
HWND FindDesktopShellWindow() {
  HWND progman = FindWindowW(L"Progman", nullptr);
  if (progman && FindWindowExW(progman, nullptr, L"SHELLDLL_DefView", nullptr)) {
    return progman;
  }
  HWND worker_with_shell = nullptr;
  EnumWindows(
      [](HWND hwnd, LPARAM lp) -> BOOL {
        if (FindWindowExW(hwnd, nullptr, L"SHELLDLL_DefView", nullptr)) {
          *reinterpret_cast<HWND*>(lp) = hwnd;
          return FALSE;
        }
        return TRUE;
      },
      reinterpret_cast<LPARAM>(&worker_with_shell));
  return worker_with_shell ? worker_with_shell : progman;
}

bool IsDesktopShellForeground() {
  HWND fg = GetForegroundWindow();
  if (!fg) return false;
  if (FindWindowExW(fg, nullptr, L"SHELLDLL_DefView", nullptr) != nullptr) return true;
  wchar_t cls[64]{};
  if (GetClassNameW(fg, cls, ARRAYSIZE(cls)) > 0) {
    return wcscmp(cls, L"Progman") == 0 || wcscmp(cls, L"WorkerW") == 0;
  }
  return false;
}

}  // namespace

DesktopWidgetHost::DesktopWidgetHost(flutter::BinaryMessenger* messenger) {
  Gdiplus::GdiplusStartupInput input;
  gdiplus_started_ = Gdiplus::GdiplusStartup(&gdiplus_token_, &input, nullptr) == Gdiplus::Ok;
  WNDCLASSEXW wc{sizeof(WNDCLASSEXW)};
  wc.lpfnWndProc = &DesktopWidgetHost::OverlayWndProc;
  wc.hInstance = GetModuleHandleW(nullptr);
  wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
  wc.lpszClassName = kOverlayClassName;
  if (RegisterClassExW(&wc) != 0) class_registered_ = true;

  channel_ = std::make_unique<flutter::MethodChannel<Val>>(
      messenger, "still/desktop_widgets", &flutter::StandardMethodCodec::GetInstance());
  channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    HandleMethodCall(call, std::move(result));
  });
}

DesktopWidgetHost::~DesktopWidgetHost() {
  if (channel_) channel_->SetMethodCallHandler(nullptr);
  channel_.reset();
  ClearAll();
  if (class_registered_) { UnregisterClassW(kOverlayClassName, GetModuleHandleW(nullptr)); class_registered_ = false; }
  if (gdiplus_started_) { Gdiplus::GdiplusShutdown(gdiplus_token_); gdiplus_started_ = false; }
}

void DesktopWidgetHost::NotifyDisplaysChanged() {
  if (!channel_) return;
  channel_->InvokeMethod("displaysMetricsChanged",
                         std::make_unique<Val>(Map{{Val("monitors"), Val(EnumerateMonitors())}}));
}

void DesktopWidgetHost::ClearAll() {
  for (auto& pair : entries_) DestroyOverlayHwnd(pair.second->hwnd);
  entries_.clear();
}

void DesktopWidgetHost::HandleMethodCall(
    const flutter::MethodCall<Val>& call,
    std::unique_ptr<flutter::MethodResult<Val>> result) {
  const std::string& method = call.method_name();
  if (method == "capabilities") {
    result->Success(Val(Map{
        {Val("supported"), Val(gdiplus_started_)}, {Val("backend"), Val("win32_layered_gdiplus")},
        {Val("surfaces"), List{Val("in_app"), Val("desktop")}}, {Val("supportsClickThrough"), Val(true)},
        {Val("supportsLayers"), List{Val("desktop_bottom"), Val("normal"), Val("always_on_top")}},
        {Val("supportsGlass"), Val(true)}, {Val("glassMode"), Val("layered_tint")},
        {Val("monitors"), Val(EnumerateMonitors())},
    }));
  } else if (method == "syncWidgets") {
    const auto* args = call.arguments();
    const auto* map = args ? std::get_if<Map>(args) : nullptr;
    const List* list = map ? (FindVal(map, "widgets") ? std::get_if<List>(FindVal(map, "widgets")) : nullptr)
                           : (args ? std::get_if<List>(args) : nullptr);
    if (!list) { result->Error("invalid_arguments", "Expected a widgets list"); return; }
    SyncWidgets(*list);
    result->Success();
  } else if (method == "removeWidget") {
    const auto* args = call.arguments();
    const auto* map = args ? std::get_if<Map>(args) : nullptr;
    const auto id = ReadAs<std::string>(map ? FindVal(map, "id") : args);
    if (!id || id->empty()) { result->Error("invalid_arguments", "Expected a widget id"); return; }
    RemoveWidget(*id);
    result->Success();
  } else if (method == "clearAll") {
    ClearAll();
    result->Success();
  } else {
    result->NotImplemented();
  }
}

void DesktopWidgetHost::SyncWidgets(const List& widgets) {
  std::unordered_set<std::string> active;
  for (const auto& item : widgets) {
    const auto* map = std::get_if<Map>(&item);
    DesktopWidgetPayload p;
    if (!map || !ParsePayload(*map, &p)) continue;
    active.insert(p.id);

    auto& slot = entries_[p.id];
    const bool is_new = !slot || !slot->hwnd;
    if (is_new) {
      slot = std::make_unique<OverlayEntry>();
      slot->host = this; slot->id = p.id; slot->layer = p.layer;
      slot->locked = p.locked; slot->click_through = p.click_through;
      DWORD ex = WS_EX_LAYERED | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE |
                 (p.click_through ? WS_EX_TRANSPARENT : 0);
      slot->hwnd = CreateWindowExW(ex, kOverlayClassName, L"", WS_POPUP, p.x, p.y,
                                   p.width, p.height, nullptr, nullptr,
                                   GetModuleHandleW(nullptr), slot.get());
      if (!slot->hwnd) { entries_.erase(p.id); continue; }
    }
    const bool same_visual = !is_new && !p.render_hash.empty() && slot->render_hash == p.render_hash &&
                             slot->width == p.width && slot->height == p.height &&
                             std::abs(slot->dpi_scale - p.dpi_scale) < 0.001;
    if (same_visual && slot->x == p.x && slot->y == p.y && slot->layer == p.layer &&
        slot->locked == p.locked && slot->click_through == p.click_through) continue;

    const bool layer_changed = is_new || slot->layer != p.layer;
    slot->render_hash = p.render_hash; slot->layer = p.layer;
    slot->x = p.x; slot->y = p.y; slot->width = p.width; slot->height = p.height;
    slot->dpi_scale = p.dpi_scale; slot->locked = p.locked; slot->click_through = p.click_through;
    if (!same_visual && gdiplus_started_) RenderDesktopWidgetToLayeredWindow(slot->hwnd, p);
    ApplyWindowState(*slot, layer_changed);
  }
  for (auto it = entries_.begin(); it != entries_.end();) {
    if (active.find(it->first) == active.end()) { DestroyOverlayHwnd(it->second->hwnd); it = entries_.erase(it); }
    else ++it;
  }
}

void DesktopWidgetHost::RemoveWidget(const std::string& id) {
  if (const auto it = entries_.find(id); it != entries_.end()) {
    DestroyOverlayHwnd(it->second->hwnd);
    entries_.erase(it);
  }
}

void DesktopWidgetHost::ApplyWindowState(OverlayEntry& entry, bool force_zorder) {
  if (!entry.hwnd) return;
  const LONG_PTR ex = GetWindowLongPtrW(entry.hwnd, GWL_EXSTYLE);
  const LONG_PTR want = entry.click_through ? (ex | WS_EX_TRANSPARENT) : (ex & ~WS_EX_TRANSPARENT);
  if (want != ex) SetWindowLongPtrW(entry.hwnd, GWL_EXSTYLE, want);

  const HWND desired_owner = entry.layer == "desktop_bottom" ? FindDesktopShellWindow() : nullptr;
  const HWND current_owner = reinterpret_cast<HWND>(GetWindowLongPtrW(entry.hwnd, GWLP_HWNDPARENT));
  if (desired_owner != current_owner) {
    SetWindowLongPtrW(entry.hwnd, GWLP_HWNDPARENT, reinterpret_cast<LONG_PTR>(desired_owner));
  }

  UINT flags = SWP_NOACTIVATE | SWP_SHOWWINDOW | SWP_NOSIZE | (want != ex ? SWP_FRAMECHANGED : 0);
  if (!force_zorder && entry.layer != "desktop_bottom") flags |= SWP_NOZORDER;
  HWND insert_after = LayerInsertAfter(entry.layer);
  if (entry.layer == "desktop_bottom" && IsDesktopShellForeground()) {
    insert_after = HWND_TOP;
  }
  SetWindowPos(entry.hwnd, insert_after, entry.x, entry.y, entry.width, entry.height, flags);
}

void DesktopWidgetHost::EmitWidgetMoved(OverlayEntry& entry) {
  if (!entry.hwnd || !channel_) return;
  RECT rc{};
  if (!GetWindowRect(entry.hwnd, &rc)) return;
  entry.x = rc.left; entry.y = rc.top;
  std::string monitor_id;
  if (HMONITOR mon = MonitorFromWindow(entry.hwnd, MONITOR_DEFAULTTONEAREST)) {
    MONITORINFOEXW mi{}; mi.cbSize = sizeof(mi);
    if (GetMonitorInfoW(mon, &mi)) monitor_id = Utf8FromUtf16(mi.szDevice);
  }
  channel_->InvokeMethod("widgetMoved", std::make_unique<Val>(Map{
      {Val("id"), Val(entry.id)}, {Val("monitorId"), Val(monitor_id)},
      {Val("x"), Val(static_cast<int>(rc.left))}, {Val("y"), Val(static_cast<int>(rc.top))},
  }));
}

LRESULT CALLBACK DesktopWidgetHost::OverlayWndProc(HWND hwnd, UINT message,
                                                   WPARAM wparam, LPARAM lparam) noexcept {
  if (message == WM_NCCREATE) {
    const auto* cs = reinterpret_cast<const CREATESTRUCTW*>(lparam);
    SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(cs->lpCreateParams));
    return DefWindowProcW(hwnd, message, wparam, lparam);
  }
  auto* entry = reinterpret_cast<OverlayEntry*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
  switch (message) {
    case WM_WINDOWPOSCHANGING:
      if (entry && entry->layer == "desktop_bottom") {
        if (auto* pos = reinterpret_cast<WINDOWPOS*>(lparam)) {
          pos->flags &= ~SWP_HIDEWINDOW;
          const HWND owner = reinterpret_cast<HWND>(GetWindowLongPtrW(hwnd, GWLP_HWNDPARENT));
          if (!owner || !IsWindow(owner)) {
            if (HWND shell = FindDesktopShellWindow()) {
              SetWindowLongPtrW(hwnd, GWLP_HWNDPARENT, reinterpret_cast<LONG_PTR>(shell));
            }
          }
          if (!IsDesktopShellForeground()) {
            pos->hwndInsertAfter = HWND_BOTTOM;
            pos->flags &= ~SWP_NOZORDER;
          }
        }
      }
      return 0;
    case WM_NCHITTEST:
      return !entry ? HTNOWHERE : (entry->click_through ? HTTRANSPARENT : (entry->locked ? HTCLIENT : HTCAPTION));
    case WM_MOUSEACTIVATE: return MA_NOACTIVATE;
    case WM_EXITSIZEMOVE: if (entry && entry->host) entry->host->EmitWidgetMoved(*entry); return 0;
    case WM_ERASEBKGND: return 1;
    case WM_NCDESTROY: SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0); break;
  }
  return DefWindowProcW(hwnd, message, wparam, lparam);
}
