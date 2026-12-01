#ifndef RUNNER_DESKTOP_WIDGET_RENDERER_H_
#define RUNNER_DESKTOP_WIDGET_RENDERER_H_

#include <windows.h>

#include <cstdint>
#include <optional>
#include <string>
#include <vector>

struct DesktopWidgetBlock {
  std::string type;
  std::string text;
  std::string attribution;
  std::string label;
  std::string value;
  int max_lines = 0;
  std::optional<double> font_size;
  std::optional<uint32_t> text_color;
  std::optional<std::string> alignment;
};

struct DesktopWidgetEmptyState {
  std::string title;
  std::string detail;
};

struct DesktopWidgetPayload {
  std::string id, render_hash;
  int x = 0, y = 0, width = 240, height = 120;
  double dpi_scale = 1.0;
  std::string layer = "desktop_bottom";
  bool locked = false, click_through = false;
  bool shadow_enabled = false, glass = false, has_background_opacity = false;
  double shadow_blur = 20.0, shadow_opacity = 0.24;
  uint32_t background_color = 0xAD182029, border_color = 0x2EFFFFFF;
  uint32_t text_color = 0xFFF4F6F8;
  double background_opacity = 0.68, border_radius = 0.0, border_width = 1.0;
  std::string font_family, alignment = "left";
  double font_size = 16.0, padding = 24.0;
  std::vector<DesktopWidgetBlock> blocks;
  std::optional<DesktopWidgetEmptyState> empty_state;
};

// Renders |payload| once into a 32-bit premultiplied BGRA DIB section and
// commits it to |hwnd| via UpdateLayeredWindow(ULW_ALPHA).
bool RenderDesktopWidgetToLayeredWindow(HWND hwnd,
                                        const DesktopWidgetPayload& payload);

#endif  // RUNNER_DESKTOP_WIDGET_RENDERER_H_
